"""Offline prune of the Hermes ai-01 seat's state.db (user decision 2026-12-23, Q17 (a): a short
stop, then a 14-day retention). See README.md next to this file.

usage: python apply.py --plan                                  # preflight only: changes NOTHING, stops NOTHING
       python apply.py --apply [--not-before 2026-12-23T13:24:00Z] [--wait-minutes 110]
       python apply.py --apply --already-stopped               # resume after an interrupted attempt

Apply, in order: wait for a quiet minute (no run in flight, no job fire within 6 min)
-> docker stop -> full backup (sha256 source == copy) -> native prune on a throwaway container
(integrity BEFORE, journal mode back to DELETE, integrity AFTER) -> sha256-checked atomic
replacement -> `sessions:` block in config.yaml (structural check) -> the pruned sessions' transcript
files MOVED to the backup -> docker start.
Any failure: rollback to the full copy and to the original config, container restarted anyway.
The run log (one JSON line per step) goes to $HERMES_PRUNE_OUT_DIR/apply-result.json, or next to
this script when that variable is unset. `--plan` writes plan-result.json instead: it never clobbers
the result of a real run. Read `outcome` before measuring or re-running anything.
"""
import argparse, datetime as dt, hashlib, json, os, shutil, sqlite3, subprocess, sys, time

import yaml

VOL = r"C:\Users\MYIA\.hermes"
LIVE = os.path.join(VOL, "state.db")
JOURNAL = LIVE + "-journal"
EXEC_DB = os.path.join(VOL, "cron", "executions.db")
JOBS = os.path.join(VOL, "cron", "jobs.json")
CONFIG = os.path.join(VOL, "config.yaml")
SESS = os.path.join(VOL, "sessions")
BKROOT = r"C:\Users\MYIA\hermes-backups"
HERE = os.path.dirname(os.path.abspath(__file__))
PRUNE = os.path.join(HERE, "prune_apply.py")
# The run log (one JSON line per step). main() switches a plan to `plan-result.json`: a plan must never
# overwrite the result of a real run (on 2026-12-23 one did, on this seat; only the step log survived).
RESULT = os.path.join(os.environ.get("HERMES_PRUNE_OUT_DIR") or HERE, "apply-result.json")
CONT, THROW, IMAGE, DAYS = "hermes", "q17-apply", "hermes-agent:sync-20261203", 14
MARKER = "# --- RooSync deployment config"
BLOCK = [
    "# --- Sessions retention (Q17, user decision 2026-12-23): job sessions are kept 14 days, then",
    "# pruned by the gateway's own state.db maintenance. Keep this block ABOVE the RooSync marker:",
    "# the restore script strips everything from that marker down at every boot.",
    "sessions:",
    "  auto_prune: true",
    "  retention_days: 14",
    "",
]
FIRE_MARGIN_S = 6 * 60          # no job fire closer than this when the container is stopped
                               # (sandbox-measured stop-to-start: under 3 min, docker stop aside)
LAST_START_MARGIN_S = 120       # and no run started less than this ago
MIN_FREE = 15 * 2 ** 30

R = {"mode": None, "started": None, "steps": []}


class Abort(Exception):
    pass


def utcnow():
    return dt.datetime.now(dt.timezone.utc)


def iso():
    return utcnow().strftime("%Y-%m-%dT%H:%M:%SZ")


def save():
    with open(RESULT, "w", encoding="utf-8") as f:
        json.dump(R, f, indent=1, ensure_ascii=False, default=str)


def step(name, **kw):
    e = {"t": iso(), "step": name, **kw}
    R["steps"].append(e)
    print(json.dumps(e, ensure_ascii=False, default=str), flush=True)
    save()


def dk(*args, timeout=600, check=True):
    t = time.time()
    r = subprocess.run(["docker", *args], capture_output=True, text=True, encoding="utf-8",
                       errors="replace", timeout=timeout)
    secs = round(time.time() - t, 1)
    if check and r.returncode != 0:
        raise Abort("docker %s -> rc=%d | %s | %s" % (" ".join(args[:3]), r.returncode,
                                                      r.stdout[-600:], r.stderr[-600:]))
    return r.returncode, r.stdout.strip(), r.stderr.strip(), secs


