"""Sandbox of the prune driver: apply.py end to end against a SCRATCH volume on the host, with a
fake container standing in for `hermes`. The LIVE volume is only read (config.yaml, jobs.json, the
size of state.db): A.VOL/LIVE/CONFIG/SESS/JOBS/EXEC_DB all point under the sandbox directory.

Environment:
  Q17_SEED_DIR      required. A backup directory holding `state.db.full` (a full copy of a state.db)
                    and `pruned_ids.json` (ids a 14-day prune of that copy prunes). Copied, never
                    linked: the seed is a backup.
  Q17_SANDBOX_ROOT  optional. Where the scratch volume goes (default: under the system temp dir).
  SB_FAIL_AT        optional. `after_replace` forces a failure right after the replacement, to
                    replay rollback -> `finally` restart.

Exit 0 only when the driver reports the expected outcome (applied, or aborted with everything put
back). Roughly 4 minutes and 14 GB of scratch for a 5.6 GB seed.
"""
import datetime as dt
import json
import os
import shutil
import sys
import tempfile

import yaml

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import apply as A  # noqa: E402

SRC = os.environ["Q17_SEED_DIR"]
for needed in ("state.db.full", "pruned_ids.json"):
    if not os.path.isfile(os.path.join(SRC, needed)):
        sys.exit("Q17_SEED_DIR lacks %s" % needed)
LIVEVOL = A.VOL
SB = os.path.join(os.environ.get("Q17_SANDBOX_ROOT") or tempfile.gettempdir(),
                  "hermes-prune-sandbox-" + A.utcnow().strftime("%Y%m%dT%H%M%SZ"))
os.makedirs(SB)
A.BKROOT = os.path.join(SB, "backups")
os.makedirs(A.BKROOT)
A.VOL = SB
A.LIVE = os.path.join(SB, "state.db")
A.JOURNAL = A.LIVE + "-journal"
A.CONFIG = os.path.join(SB, "config.yaml")
A.SESS = os.path.join(SB, "sessions")
A.EXEC_DB = os.path.join(SB, "executions.db")
A.JOBS = os.path.join(SB, "jobs.json")
A.RESULT = os.path.join(SB, "result.json")

shutil.copyfile(os.path.join(SRC, "state.db.full"), A.LIVE)

# The live config may already carry the block the driver adds (it does since 2026-12-23): the
# sandbox starts from the config as it was BEFORE, so the insertion path is exercised.
with open(os.path.join(LIVEVOL, "config.yaml"), encoding="utf-8-sig") as f:
    cfg_text = f.read()
lines = cfg_text.split("\n")
out, dropping = [], False
for line in lines:
    stripped = line.rstrip("\r")
    if stripped == "sessions:":
        dropping = True
        continue
    if dropping and (line.startswith(" ") or not stripped.strip()):
        continue
    dropping = False
    out.append(line)
out = [l for l in out if not l.startswith("# --- Sessions retention")
       and not l.startswith("# pruned by the gateway's own state.db maintenance")
       and not l.startswith("# the restore script strips everything from that marker down")]
with open(A.CONFIG, "w", encoding="utf-8", newline="") as f:
    f.write("\n".join(out))
shutil.copyfile(os.path.join(LIVEVOL, "cron", "jobs.json"), A.JOBS)
os.makedirs(A.SESS)
# 3 files that must move (request_dump / plain / session_) + 2 that must stay
with open(os.path.join(SRC, "pruned_ids.json"), encoding="utf-8-sig") as f:
    SIDS = json.load(f)
samples = SIDS[:3]
sha_full = A.sha256(os.path.join(SRC, "state.db.full"))
for name in ["request_dump_%s_20261014_112039_384950.json" % samples[0],
             samples[1] + ".json", "session_%s.json" % samples[2],
             "request_dump_20991231_235959_notpruned_x.json", "other.json"]:
    with open(os.path.join(A.SESS, name), "w", encoding="utf-8") as f:  # windows-footgun: ok (write)
        f.write("x" * 17)


class FakeContainer:
    def __init__(self, fail_at=None):
        self.running = True
        self.starts = 0
        self.stops = 0
        self.fail_at = fail_at

    def inspect(self, name):
        assert name == "hermes"
        return {"Id": "sandbox000000", "Created": "2026-12-03T17:03:02Z", "Config": {"Image": A.IMAGE},
                "State": {"Running": self.running, "StartedAt": "2026-12-22T15:00:57Z",
                          "FinishedAt": "2026-12-23T00:00:00Z", "ExitCode": 0}, "RestartCount": 0}


