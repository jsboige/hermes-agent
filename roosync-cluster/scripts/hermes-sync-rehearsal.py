"""Rehearsal of an upstream-sync image on a scratch home (seat ai-01).

Drives docker through the phases that decide whether a new image may replace the seat's
container. Nothing of the live seat is touched: a scratch home, a scratch native volume, a
scratch container, no secrets, no Telegram token.

    python hermes-sync-rehearsal.py --image hermes-agent:sync-20261229 --phase all
    python hermes-sync-rehearsal.py --image hermes-agent:sync-20261229 --phase stub,phase1,phase2

Phases
  stub    build the scratch home: a stub restore script carrying the VERBATIM sections
          8d / 8d-bis / 8d-ter / 8e of the real restore script, plus the hotfix copies
  phase1  boot the image WITHOUT the native volume (the gateway creates the base on the
          scratch home), stop it cleanly, copy the base into the scratch volume
  phase2  boot the image WITH the volume: the hotfix applies, the link is posed and owned,
          the gateway must reach "Cron scheduler will tick" and hold the WAL sidecars;
          runs verify_hotfix.py as root and as the gateway uid
  phase3  round trip: the OLD image on the same scratch home + volume (was the schema
          migration written by the new image backward-compatible?)
  phase4  the upstream hourly spillover sweep, measured on COPIES ONLY: the seat's coherent
          state backup as the store, the seat's archive set reproduced as EMPTY placeholders
          carrying the same names and mtimes. The number of placeholders removed is the
          number of archives the sweep deletes at its first run on the real seat.

Evidence is written under <scratch>/evidence/<phase>/ and the notes under <scratch>/verdict.txt.
The live home is READ (listings, one file copy) and never mounted.
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
RESTORE = REPO / "roosync-cluster" / "scripts" / "hermes-restore-config.sh"
HOTFIX_DIRS = {
    "20261229": REPO / "roosync-cluster" / "hotfixes" / "20261229",
    "20261226": REPO / "roosync-cluster" / "hotfixes" / "20261226",
}
SEAT_HOME = Path(os.environ.get("HERMES_SEAT_HOME", r"C:\Users\MYIA\.hermes"))
SCRATCH_ROOT = Path(os.environ.get("HERMES_BACKUP_ROOT", r"C:\Users\MYIA\hermes-backups"))

CONTAINER = "hermes-rehearsal-sync"
VOLUME = "hermes-rehearsal-sync-state"
TICK = "Cron scheduler will tick"


def run(cmd, timeout=900):
    t0 = time.time()
    p = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, encoding="utf-8",
                       errors="replace", timeout=timeout)
    out = (p.stdout or "") + (p.stderr or "")
    print("  $ %s -> rc=%d (%.1fs)" % (" ".join(str(c) for c in cmd[:7]), p.returncode, time.time() - t0))
    return p.returncode, out


class Rehearsal:
    def __init__(self, image, old_image, scratch):
        self.image = image
        self.old_image = old_image
        self.scratch = scratch
        self.home = scratch / "home"
        self.evidence = scratch / "evidence"
        self.verdict = scratch / "verdict.txt"
        self.lines = []

    # ---------- helpers
    def note(self, phase, text):
        line = "[%s] %s" % (phase, text)
        print(line)
        self.lines.append("%s %s" % (time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), line))
        self.write(phase, "notes.txt", line + "\n", append=True)

    def docker(self, *args, timeout=900):
        return run(["docker"] + [str(a) for a in args], timeout=timeout)

    def write(self, phase, name, text, append=False):
        d = self.evidence / phase
        d.mkdir(parents=True, exist_ok=True)
        p = d / name
        with open(p, "a" if append else "w", encoding="utf-8", newline="\n") as fh:
            fh.write(text)
        return p

    def wait_tick(self, seconds):
        deadline = time.time() + seconds
        logs = ""
        while True:
            rc, logs = self.docker("logs", CONTAINER, timeout=120)
            if any(TICK in l for l in logs.splitlines()) or time.time() > deadline:
                break
            # a container that exited will never tick: fail fast instead of waiting the timeout
            rc2, state = self.docker("inspect", "--format", "{{.State.Status}} {{.State.ExitCode}}", CONTAINER, timeout=60)
            if state.startswith("exited") or state.startswith("dead"):
                self.note("boot", "container %s before the tick" % state.strip())
                break
            time.sleep(5)
        return next((l for l in logs.splitlines() if TICK in l), ""), logs

    def remove(self):
        self.docker("rm", "-f", CONTAINER, timeout=180)

    # ---------- phase: stub
    def phase_stub(self):
        self.note("stub", "scratch home %s" % self.home)
        self.home.mkdir(parents=True, exist_ok=True)
        src = RESTORE.read_text(encoding="utf-8").replace("\r\n", "\n")
        lines = src.splitlines()

        def slice_between(start, end):
            s = next(i for i, l in enumerate(lines) if l.startswith(start))
            e = next(i for i, l in enumerate(lines) if i > s and l.startswith(end))
            return "\n".join(lines[s:e])

        body = "\n".join([
            slice_between("# 8d. RooSync hotfix 2026-12-23", "# 8d-bis."),
            slice_between("# 8d-bis. RooSync hotfix 2026-12-26", "# 8d-ter."),
            slice_between("# 8d-ter. RooSync hotfix 2026-12-29", "# 8e."),
            slice_between("# 8e. state.db sur volume Docker NATIF", "# 9. Verify everything"),
        ])
        stub = (
            "#!/bin/bash\n"
            "# STUB restore script for the upstream-sync rehearsal: the VERBATIM sections 8d / 8d-bis /\n"
            "# 8d-ter / 8e of roosync-cluster/scripts/hermes-restore-config.sh, nothing else. No secrets,\n"
            "# no config, no MCP, no Telegram: the real script's sections 1-8c and 9 are not run here.\n"
            'DATA="/opt/data"\n'
            "# The gateway refuses a home writable by another user (hermes_cli/gateway_runtime_discovery.py\n"
            "# ::_private_node, \"unsafe_control_permissions\"). The live seat's /opt/data is mode 700\n"
            "# hermes:hermes (measured 29/12 16:1xZ); a FRESH Windows bind mount reads 0777 (measured: the\n"
            "# rehearsal boot exited 2 there). Mirror the live mode instead of relying on the mount default.\n"
            'chown hermes:hermes "$DATA" 2>/dev/null || true\n'
            'chmod 700 "$DATA" 2>/dev/null || echo "  -> WARN stub: could not chmod 700 $DATA"\n'
            + body + "\necho '  -> stub restore script done'\n"
        )
        (self.home / "restore-config.sh").write_bytes(stub.encode("utf-8"))
        self.note("stub", "stub restore script written (%d bytes, LF)" % len(stub.encode("utf-8")))
        # The image refuses to start without a configured provider (hermes_cli/main.py::
        # _first_run_setup_guard: "no API keys or providers found" -> exit 1 on a non-TTY boot;
        # measured 29/12 16:05Z, the first rehearsal boot exited(1) there). A dummy CUSTOM
        # provider pointed at a closed local port: no key, no traffic, nothing leaves the machine.
        (self.home / "config.yaml").write_text(
            "model:\n  provider: custom\n  base_url: http://127.0.0.1:9/v1\n  default: rehearsal-dummy\n",
            encoding="utf-8", newline="\n")
        self.note("stub", "minimal config.yaml written (dummy custom provider on a closed local port)")
        for dest, src_dir in HOTFIX_DIRS.items():
            out_dir = self.home / "roosync-hotfixes" / dest
            out_dir.mkdir(parents=True, exist_ok=True)
            for name in ("run_runtime.py", "verify_hotfix.py"):
                p = src_dir / name
                if p.exists():
                    data = p.read_bytes().replace(b"\r\n", b"\n")
                    (out_dir / name).write_bytes(data)
                    self.note("stub", "hotfix copy %s/%s (%d bytes)" % (dest, name, len(data)))
        return True

    # ---------- phase 1: boot without the native volume
    def phase1(self):
        self.remove()
        rc, out = self.docker(
            "run", "-d", "--name", CONTAINER, "--memory", "4g", "--memory-swap", "4g",
            "--pids-limit", "512", "-v", "%s:/opt/data" % self.home, self.image, timeout=300)
        self.note("phase1", "container started (no native volume): rc=%d" % rc)
        t0 = time.time()
        tick, logs = self.wait_tick(360)
        self.write("phase1", "logs.txt", logs)
        if not tick:
            self.note("phase1", "NO tick within 360 s: FAIL")
            return False
        self.note("phase1", "tick %d s after start: %s" % (time.time() - t0, tick.strip()[-120:]))
        self.docker("stop", "-t", "60", CONTAINER, timeout=240)
        base = self.home / "state.db"
        if not base.exists():
            self.note("phase1", "no base at %s" % base)
            return False
        self.note("phase1", "base created on the scratch home: %d bytes" % base.stat().st_size)
        self.docker("volume", "rm", VOLUME, timeout=120)
        rc, out = self.docker(
            "run", "--rm", "--entrypoint", "sh", "-v", "%s:/data" % self.home,
            "-v", "%s:/state" % VOLUME, self.image, "-c",
            "cp /data/state.db /state/state.db && chown 10000:10000 /state/state.db && ls -l /state/",
            timeout=600)
        self.write("phase1", "copy-to-volume.txt", out)
        self.note("phase1", "base copied into the scratch volume %s: rc=%d" % (VOLUME, rc))
        self.remove()
        return rc == 0

    # ---------- phase 2: boot with the native volume
    def boot_with_volume(self, phase, image, seconds=420):
        self.remove()
        rc, out = self.docker(
            "run", "-d", "--name", CONTAINER, "--memory", "4g", "--memory-swap", "4g",
            "--pids-limit", "512", "-v", "%s:/opt/data" % self.home,
            "-v", "%s:/opt/state" % VOLUME, image, timeout=300)
        self.note(phase, "container started WITH the native volume (%s): rc=%d" % (image, rc))
        t0 = time.time()
        tick, logs = self.wait_tick(seconds)
        self.write(phase, "logs.txt", logs)
        return tick, logs, time.time() - t0

    def phase2(self):
        tick, logs, secs = self.boot_with_volume("phase2", self.image)
        checks = {
            "tick": bool(tick),
            "hotfix_20261229_applied": "hotfix 20261229 run_runtime.py applied" in logs,
            "hotfix_20261229_skipped": "hotfix 20261229 run_runtime.py SKIPPED" in logs,
            "hotfix_20261226_skipped_as_expected": "hotfix 20261226 run_runtime.py SKIPPED" in logs,
            "link_owned_by_hermes": "lien et cible appartiennent a hermes" in logs,
            "refusal_2": "does not belong to the reserved profile" in logs,
            "eloop": "Too many levels of symbolic links" in logs or "ELOOP" in logs,
            "exceptions": logs.count("asyncio.run.exception"),
        }
        rc, fds = self.docker("exec", CONTAINER, "sh", "-c",
                              "ls -l /proc/[0-9]*/fd 2>/dev/null | grep -E '/opt/state/state.db' | awk '{print $NF}' | sort | uniq -c",
                              timeout=120)
        self.write("phase2", "open-files.txt", fds)
        checks["wal_held"] = "state.db-wal" in fds and "state.db-shm" in fds
        for k, v in checks.items():
            self.note("phase2", "check %s = %s" % (k, v))
        ok = (checks["tick"] and checks["hotfix_20261229_applied"] and checks["link_owned_by_hermes"]
              and checks["wal_held"] and not checks["refusal_2"] and not checks["eloop"]
              and checks["exceptions"] == 0)
        self.note("phase2", "VERDICT %s (tick after %d s)" % ("PASS" if ok else "FAIL", secs))
        return ok

    def phase2_verify_hotfix(self):
        for user in (None, "10000:10000"):
            args = ["run", "--rm", "--entrypoint", "sh"]
            if user:
                args += ["--user", user]
            args += ["-v", "%s:/work:ro" % HOTFIX_DIRS["20261229"], self.image, "-c",
                     "python3 /work/verify_hotfix.py"]
            rc, out = self.docker(*args, timeout=600)
            name = "verify_hotfix-%s.txt" % ("uid10000" if user else "root")
            self.write("phase2", name, out)
            self.note("phase2", "verify_hotfix.py as %s -> rc=%d (%s)" % (
                user or "root", rc, "ALL TESTS PASSED" if "ALL HOTFIX 20261229 TESTS PASSED" in out else out.strip().splitlines()[-1][:120] if out.strip() else "no output"))

    # ---------- phase 3: round trip with the old image
    def phase3(self):
        tick, logs, secs = self.boot_with_volume("phase3", self.old_image, seconds=300)
        checks = {
            "tick": bool(tick),
            "hotfix_20261226_applied": "hotfix 20261226 run_runtime.py applied" in logs,
            "exceptions": logs.count("asyncio.run.exception"),
        }
        for k, v in checks.items():
            self.note("phase3", "check %s = %s" % (k, v))
        ok = checks["tick"] and checks["exceptions"] == 0
        self.note("phase3", "VERDICT %s — the OLD image %s open the base the NEW image wrote" % (
            "PASS" if ok else "FAIL", "CAN" if ok else "CANNOT"))
        self.remove()
        return ok

    # ---------- phase 4: the upstream spillover sweep, on copies only
    def phase4(self):
        backup = SEAT_HOME / "state-backup.db"
        if not backup.exists():
            self.note("phase4", "no coherent backup at %s -> SKIPPED" % backup)
            return None
        home4 = self.scratch / "home4"
        home4.mkdir(parents=True, exist_ok=True)
        copied = home4 / "state.db"
        if not copied.exists() or copied.stat().st_size != backup.stat().st_size:
            shutil.copyfile(backup, copied)
        self.note("phase4", "store = COPY of the coherent backup (%d bytes, mtime %s)" % (
            copied.stat().st_size, time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(backup.stat().st_mtime))))

        total = 0
        cutoff_days = 14  # the seat's config: sessions.retention_days (measured on the live config.yaml)
        cutoff = time.time() - cutoff_days * 86400
        for sub in ("pruned", "spillover"):
            src_dir = SEAT_HOME / "cache" / sub
            dst_dir = home4 / "cache" / sub
            dst_dir.mkdir(parents=True, exist_ok=True)
            n = 0
            old = 0
            if src_dir.is_dir():
                for entry in os.scandir(src_dir):
                    if not entry.is_file():
                        continue
                    target = dst_dir / entry.name
                    if not target.exists():
                        target.touch()
                        os.utime(target, (entry.stat().st_mtime, entry.stat().st_mtime))
                    n += 1
                    if entry.stat().st_mtime < cutoff:
                        old += 1
            self.note("phase4", "cache/%s: %d placeholders (names + mtimes of the live set), %d older than %d days" % (
                sub, n, old, cutoff_days))
            total += n
        self.note("phase4", "archive set reproduced: %d empty placeholders" % total)
        # the seat's retention setting, without the secrets of the live config.yaml
        (home4 / "config.yaml").write_text(
            "sessions:\n  auto_prune: true\n  retention_days: %d\n" % cutoff_days, encoding="utf-8", newline="\n")

        script = (
            "import os,sys,time\n"
            "sys.path.insert(0,'/opt/hermes')\n"
            "os.environ['HERMES_HOME']='/opt/data'\n"
            "from pathlib import Path\n"
            "from tools.results import referenced_archive_refs, _spillover_retention_hours\n"
            "home=Path('/opt/data')\n"
            "print('retention_hours', _spillover_retention_hours())\n"
            "t0=time.time()\n"
            "refs=referenced_archive_refs(home)\n"
            "print('referenced_archive_refs: %.1fs' % (time.time()-t0), 'None (UNKNOWN)' if refs is None else 'set of %d' % len(refs))\n"
        )
        (self.scratch / "sweep_refs.py").write_text(script, encoding="utf-8", newline="\n")
        script2 = (
            "import os,sys,time,glob\n"
            "sys.path.insert(0,'/opt/hermes')\n"
            "os.environ['HERMES_HOME']='/opt/data'\n"
            "from tools.results import cleanup_spillover_cache\n"
            "before={d: len(os.listdir('/opt/data/cache/'+d)) for d in ('pruned','spillover')}\n"
            "t0=time.time()\n"
            "n=cleanup_spillover_cache()\n"
            "after={d: len(os.listdir('/opt/data/cache/'+d)) for d in ('pruned','spillover')}\n"
            "print('before',before,'after',after,'removed',n,'in %.1fs' % (time.time()-t0))\n"
        )
        (self.scratch / "sweep_run.py").write_text(script2, encoding="utf-8", newline="\n")
        for name in ("sweep_refs.py", "sweep_run.py"):
            rc, out = self.docker(
                "run", "--rm", "--entrypoint", "sh", "--memory", "6g", "--memory-swap", "6g",
                "-v", "%s:/opt/data" % home4, "-v", "%s:/work:ro" % self.scratch,
                self.image, "-c", "python3 /work/%s" % name, timeout=3600)
            self.write("phase4", name.replace(".py", ".txt"), out)
            self.note("phase4", "%s -> rc=%d :: %s" % (name, rc, " | ".join(out.strip().splitlines()[-3:])[:400]))
        return True

    # ---------- driver
    def run_phases(self, phases):
        results = {}
        try:
            if "stub" in phases:
                results["stub"] = self.phase_stub()
            if "phase1" in phases:
                results["phase1"] = self.phase1()
            if "phase2" in phases:
                results["phase2"] = self.phase2()
                self.phase2_verify_hotfix()
            if "phase3" in phases:
                results["phase3"] = self.phase3()
            if "phase4" in phases:
                results["phase4"] = self.phase4()
        finally:
            self.remove()
            self.verdict.write_text("\n".join(self.lines) + "\n", encoding="utf-8", newline="\n")
        return results


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--image", default="hermes-agent:sync-20261229")
    ap.add_argument("--old-image", default="hermes-agent:sync-20261203")
    ap.add_argument("--phase", default="all")
    ap.add_argument("--scratch", default=None)
    args = ap.parse_args()

    stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    scratch = Path(args.scratch).resolve() if args.scratch else (SCRATCH_ROOT / ("sync-rehearsal-" + stamp)).resolve()
    # Guard: the scratch home is never the live home, nor inside it, nor above it.
    seat = SEAT_HOME.resolve()
    if scratch == seat or seat in scratch.parents or scratch in seat.parents:
        sys.exit("REFUSED: scratch %s overlaps the live home %s" % (scratch, seat))
    scratch.mkdir(parents=True, exist_ok=True)
    phases = ["stub", "phase1", "phase2", "phase3", "phase4"] if args.phase == "all" else args.phase.split(",")
    r = Rehearsal(args.image, args.old_image, scratch)
    r.note("driver", "scratch %s | image %s | old image %s | phases %s" % (scratch, args.image, args.old_image, phases))
    results = r.run_phases(phases)
    print(json.dumps(results, indent=2))
    print("verdict: %s" % r.verdict)
    return 0


if __name__ == "__main__":
    sys.exit(main())