def inspect(name):
    rc, o, e, s = dk("inspect", name)
    return json.loads(o)[0]


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(8 * 2 ** 20), b""):
            h.update(chunk)
    return h.hexdigest()


def header(path):
    with open(path, "rb") as f:
        b = f.read(100)
    return [b[18], b[19]], b[:16] == b"SQLite format 3\x00"


def parse_ts(v):
    if isinstance(v, (int, float)):
        x = float(v)
        if x > 1e12:
            x /= 1000.0
        return dt.datetime.fromtimestamp(x, dt.timezone.utc)
    x = dt.datetime.fromisoformat(str(v))
    return x if x.tzinfo else x.replace(tzinfo=dt.timezone.utc)


def exec_state():
    con = sqlite3.connect("file:%s?mode=ro" % EXEC_DB.replace("\\", "/"), uri=True, timeout=5)
    try:
        running = con.execute("select count(*) from executions where status='running'").fetchone()[0]
        last = con.execute("select max(started_at) from executions").fetchone()[0]
    finally:
        con.close()
    return running, (parse_ts(last) if last else None)


def cron_next(expr, t):
    """Next fire of a 'min hour * * *' expression (this seat's jobs use no day field)."""
    mins, hrs, dom, mon, dow = expr.split()
    if dom != "*" or mon != "*" or dow != "*":
        return None

    def parse(f, lo, hi):
        vals = set()
        for part in f.split(","):
            if part == "*":
                vals.update(range(lo, hi + 1))
            elif part.startswith("*/"):
                vals.update(range(lo, hi + 1, int(part[2:])))
            elif "-" in part:
                a, b = part.split("-")
                vals.update(range(int(a), int(b) + 1))
            else:
                vals.add(int(part))
        return vals

    want_m, want_h = parse(mins, 0, 59), parse(hrs, 0, 23)
    x = t.replace(second=0, microsecond=0) + dt.timedelta(minutes=1)
    for _ in range(60 * 24 * 2):
        if x.minute in want_m and x.hour in want_h:
            return x
        x += dt.timedelta(minutes=1)
    return None


def next_fire():
    """Earliest fire of any enabled job: min of the scheduler's own next_run_at and the expression."""
    try:
        with open(JOBS, encoding="utf-8-sig") as f:
            d = json.load(f)
    except Exception:
        return None
    best, who = None, None
    for j in d.get("jobs", []):
        if not j.get("enabled"):
            continue
        cands = []
        if j.get("next_run_at"):
            try:
                cands.append(parse_ts(j["next_run_at"]))
            except Exception:
                pass
        expr = (j.get("schedule") or {}).get("expr")
        if expr:
            try:
                n = cron_next(expr, utcnow())
                if n:
                    cands.append(n)
            except Exception:
                pass
        # Only a future fire counts. An interval job's next_run_at sits behind us while it runs, so
        # it is dropped here rather than blocking the window forever; the running check covers it.
        for c in cands:
            if c >= utcnow() - dt.timedelta(seconds=5) and (best is None or c < best):
                best, who = c, j.get("name")
    return best, who