FAKE = FakeContainer(os.environ.get("SB_FAIL_AT"))
A.inspect = FAKE.inspect
A.exec_state = lambda: (0, None)
A.next_fire = lambda: (A.utcnow() + dt.timedelta(minutes=20), "test-job")


def stop_container(st):
    FAKE.stops += 1
    FAKE.running = False
    st["stopped"] = True
    A.R["stop"] = {"at": A.iso(), "secs": 0.1, "exit_code": 0,
                   "previous_started_at": "2026-12-22T15:00:57Z",
                   "previous_finished_at": "2026-12-23T00:00:00Z"}
    A.step("stopped", **A.R["stop"])


def start_container(st):
    FAKE.starts += 1
    FAKE.running = True
    st["started_back"] = True
    A.R["start_at"] = A.iso()
    A.R["running_at"] = A.iso()
    A.step("started", start_secs=0.1, at=A.R["running_at"])


A.stop_container = stop_container
A.start_container = start_container
if os.environ.get("SB_FAIL_AT") == "after_replace":
    _write_config = A.write_config

    def write_config(st, new_bytes):
        _write_config(st, new_bytes)
        raise RuntimeError("forced failure after the replacement")

    A.write_config = write_config

live_bytes_before = os.path.getsize(os.path.join(LIVEVOL, "state.db"))
sys.argv = ["apply.py", "--apply", "--not-before", "2000-01-01T00:00:00Z", "--wait-minutes", "1"]
rc = A.main()
# A second pass over the config the first one just wrote must be a no-op (the seat has carried the
# block since 2026-12-23): nothing left to write, and no refusal either.
again = A.config_candidate()

sha_live = A.sha256(A.LIVE)
pruned_dir = os.path.join(A.BK, "sessions-pruned")
moved = sorted(os.listdir(pruned_dir)) if os.path.isdir(pruned_dir) else []
with open(A.CONFIG, encoding="utf-8-sig") as f:
    cfg = yaml.safe_load(f)
with open(os.path.join(LIVEVOL, "config.yaml"), encoding="utf-8-sig") as f:
    cfg_live = yaml.safe_load(f)
report = {
    "rc": rc, "outcome": A.R.get("outcome"), "error": A.R.get("error"),
    "container_running": FAKE.running, "starts": FAKE.starts, "stops": FAKE.stops,
    "live_bytes": os.path.getsize(A.LIVE), "live_is_full_copy": sha_live == sha_full,
    "live_header": A.header(A.LIVE), "journal_present": os.path.exists(A.JOURNAL),
    "config_sessions": cfg.get("sessions"),
    "config_second_pass": "no-op" if again == (None, None) else repr(again)[:200],
    "config_rest_equal": {k: v for k, v in cfg.items() if k != "sessions"} ==
    {k: v for k, v in cfg_live.items() if k != "sessions"},
    "moved": moved, "kept": sorted(os.listdir(A.SESS)),
    "backup_files": sorted(os.listdir(A.BK)),
    "steps": [s["step"] for s in A.R["steps"]],
    "start_error": A.R.get("start_error"),
}
print(json.dumps(report, indent=1))
print("seat's live state.db (read here, NOT the sandbox) bytes before/after:", live_bytes_before,
      os.path.getsize(os.path.join(LIVEVOL, "state.db")))
print("sandbox:", SB)

forced = os.environ.get("SB_FAIL_AT") == "after_replace"
ok = (rc == 0 and report["outcome"] == "applied" and not report["live_is_full_copy"]
      and report["config_sessions"] == {"auto_prune": True, "retention_days": A.DAYS}
      and report["config_second_pass"] == "no-op"
      and len(moved) == 3 and report["kept"] == ["other.json",
                                                 "request_dump_20991231_235959_notpruned_x.json"]
      ) if not forced else (
    rc == 1 and report["outcome"] == "aborted" and report["live_is_full_copy"]
    and report["config_sessions"] is None and report["container_running"]
    and report["config_rest_equal"])
print("SANDBOX", "PASS" if ok else "FAIL", "(forced failure path)" if forced else "(apply path)")
if os.environ.get("Q17_SANDBOX_KEEP") != "1":
    shutil.rmtree(SB)
    print("sandbox removed:", not os.path.exists(SB))
sys.exit(0 if ok else 1)
