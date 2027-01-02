"""Hotfix 2026-12-29 tests (rebase of the 2026-12-26 hotfix on upstream v1.0.6) -- run INSIDE the seat image, where the store opener's predicate lives.

    docker run --rm --entrypoint sh -v <this directory>:/work:ro hermes-agent:sync-20261229 \\
        -c "python3 /work/verify_hotfix.py"                      # as root: every shape
    docker run --rm --user 10000:10000 --entrypoint sh -v <this directory>:/work:ro hermes-agent:sync-20261229 \\
        -c "python3 /work/verify_hotfix.py"                      # as the gateway user

No live state.db, no container state: the shapes are built in a scratch directory of the throwaway
container. The patched module is loaded STANDALONE (no `gateway` package import: no gateway starts).
"""
from __future__ import annotations

import hashlib
import os
import shutil
import stat
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, "/opt/hermes")
os.chdir("/opt/hermes")
HERE = Path(__file__).resolve().parent
PATCHED = HERE / "run_runtime.py"
ORIG_SHA = "0573bb4c91a30fc340feec70df37622a8ad4d8c27e23cd232f32f802f155deec"
PATCHED_SHA = "c8fc17a03959d8cebbb618795a966efd841669a83928b47a011f2e4e9b31a9fc"
MARKER = "HOTFIX (seat/ai-01, 2026-12-29)"


def main() -> None:
    uid = os.geteuid()
    print("euid=%d scratch=%s" % (uid, "root" if uid == 0 else "hermes"))
    raw = PATCHED.read_bytes()
    cr = raw.count(b"\r")
    sha = hashlib.sha256(raw.replace(b"\r", b"")).hexdigest()
    print("patched file: %d bytes, CR=%d, sha256 %s" % (len(raw), cr, sha[:16]))
    assert sha == PATCHED_SHA, "patched file sha256 %s != %s" % (sha, PATCHED_SHA)
    src = raw.decode("utf-8")
    ns = {"__name__": "hf26_verify_run_runtime", "__file__": str(PATCHED)}
    exec(compile(src, str(PATCHED), "exec"), ns)
    markers = src.count(MARKER)
    print("compiles standalone; marker lines = %d" % markers)
    assert markers >= 2
    trusted = ns["_hf26_operator_store_link"]

    # Structure of the decision in _build_profile_authority (the hotfix must be the ONLY door):
    # the operator link sets owner = home; every other path keeps the original control.
    i = src.index("async def _build_profile_authority(")
    body = src[i:src.index("\ndef open_profile_store(", i)]
    door = ("if location is not None and _hf26_operator_store_link(location):\n"
            "            owner = home\n"
            "        else:\n"
            "            owner = (persistence.scope.profile_dir if location is None\n"
            "                     else (await asyncio.to_thread(Path(location).resolve)).parent)\n"
            "        if owner != home:\n"
            "            raise RuntimeError(")
    assert door in body, "owner decision block not found verbatim in _build_profile_authority"
    assert body.count("_hf26_operator_store_link(") == 1, "more than one door in _build_profile_authority"
    print("_build_profile_authority: one door, verbatim; the refusal `if owner != home` follows it")

    from persistence.sqlite._state.dbfile import _is_operator_store_link  # the opener's own predicate

    root = Path(tempfile.mkdtemp(prefix="hf26-verify-"))
    failed = 0
    try:
        (root / "outside").mkdir()
        (root / "outside" / "state.db").write_bytes(b"SQLite format 3\x00\x10\x00\x02\x02")
        shapes = []  # (label, path builder, expected)
        plain = root / "plain"
        plain.mkdir()
        (plain / "state.db").write_bytes(b"x")
        shapes.append(("ordinary file in the home", plain / "state.db", False))
        op = root / "op"
        op.mkdir()
        (op / "state.db").symlink_to("../outside/state.db")
        shapes.append(("own link -> own file outside the home (the migrated layout)", op / "state.db", True))
        dang = root / "dangling"
        dang.mkdir()
        (dang / "state.db").symlink_to("../nowhere/state.db")
        shapes.append(("dangling link (volume not mounted)", dang / "state.db", False))
        if uid == 0:
            fl = root / "foreign-link"
            fl.mkdir()
            (fl / "state.db").symlink_to("../outside/state.db")
            os.chown(fl / "state.db", 10000, 10000, follow_symlinks=False)
            shapes.append(("link owned by ANOTHER uid (planted)", fl / "state.db", False))
            (root / "outside2").mkdir()
            shutil.copyfile(root / "outside" / "state.db", root / "outside2" / "state.db")
            os.chown(root / "outside2" / "state.db", 10000, 10000)
            ft = root / "foreign-target"
            ft.mkdir()
            (ft / "state.db").symlink_to("../outside2/state.db")
            shapes.append(("own link -> file owned by ANOTHER uid", ft / "state.db", False))
        else:
            print("  (shapes with a foreign owner need root: run the same command without --user)")

        print("\n== _hf26_operator_store_link vs the opener's decision ==")
        for label, path, expected in shapes:
            got = trusted(path)
            st0 = os.lstat(path)
            # The opener's decision is S_ISLNK AND its predicate: `_is_operator_store_link` alone only
            # compares owners and answers True for an ordinary file of this uid (measured 26/12 18:53Z).
            ref = stat.S_ISLNK(st0.st_mode) and _is_operator_store_link(path, st0)
            raw_pred = _is_operator_store_link(path, st0)
            st = st0
            owner = "link uid %d" % st.st_uid + (" -> target uid %d" % os.stat(path).st_uid if os.path.exists(str(path)) else " (dangling)")
            ok = (got == ref == expected)
            failed += 0 if ok else 1
            print("  %s %-58s hotfix=%-5s opener=%-5s (predicate alone=%-5s) expected=%-5s [%s]" % (
                "OK " if ok else "FAIL", label, got, ref, raw_pred, expected, owner))

        print("\n== what _build_profile_authority decides (owner == home ?) ==")
        home = op
        assert trusted(home / "state.db") and (home / "state.db").resolve().parent != home
        print("  OK  migrated layout: store resolves to %s, outside %s -- the hotfix answers owner = home (before: 'session "
              "authority database does not belong to the reserved profile')" % ((home / "state.db").resolve(), home))
        home = root / "foreign-link" if uid == 0 else None
        if home is not None:
            assert not trusted(home / "state.db")
            print("  OK  planted link: not trusted -- original control kept (owner = %s != home)"
                  % ((home / "state.db").resolve().parent))
        assert not trusted(plain / "state.db") and (plain / "state.db").resolve().parent == plain
        print("  OK  ordinary file: not a link, resolves inside the home -- original control kept")
        assert not trusted(dang / "state.db")
        print("  OK  dangling link: not trusted (the opener refuses it anyway: ELOOP)")
    finally:
        shutil.rmtree(root, ignore_errors=True)

    if failed:
        print("\n%d SHAPE(S) FAILED" % failed)
        sys.exit(1)
    print("\nALL HOTFIX 20261229 TESTS PASSED")


if __name__ == "__main__":
    main()