def config_candidate():
    """(bytes of config.yaml with the `sessions:` block inserted above the RooSync marker, line it
    lands on) — or (None, None) when the file already carries exactly that block, so there is nothing
    to write and a later run stays a no-op on the config. A block with OTHER values aborts: changing
    a retention the owner set by hand is the operator's decision, never this tool's."""
    raw = open(CONFIG, "rb").read()
    text = raw.decode("utf-8")
    lines = text.split("\n")
    cr = "\r" if "\r\n" in text else ""
    want = {"auto_prune": True, "retention_days": DAYS}
    if any(l.rstrip("\r") == "sessions:" for l in lines):
        current = yaml.safe_load(text).get("sessions")
        if current != want:
            raise Abort("config.yaml already carries a different sessions: block %r (this tool would "
                        "set %r): the operator decides, nothing was changed" % (current, want))
        return None, None
    idx = [i for i, l in enumerate(lines) if l.rstrip("\r").startswith(MARKER)]
    if len(idx) != 1:
        raise Abort("RooSync marker found %d times in config.yaml" % len(idx))
    i = idx[0]
    block = [b + cr for b in BLOCK]
    new_lines = lines[:i] + block + lines[i:]
    if new_lines[:i] + new_lines[i + len(block):] != lines:
        raise Abort("insertion is not a pure insertion")
    new_text = "\n".join(new_lines)
    old, new = yaml.safe_load(text), yaml.safe_load(new_text)
    sess = new.pop("sessions", None)
    if new != old or sess != want:
        raise Abort("config structural check failed: only sessions.auto_prune/retention_days may be added")
    return new_text.encode("utf-8"), i + 1


def preflight(plan_out, already_stopped=False):
    rc, o, e, s = dk("version", "--format", "{{.Server.Version}}")
    info = inspect(CONT)
    st = info["State"]
    clean_stop = already_stopped and st.get("Status") == "exited" and st.get("ExitCode") == 0
    if already_stopped and not clean_stop:
        # The resume mode skips the wait for a quiet minute: it is only legitimate on a container an
        # earlier attempt already stopped cleanly. On a running one it would stop the bot mid-run.
        raise Abort("--already-stopped needs a cleanly stopped container (status %s, exit %s): "
                    "run without it" % (st.get("Status"), st.get("ExitCode")))
    if not st["Running"] and not clean_stop:
        raise Abort("container %s is not running (status %s, exit %s)"
                    % (CONT, st.get("Status"), st.get("ExitCode")))
    if info["Config"]["Image"] != IMAGE:
        raise Abort("container image is %s, expected %s" % (info["Config"]["Image"], IMAGE))
    names = dk("ps", "-a", "--format", "{{.Names}}")[1].splitlines()
    if THROW in names:
        raise Abort("a container named %s already exists" % THROW)
    free = shutil.disk_usage(BKROOT).free
    if free < MIN_FREE:
        raise Abort("only %.1f GiB free under %s" % (free / 2 ** 30, BKROOT))
    h, magic = header(LIVE)
    if h != [1, 1] or not magic:
        raise Abort("live state.db header is %s (expected [1, 1] = rollback journal)" % h)
    for side in ("-wal", "-shm"):
        if os.path.exists(LIVE + side):
            raise Abort("live side file present: state.db%s" % side)
    if not os.path.isfile(PRUNE):
        raise Abort("missing %s" % PRUNE)
    new_bytes, line = config_candidate()
    out = {
        "image": info["Config"]["Image"], "container_id": info["Id"][:12], "created": info["Created"],
        "started_at": st["StartedAt"], "restart_count": info.get("RestartCount"),
        "live_bytes": os.path.getsize(LIVE), "journal_bytes_now": os.path.getsize(JOURNAL) if os.path.exists(JOURNAL) else None,
        "free_gib": round(free / 2 ** 30, 1), "docker_server": o,
        "config": "block already present, nothing to write" if new_bytes is None else "block inserted above the marker",
        "config_insert_at_line": line, "config_block": BLOCK,
        "config_new_bytes": len(new_bytes) if new_bytes is not None else 0,
        "sessions_files": len(os.listdir(SESS)),
    }
    running, last = exec_state()
    nf, who = next_fire()
    out.update(running_now=running, last_start=last, next_fire=nf, next_fire_job=who,
               secs_to_fire=round((nf - utcnow()).total_seconds()) if nf else None)
    plan_out.update(out)
    return new_bytes


