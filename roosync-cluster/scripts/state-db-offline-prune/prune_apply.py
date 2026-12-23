"""Native prune + VACUUM of a COPY of state.db, with an integrity proof BEFORE and AFTER and the
on-disk journal mode restored to DELETE (the live store's mode on the 9p volume: header 18-19 = 1,1).

Runs inside a one-off container built from the seat image, HERMES_HOME=/work/home, never on the
live store. Same calls as gateway/run.py (auto-prune): open_persistence, open_store_admin,
run_auto_prune_and_vacuum. Prints one JSON line; exits 0 only when every check passed.

usage: python /work/prune_apply.py <retention_days> <pruned_ids.json>
"""
import json, os, sqlite3, sys, time

CHECKS = []


def check(name, ok, detail=None):
    CHECKS.append({"check": name, "ok": bool(ok)})
    return {"ok": bool(ok), "detail": detail}


def integrity(db, secs=60):
    con = sqlite3.connect("file:%s?mode=ro" % db, uri=True, timeout=secs)
    try:
        rows = con.execute("pragma integrity_check").fetchall()
    finally:
        con.close()
    return [list(r) for r in rows[:5]]


def stats(db):
    d = {}
    con = sqlite3.connect("file:%s?mode=ro" % db, uri=True, timeout=60)
    try:
        d["sessions"] = con.execute("select count(*) from sessions").fetchone()[0]
        d["by_source"] = con.execute(
            "select source, count(*) from sessions group by source order by 2 desc").fetchall()
        d["page_count"] = con.execute("pragma page_count").fetchone()[0]
        d["freelist"] = con.execute("pragma freelist_count").fetchone()[0]
        d["journal_mode"] = con.execute("pragma journal_mode").fetchone()[0]
    finally:
        con.close()
    return d


def to_delete_mode(db):
    """WAL -> DELETE on the pruned copy, then prove it from the bytes on disk."""
    con = sqlite3.connect(db, timeout=60)
    try:
        con.execute("pragma busy_timeout=60000")
        mode = con.execute("pragma journal_mode=DELETE").fetchone()[0]
    finally:
        con.close()
    with open(db, "rb") as f:
        head = f.read(100)
    names = sorted(n for n in os.listdir(os.path.dirname(db)) if n.startswith("state.db"))
    side = [n for n in names if n.endswith(("-wal", "-shm", "-journal"))]
    return {"journal_mode": mode, "header_18_19": [head[18], head[19]], "state_db_files": names,
            "side_files": side, "size": os.path.getsize(db)}


def main():
    days = int(sys.argv[1])
    ids_out = sys.argv[2]
    out = {"days": days}
    t0 = time.time()

    from persistence_assembly import open_persistence, open_store_admin, profile_scope  # noqa: E402
    from gateway.session_ingress_media import native_inputs_root  # noqa: E402
    from session_retention import run_auto_prune_and_vacuum  # noqa: E402

    scope = profile_scope()
    home = str(scope.profile_dir)
    db = os.path.join(home, "state.db")
    out["home"] = home
    out["size_before"] = os.path.getsize(db)
    with open(db, "rb") as f:
        head = f.read(100)
    out["header_before"] = [head[18], head[19]]
    out["before"] = stats(db)

    # 1. the copy is sound BEFORE anything is written to it
    t = time.time()
    out["pre_integrity"] = integrity(db)
    out["secs_pre_integrity"] = round(time.time() - t, 1)
    out["c1_copy_sound"] = check("integrity_check ok before prune", out["pre_integrity"] == [["ok"]],
                                 out["pre_integrity"])
    if not out["c1_copy_sound"]["ok"]:
        out["failed"] = "c1"
        return finish(out, t0)

    # 2. the gateway's own prune + VACUUM
    store = open_persistence(scope, eager=True)
    try:
        cands = store.maintenance.list_prune_candidates(days)
        ids = []
        for c in cands:
            v = getattr(c, "session_id", None)
            if v is None and hasattr(c, "_asdict"):
                v = c._asdict().get("session_id") or c._asdict().get("id")
            if v is None:
                v = vars(c).get("session_id") if hasattr(c, "__dict__") else None
            ids.append(v)
        out["candidates"] = len(ids)
        with open(ids_out, "w", encoding="utf-8") as f:
            json.dump(ids, f)
        t = time.time()
        out["result"] = run_auto_prune_and_vacuum(
            store, open_store_admin(scope, read_only=False), store_home=scope.profile_dir,
            media_root=str(native_inputs_root()), retention_days=days,
            min_interval_hours=0, min_vacuum_interval_days=0, vacuum=True, sessions_dir=None)
        out["secs_prune_vacuum"] = round(time.time() - t, 1)
    finally:
        store.close()

    res = out["result"]
    ids_ok = bool(ids) and all(isinstance(i, str) and i for i in ids)
    out["ids_ok"] = ids_ok
    out["id_sample"] = ids[:3]
    out["c2_pruned"] = check("prune ran and vacuumed",
                             isinstance(res, dict) and not res.get("skipped")
                             and int(res.get("pruned") or 0) >= 1000 and res.get("vacuumed") is True,
                             res)
    out["c2b_ids"] = check("every pruned candidate carries a usable session id", ids_ok)
    if not out["c2_pruned"]["ok"] or not ids_ok:
        out["failed"] = "c2"
        return finish(out, t0)

    # 3. back to the live on-disk journal mode
    out["mode_fix"] = to_delete_mode(db)
    mf = out["mode_fix"]
    out["c3_delete_mode"] = check("journal_mode delete on disk, no side file",
                                  mf["journal_mode"] == "delete" and mf["header_18_19"] == [1, 1]
                                  and not mf["side_files"], mf)
    if not out["c3_delete_mode"]["ok"]:
        out["failed"] = "c3"
        return finish(out, t0)

    # 4. the pruned copy is sound AFTER
    out["size_after"] = os.path.getsize(db)
    t = time.time()
    out["post_integrity"] = integrity(db)
    out["secs_post_integrity"] = round(time.time() - t, 1)
    out["after"] = stats(db)
    out["c4_result_sound"] = check("integrity_check ok after prune", out["post_integrity"] == [["ok"]],
                                   out["post_integrity"])
    if not out["c4_result_sound"]["ok"]:
        out["failed"] = "c4"
        return finish(out, t0)
    out["c5_size_dropped"] = check("size at least halved", out["size_after"] < out["size_before"] * 0.5,
                                   [out["size_before"], out["size_after"]])
    out["failed"] = None if out["c5_size_dropped"]["ok"] else "c5"
    return finish(out, t0)


def finish(out, t0):
    out["checks"] = CHECKS
    out["total_secs"] = round(time.time() - t0, 1)
    print(json.dumps(out, default=str, ensure_ascii=False))
    return 1 if out.get("failed") else 0


if __name__ == "__main__":
    sys.exit(main())
