#!/usr/bin/env python3
"""Copie COHERENTE de ``state.db`` vers ``/opt/data/state-backup.db`` (API de sauvegarde SQLite).

Pourquoi un fichier ``state-backup.db`` a cote de la base : depuis la migration du
24/12, la base vit dans un volume Docker natif (``/opt/state/state.db``) et n'est
plus visible depuis le montage Windows (``/opt/data``). Les trois sauvegardes
(``hermes-backup.ps1``, ``014-roosync-backup``, copie Drive) lisent donc ce
fichier-la, jamais la base ouverte (une sauvegarde ne lit jamais une base
ouverte : la lecture passe par l'API de sauvegarde, qui voit le WAL).

Usage (dans le conteneur)::

    python3 state_backup.py --src /opt/state/state.db --dst /opt/data/state-backup.db

Ecrit ``<dst>.tmp`` puis ``os.replace`` (rename atomique) : le fichier lu par
les sauvegardes est toujours complet, jamais a moitie ecrit.

Note sur le mode ``ro`` : la source est ouverte en lecture seule. C'est sur un
volume NATIF, en WAL : la lecture ne passe pas par la connexion ecrivaine et
ne bloque aucun ecrivain (contrairement au montage 9p en ``journal_mode=delete``,
ou toute lecture passait sous le verrou exclusif - c'est ce que la migration
supprime).
"""
from __future__ import annotations

import argparse
import os
import sqlite3
import sys
import time


def main() -> int:
    ap = argparse.ArgumentParser(description="copie coherente de state.db")
    ap.add_argument("--src", default="/opt/state/state.db")
    ap.add_argument("--dst", default="/opt/data/state-backup.db")
    ap.add_argument("--timeout", type=int, default=900)
    args = ap.parse_args()

    if not os.path.isfile(args.src):
        print(f"[state-backup] source absente: {args.src}", flush=True)
        return 2

    tmp = args.dst + ".tmp"
    t0 = time.time()
    src = sqlite3.connect(f"file:{args.src}?mode=ro", uri=True, timeout=args.timeout)
    try:
        src.execute("PRAGMA busy_timeout=60000")
        mode = src.execute("PRAGMA journal_mode").fetchone()[0]
        dst = sqlite3.connect(tmp, timeout=args.timeout)
        try:
            dst.execute("PRAGMA journal_mode=DELETE")
            src.backup(dst, pages=256, sleep=0.05)
            dst.commit()
        finally:
            dst.close()
    finally:
        src.close()

    size = os.path.getsize(tmp)
    os.replace(tmp, args.dst)
    print(
        f"[state-backup] {args.src} (journal_mode={mode}) -> {args.dst} "
        f"{size} octets en {time.time() - t0:.1f}s",
        flush=True,
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