def wait_quiet(not_before, deadline):
    n = 0
    while True:
        t = utcnow()
        if t >= deadline:
            raise Abort("no quiet minute found before %s: nothing was changed" % deadline.isoformat())
        try:
            running, last = exec_state()
            nf, who = next_fire()
        except Exception as exc:
            running, last, nf, who = None, None, None, repr(exc)[:200]
        to_fire = (nf - t).total_seconds() if nf else -1
        since_start = (t - last).total_seconds() if last else 1e9
        ok = (t >= not_before and running == 0 and to_fire >= FIRE_MARGIN_S
              and since_start >= LAST_START_MARGIN_S)
        n += 1
        if n % 6 == 1 or ok:
            step("wait", running=running, next_fire=nf, next_fire_job=who, secs_to_fire=round(to_fire),
                 secs_since_last_start=round(since_start) if since_start < 1e8 else None, quiet=ok)
        if ok:
            return
        time.sleep(10)


def stop_container(st):
    info0 = inspect(CONT)
    if not info0["State"]["Running"]:
        # --already-stopped: an earlier attempt stopped it cleanly and could not go on. Nothing to
        # stop here; the downtime is still counted from that stop.
        st["stopped"] = True
        R["stop"] = {"at": info0["State"]["FinishedAt"][:19] + "Z", "secs": 0,
                     "exit_code": info0["State"]["ExitCode"],
                     "previous_started_at": info0["State"]["StartedAt"],
                     "previous_finished_at": info0["State"]["FinishedAt"], "already_stopped": True}
        step("stopped", **R["stop"])
        return
    running, _ = exec_state()
    if running:
        raise Abort("a run started meanwhile (%d running): nothing was changed" % running)
    rc, o, e, s = dk("stop", "-t", "90", CONT, timeout=300)
    st["stopped"] = True
    info = inspect(CONT)
    R["stop"] = {"at": iso(), "secs": s, "exit_code": info["State"]["ExitCode"],
                 "previous_started_at": info["State"]["StartedAt"],
                 "previous_finished_at": info["State"]["FinishedAt"]}
    step("stopped", **R["stop"])
    if info["State"]["Running"]:
        raise Abort("container still running after docker stop")


def full_backup(bk):
    size = os.path.getsize(LIVE)
    jsize = os.path.getsize(JOURNAL) if os.path.exists(JOURNAL) else 0
    if jsize:
        raise Abort("rollback journal is non-empty (%d bytes) after a clean stop" % jsize)
    dst = os.path.join(bk, "state.db.full")
    t = time.time()
    shutil.copyfile(LIVE, dst)
    secs = round(time.time() - t, 1)
    if os.path.getsize(dst) != size:
        raise Abort("backup size %d != source %d" % (os.path.getsize(dst), size))
    t = time.time()
    hs, hd = sha256(LIVE), sha256(dst)
    R["backup"] = {"at": iso(), "path": dst, "bytes": size, "copy_secs": secs,
                   "sha_secs": round(time.time() - t, 1), "sha256_source": hs, "sha256_copy": hd}
    step("backup", **R["backup"])
    if hs != hd:
        raise Abort("backup sha256 differs from the source")
    with open(os.path.join(bk, "README.txt"), "w", encoding="utf-8") as f:  # windows-footgun: ok (write)
        f.write(
            "Full copy of the Hermes ai-01 seat's state.db, taken %s with the container stopped, BEFORE\n"
            "an offline prune to %d days of retention (state-db-offline-prune tool; first run and origin\n"
            "of the retention: user decision 2026-12-23, Q17 (a)).\n"
            "state.db.full     : the complete base as it was (%d bytes), sha256 %s\n"
            "config.yaml.pre   : config.yaml before the `sessions:` block was added\n"
            "state.db.pruned   : what replaced it (native prune + VACUUM, journal_mode delete)\n"
            "pruned_ids.json   : ids of the pruned sessions\n"
            "sessions-pruned/  : their transcript files, moved (not deleted) from <volume>\\sessions\n"
            "ROLLBACK: container stopped -> copy state.db.full over <volume>\\state.db -> start.\n"
            % (R["backup"]["at"], DAYS, size, hs))


