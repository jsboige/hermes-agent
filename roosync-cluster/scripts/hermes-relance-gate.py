#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Garde de relance du tour cluster (lane myia-ai-01:hermes-agent).

Le compte des relances SORT DU MODELE : ce script lit le ledger d'etat et
imprime trois listes que le prompt du tour consomme (bloc « Script Output »).

    REMINDERS_ALLOWED=oui|none
    MAY_REMIND=<repo>#<num>[, ...]           0 ou 1 relance depuis le dernier mouvement
    CLOSED_QUESTION_ONLY=<repo>#<num>[, ...] 2 relances ou plus -> UNE question fermee, pas de relance
    OUT=<repo>#<num>[, ...]                 sorti des relances -> rien

Regles (decision du coordinateur, roo-extensions #5868, 29/12 00:59Z) :
- compte illisible sur une entree -> CLOSED_QUESTION_ONLY (jamais MAY_REMIND) ;
- issue qui a bouge depuis sa derniere relance -> le compte repart a 0 ;
- ledger illisible / script en echec -> REMINDERS_ALLOWED=none (fail-closed) ;
- l'etat (updated_at) est lu a l'API dans le budget de 6 appels gh du tour :
  UN appel GraphQL, avec des alias, pour tous les dossiers a 2 relances ou plus ;
- la sortie n'est JAMAIS vide : un stdout vide fait passer le tour en
  « script produced no output, skipping AI call » (cron/scheduler.py) et le
  tour ne posterait rien.

Sortie : texte simple sur stdout. Aucun secret n'est imprime.
"""

import json
import os
import re
import sys
import urllib.error
import urllib.request

HERMES_HOME = os.environ.get("HERMES_HOME") or "/opt/data"
LEDGER = os.path.join(HERMES_HOME, "relance-issues-ledger.json")
GITHUB_API = "https://api.github.com/graphql"

# -- compte de relances -------------------------------------------------------------
# « 2026-12-29T00:49:15Z hermes T#285 (5e) ; relance-issues-... » -> 5
_COUNT_RE = re.compile(r"\((\d+)\s*(?:e|re|er)\b")
# premiere date de la chaine « rel »
_DT_RE = re.compile(r"(\d{4}-\d{2}-\d{2})[T ](\d{2}):(\d{2})")
# Une minute « x » (12:2xZ) est un horodatage approximatif : elle vaut 00.
_XMIN_RE = re.compile(r"(\d{4}-\d{2}-\d{2})[T ](\d{2}):(\d{2})x")

OUT_TOKENS = ("SORTI DES RELANCES", "RELANCE RETIREE", "ANNULEE")


def _norm_dt(text):
    """Return an aware UTC datetime from a ledger timestamp, or None."""
    if not text:
        return None
    text = str(text).strip()
    m = _XMIN_RE.search(text)
    if m:
        text = f"{m.group(1)}T{m.group(2)}:{m.group(3)}:00+00:00"
    m = _DT_RE.search(text)
    if not m:
        return None
    try:
        from datetime import datetime, timezone

        return datetime.strptime(
            f"{m.group(1)}T{m.group(2)}:{m.group(3)}:00", "%Y-%m-%dT%H:%M:%S"
        ).replace(tzinfo=timezone.utc)
    except Exception:
        return None


def _first_dt(text):
    m = _XMIN_RE.search(text or "") or _DT_RE.search(text or "")
    if not m:
        return None
    try:
        from datetime import datetime, timezone

        return datetime.strptime(
            f"{m.group(1)}T{m.group(2)}:{m.group(3)}:00", "%Y-%m-%dT%H:%M:%S"
        ).replace(tzinfo=timezone.utc)
    except Exception:
        return None


def _token():
    for name in ("GH_TOKEN", "GH_TOKEN_JSBOIGE"):
        tok = os.environ.get(name)
        if tok and tok.strip():
            return tok.strip()
    env_path = os.path.join(HERMES_HOME, ".env")
    try:
        with open(env_path, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                if line.startswith("GH_TOKEN="):
                    return line.split("=", 1)[1].strip().strip("'\"")
    except Exception:
        pass
    return None


def _api_updated(candidates):
    """One GraphQL call: {repo: {num: (updated_at, state)}} for the given candidates.

    candidates: list of (repo_full, number). Returns (mapping, error_or_None).
    """
    mapping = {}
    if not candidates:
        return mapping, None
    parts = []
    index = []
    for repo, num in candidates:
        owner, _, name = repo.partition("/")
        alias = f"r{len(index)}"
        parts.append(
            f'{alias}: repository(owner: "{owner}", name: "{name}") '
            f'{{ i: issue(number: {num}) {{ updatedAt state }} }}'
        )
        index.append((alias, repo, num))
    query = "query { " + " ".join(parts) + " }"
    body = json.dumps({"query": query}).encode("utf-8")
    req = urllib.request.Request(
        GITHUB_API,
        data=body,
        headers={
            "Authorization": f"bearer {_token()}",
            "Content-Type": "application/json",
            "User-Agent": "hermes-relance-gate",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=25) as resp:
            payload = json.loads(resp.read().decode("utf-8", "replace"))
    except Exception as exc:  # reseau, 403, 429, JSON invalide
        return mapping, f"{type(exc).__name__}: {exc}"[:160]
    data = payload.get("data") or {}
    for alias, repo, num in index:
        node = (data.get(alias) or {}).get("i") or {}
        if node.get("updatedAt"):
            mapping[(repo, num)] = (node.get("updatedAt"), node.get("state"))
    return mapping, None


def _emit(may, cqo, out, allowed, note):
    print(f"REMINDERS_ALLOWED={allowed}")
    print("MAY_REMIND=" + ", ".join(may))
    print("CLOSED_QUESTION_ONLY=" + ", ".join(cqo))
    print("OUT=" + ", ".join(out))
    print(f"NOTE={note}")


def main():
    try:
        with open(LEDGER, encoding="utf-8") as fh:
            doc = json.load(fh)
        if not isinstance(doc, dict):
            raise ValueError("ledger root is not an object")
    except Exception as exc:
        _emit(
            [],
            [],
            [],
            "none",
            f"LEDGER ILLISIBLE ({type(exc).__name__}) : aucune relance et aucune question fermee "
            f"autorisee dans ce tour.",
        )
        return 0

    entries = []
    for repo, block in doc.items():
        if repo.startswith("_") or not isinstance(block, dict):
            continue
        for num, entry in block.items():
            if num.startswith("_") or not isinstance(entry, dict):
                continue
            entries.append((repo, num, entry))

    may, cqo, out = [], [], []
    to_verify = []  # (repo, num) dont le compte >= 2 sans mouvement connu
    for repo, num, entry in entries:
        ref = f"{repo}#{num}"
        cls = str(entry.get("c") or "").upper()
        rel = str(entry.get("rel") or "")
        st = str(entry.get("st") or "")
        st_up = st.upper()

        if any(tok in st_up for tok in OUT_TOKENS):
            out.append(ref)
            continue
        if "RETIREE" in st_up or "ANNUL" in st_up:
            out.append(ref)
            continue
        if cls == "USER_GATED":
            out.append(ref)
            continue

        rel_dt = _first_dt(rel)
        mv_dt = _norm_dt(entry.get("mv"))
        if not rel.strip():
            # jamais relancee -> compte 0 -> une relance possible
            may.append(ref)
            continue
        if mv_dt and rel_dt and mv_dt > rel_dt:
            # mouvement connu depuis la derniere relance -> compte remis a 0
            may.append(ref)
            continue
        m = _COUNT_RE.search(rel)
        if not m:
            # compte illisible -> jamais dans MAY_REMIND
            cqo.append(ref)
            continue
        count = int(m.group(1))
        if count <= 1:
            may.append(ref)
            continue
        to_verify.append((repo, num))

    note = ""
    if to_verify:
        api, err = _api_updated(to_verify)
        if err:
            for repo, num in to_verify:
                cqo.append(f"{repo}#{num}")
            note = (
                f"API indisponible ({err}) : les {len(to_verify)} dossiers a 2 relances ou plus sont "
                f"classes CLOSED_QUESTION_ONLY (choix prudent). "
            )
        else:
            for repo, num in to_verify:
                ref = f"{repo}#{num}"
                info = api.get((repo, num))
                moved = False
                if info:
                    upd = _norm_dt(info[0])
                    rel_dt = None
                    for r, n, e in entries:
                        if r == repo and n == num:
                            rel_dt = _first_dt(str(e.get("rel") or ""))
                            break
                    if upd and rel_dt and upd > rel_dt:
                        moved = True
                    if info[1] and str(info[1]).upper() == "CLOSED":
                        out.append(ref)
                        continue
                if moved:
                    may.append(ref)
                else:
                    cqo.append(ref)
            note = (
                f"etat lu a l'API en 1 appel GraphQL pour {len(to_verify)} dossiers ; "
                f"budget du tour : 6 appels gh. "
            )
    else:
        note = "Aucun dossier a 2 relances ou plus sans mouvement connu ; aucune appel API n'a ete necessaire. "

    may = sorted(set(may))
    cqo = sorted(set(cqo))
    out = sorted(set(out))
    _emit(may, cqo, out, "oui", note + "Listes calculees depuis le ledger d'etat.")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:  # fail-closed : on n'autorise rien plutot que de se taire
        _emit(
            [],
            [],
            [],
            "none",
            f"ERREUR DU GARDE ({type(exc).__name__}: {exc}) : aucune relance et aucune question "
            f"fermee autorisee dans ce tour.",
        )
        sys.exit(0)