def run_throwaway(bk):
    subprocess.run(["docker", "rm", "-f", THROW], capture_output=True)
    rc, o, e, s = dk("create", "--name", THROW, "--memory", "6g", "--memory-swap", "6g",
                     "--pids-limit", "256", "--cpus", "4", "--user", "root", "--entrypoint", "sh",
                     "-e", "HOME=/work/home", "-e", "HERMES_HOME=/work/home", IMAGE,
                     "-c", "mkdir -p /work/home && chown -R hermes:hermes /work && exec sleep 100000")
    dk("start", THROW)
    R["throwaway"] = {"container": THROW, "image": IMAGE, "mounts": "none", "ports": "none"}
    rc, o, e, s = dk("cp", os.path.join(bk, "state.db.full"), THROW + ":/work/home/state.db", timeout=3600)
    R["throwaway"]["cp_in_secs"] = s
    dk("cp", PRUNE, THROW + ":/work/prune_apply.py")
    dk("exec", "-u", "root", THROW, "sh", "-c", "chown -R hermes:hermes /work")
    step("throwaway_ready", **R["throwaway"])
    # The bot's own sh expands "$rc" locally; no command substitution anywhere in the string.
    cmd = ('cd /opt/hermes; /opt/hermes/.venv/bin/python /work/prune_apply.py %d /work/pruned_ids.json > /work/prune.out 2> /work/prune.err; '
           'rc=$?; echo "PRUNE_EXIT=$rc"; exit $rc') % DAYS
    rc, o, e, s = dk("exec", "-u", "hermes", THROW, "sh", "-c", cmd, timeout=3600, check=False)
    rc_out, so, se, ss = dk("exec", "-u", "hermes", THROW, "sh", "-c", "cat /work/prune.out")
    rc_err, so2, se2, ss2 = dk("exec", "-u", "hermes", THROW, "sh", "-c", "tail -c 3000 /work/prune.err")
    last = ""
    for line in so.splitlines():
        if line.startswith('{"days"'):
            last = line
    try:
        res = json.loads(last)
    except Exception:
        raise Abort("prune output unparsable (rc=%d, shell said %s) out_tail=%s err_tail=%s"
                    % (rc, o[-200:], so[-500:], so2[-1000:]))
    R["prune"] = {"rc": rc, "shell": o[-200:], "secs": s, "result": res, "stderr_tail": so2[-1500:],
                  "out_bytes": len(so)}
    save()
    step("pruned", rc=rc, secs=s, failed=res.get("failed"), pruned=(res.get("result") or {}).get("pruned"),
         size_before=res.get("size_before"), size_after=res.get("size_after"),
         pre_integrity=res.get("pre_integrity"), post_integrity=res.get("post_integrity"),
         mode_fix=res.get("mode_fix"))
    if rc != 0 or res.get("failed"):
        raise Abort("prune checks failed at %s" % res.get("failed"))
    rc, o, e, s = dk("cp", THROW + ":/work/home/state.db", os.path.join(bk, "state.db.pruned"), timeout=3600)
    R["throwaway"]["cp_out_secs"] = s
    dk("cp", THROW + ":/work/pruned_ids.json", os.path.join(bk, "pruned_ids.json"))
    dk("rm", "-f", THROW)
    R["throwaway_removed"] = True
    return res


def replace_live(res, st):
    src = os.path.join(BK, "state.db.pruned")
    h, magic = header(src)
    size = os.path.getsize(src)
    if h != [1, 1] or not magic or size != (res.get("size_after") or 0):
        raise Abort("pruned file (header %s, %s bytes) differs from the container's result" % (h, size))
    hs = sha256(src)
    new = LIVE + ".new"
    if os.path.exists(new):
        raise Abort("a leftover state.db.new is already on the volume: live store untouched")
    shutil.copyfile(src, new)
    if sha256(new) != hs:
        os.remove(new)
        raise Abort("state.db.new sha256 differs from the pruned copy")
    err = None
    # A rollback journal left next to the old base would be replayed OVER the pruned copy at the next
    # open: it goes to the backup (moved, never deleted) before the replacement.
    for side in (JOURNAL,):
        if os.path.exists(side):
            os.replace(side, os.path.join(BK, os.path.basename(side) + ".pre-replace"))
            R["moved_stale_journal"] = os.path.basename(side)
            step("stale_journal_moved", file=os.path.basename(side), bytes=os.path.getsize(
                os.path.join(BK, os.path.basename(side) + ".pre-replace")))
    for _ in range(12):
        try:
            os.replace(new, LIVE)
            err = None
            break
        except PermissionError as exc:
            err = exc
            time.sleep(5)
    if err is not None:
        os.remove(new)
        raise Abort("os.replace refused 12 times: %r" % err)
    st["replaced"] = True
    hl, _ = header(LIVE)
    size_live = os.path.getsize(LIVE)
    R["replaced"] = {"at": iso(), "bytes": size_live, "sha256": hs, "header": hl}
    step("replaced", **R["replaced"])
    if hl != [1, 1] or size_live != size:
        raise Abort("live state.db after replacement: header %s, %s bytes" % (hl, size_live))


def write_config(st, new_bytes):
    tmp = CONFIG + ".q17new"
    with open(tmp, "wb") as f:
        f.write(new_bytes)
    os.replace(tmp, CONFIG)
    st["config_done"] = True
    with open(CONFIG, "rb") as f:
        back = f.read()
    R["config"] = {"bytes": len(back), "readback_equal": back == new_bytes}
    step("config_written", **R["config"])
    if back != new_bytes:
        raise Abort("config.yaml readback differs from what was written")


def move_session_files(bk):
    with open(os.path.join(bk, "pruned_ids.json"), encoding="utf-8-sig") as f:
        ids = json.load(f)
    plain = set()
    for i in ids:
        plain.update((i + ".json", i + ".jsonl", "session_" + i + ".json"))
    dst = os.path.join(bk, "sessions-pruned")
    os.makedirs(dst, exist_ok=True)
    moved, kept, moved_bytes = 0, 0, 0
    for name in os.listdir(SESS):
        p = os.path.join(SESS, name)
        if not os.path.isfile(p):
            continue
        hit = name in plain
        if not hit and name.startswith("request_dump_"):
            rest = name[len("request_dump_"):]
            hit = any(rest.startswith(i + "_") or rest == i + ".json" for i in ids)
        if hit:
            moved_bytes += os.path.getsize(p)
            shutil.move(p, os.path.join(dst, name))
            moved += 1
        else:
            kept += 1
    R["session_files"] = {"moved": moved, "kept": kept, "moved_bytes": moved_bytes, "to": dst}
    step("session_files", **R["session_files"])


def start_container(st):
    rc, o, e, s = dk("start", CONT, timeout=300)
    st["started_back"] = True
    R["start_at"] = iso()
    for _ in range(30):
        if inspect(CONT)["State"]["Running"]:
            R["running_at"] = iso()
            step("started", start_secs=s, at=R["running_at"])
            return
        time.sleep(2)
    raise Abort("container not running 60 s after docker start")


def rollback(bk, st):
    rb = {"needed": False}
    R["rollback"] = rb
    try:
        if st.get("config_done"):
            rb["needed"] = True
            tmp = CONFIG + ".q17restore"
            shutil.copy2(os.path.join(bk, "config.yaml.pre"), tmp)
            os.replace(tmp, CONFIG)
            rb["config"] = "original restored"
        if st.get("replaced"):
            rb["needed"] = True
            tmp = LIVE + ".rollback"
            shutil.copyfile(os.path.join(bk, "state.db.full"), tmp)
            if sha256(tmp) != R["backup"]["sha256_source"]:
                os.remove(tmp)
                raise Abort("rollback copy sha256 mismatch")
            os.replace(tmp, LIVE)
            rb["state_db"] = "full copy restored"
    except BaseException as exc:
        rb["error"] = repr(exc)[:1500]
    step("rollback", **rb)


def main():
    global BK, RESULT
    ap = argparse.ArgumentParser()
    ap.add_argument("--plan", action="store_true")
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--not-before", default="2026-12-23T13:24:00Z")
    ap.add_argument("--already-stopped", action="store_true",
                    help="resume: the container is already stopped (clean exit 0) by an earlier attempt")
    ap.add_argument("--wait-minutes", type=float, default=110)
    a = ap.parse_args()
    if a.plan == a.apply:
        print("choose exactly one of --plan / --apply")
        return 2
    if a.plan:
        RESULT = os.path.join(os.path.dirname(RESULT), "plan-result.json")
    R.update(mode="plan" if a.plan else "apply", started=iso())
    R["plan"] = {}
    new_bytes = None
    try:
        new_bytes = preflight(R["plan"], a.already_stopped)
    except Abort as exc:
        if a.plan:
            # Refused, and saying so with a non-zero exit: `--plan && --apply` must stop here.
            R["plan"]["preflight_refused"] = "%s: %s" % (type(exc).__name__, str(exc)[:600])
            R["outcome"] = "plan-refused"
            save()
            print(json.dumps(R["plan"], indent=1, ensure_ascii=False, default=str))
            print("PLAN REFUSED: nothing changed, nothing stopped")
            return 1
        raise
    if a.plan:
        R["outcome"] = "plan"
        save()
        print(json.dumps(R["plan"], indent=1, ensure_ascii=False, default=str))
        print("PLAN ONLY: nothing changed, nothing stopped")
        return 0

    ts = utcnow().strftime("%Y%m%dT%H%M%SZ")
    BK = os.path.join(BKROOT, "state-db-prune-" + ts)
    os.makedirs(BK)
    R["backup_dir"] = BK
    R["config_backup"] = BK + r"\config.yaml.pre"
    not_before = parse_ts(a.not_before)
    if not_before.tzinfo is None:
        not_before = not_before.replace(tzinfo=dt.timezone.utc)
    st = {}
    rc = 0
    try:
        if not a.already_stopped:
            wait_quiet(not_before, utcnow() + dt.timedelta(minutes=a.wait_minutes))
        else:
            step("resume_mode", already_stopped=True, wait_skipped=True)
        if not (MIN_FREE <= shutil.disk_usage(BK).free):
            raise Abort("disk free dropped below the floor: nothing was changed")
        new_bytes, _ = config_candidate()      # re-measured right before the stop
        shutil.copy2(CONFIG, os.path.join(BK, "config.yaml.pre"))
        stop_container(st)
        full_backup(BK)
        res = run_throwaway(BK)
        replace_live(res, st)
        new_bytes, _ = config_candidate()      # re-measured right before the write
        if new_bytes is None:
            step("config", skipped="sessions: already present")
        else:
            write_config(st, new_bytes)
        move_session_files(BK)
        start_container(st)
        R["outcome"] = "applied"
        R["downtime_secs"] = round((utcnow() - parse_ts(R["stop"]["at"])).total_seconds())
    except BaseException as exc:
        R["outcome"] = "aborted"
        R["error"] = "%s: %s" % (type(exc).__name__, str(exc)[:3000])
        step("abort", error=R["error"])
        rollback(BK, st)
        rc = 1
    finally:
        subprocess.run(["docker", "rm", "-f", THROW], capture_output=True)
        R["throwaway_removed"] = True
        if st.get("stopped"):
            try:
                if not inspect(CONT)["State"]["Running"]:
                    start_container(st)
            except BaseException as exc:
                R["start_error"] = "%s: %s" % (type(exc).__name__, str(exc)[:3000])
                step("START_FAILED", error=R["start_error"])
                rc = 2
        R["finished"] = iso()
        save()
        print("OUTCOME", R.get("outcome"), "rc", rc)
    return rc


if __name__ == "__main__":
    sys.exit(main())
