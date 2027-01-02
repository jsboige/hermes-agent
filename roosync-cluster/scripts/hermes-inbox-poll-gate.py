#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Contrôle préalable (wake-gate) du job `hermes-inbox-poll` — siège myia-ai-01:hermes-agent.

Demande `myia-ai-01:roo-extensions` (#1997, 30/12 22:34Z ; réponse du 31/12 01:30Z) :
« un contrôle préalable avant le 05/01 » — ne pas lancer le modèle quand la boîte est vide.

MECANIQUE (cron/scheduler_pregate.py, cron/scheduler.py) :
- le champ `script` du job est un WAKE-GATE : stdout vide => l'agent n'est PAS appele
  (« script produced no output, skipping AI call ») ; sortie non vide => le stdout est
  injecte en tete du prompt (« ## Script Output ») et l'agent tourne ;
- un script en erreur n'annule PAS le job : l'agent tourne quand meme. La securite vient
  donc de la PHRASE FAIL-OPEN de ce script, pas du scheduler.

REGLE : stdout vide SI ET SEULEMENT SI la boite n'a rien a traiter.
Boite lue = la boite du siege (`as: myia-ai-01:hermes-agent`) PLUS la copie machine
(lue sans `as`, comme le fait le job). Une des deux non vide => on reveille.

Sortie : texte court sur stdout (jamais de secret). Aucun secret n'est imprime.
Lecture seule : ce script n'ecrit rien, ne marque aucun message lu.
"""

import json
import os
import sys
import urllib.error
import urllib.request

RSM_URL = os.environ.get("RSM_MCP_URL", "http://192.168.0.47:9090/roo-state-manager/mcp")
SEAT = "myia-ai-01:hermes-agent"
HERMES_HOME = os.environ.get("HERMES_HOME") or "/opt/data"
TIMEOUT = float(os.environ.get("GATE_HTTP_TIMEOUT", "45"))

_SESSION = {"id": None}


def _token():
    """Bearer du proxy MCP — lu, jamais imprime."""
    env = os.environ.get("MCP_AUTH_TOKEN")
    if env:
        return env.strip()
    for path in (os.path.join(HERMES_HOME, ".env.secrets"), os.path.join(HERMES_HOME, ".env")):
        try:
            with open(path, encoding="utf-8") as fh:
                for line in fh:
                    if line.startswith("MCP_AUTH_TOKEN="):
                        return line.strip().split("=", 1)[1]
        except OSError:
            continue
    return ""


def _post(payload, timeout=TIMEOUT):
    headers = {
        "Content-Type": "application/json",
        "Accept": "application/json, text/event-stream",
    }
    token = _token()
    if token:
        headers["Authorization"] = "Bearer " + token
    if _SESSION["id"]:
        headers["Mcp-Session-Id"] = _SESSION["id"]
    req = urllib.request.Request(RSM_URL, data=json.dumps(payload).encode(), headers=headers, method="POST")
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        sid = resp.headers.get("Mcp-Session-Id") or resp.headers.get("mcp-session-id")
        if sid:
            _SESSION["id"] = sid
        body = resp.read().decode("utf-8", "replace")
    # Le corps peut etre un JSON unique, un flux SSE ("data: {...}") ou un JSON multiligne :
    # on extrait le premier objet JSON complet, quel que soit l'habillage.
    text = body
    if not text.lstrip().startswith("{"):
        parts = [ln.strip()[5:].strip() for ln in body.splitlines() if ln.strip().startswith("data:")]
        text = "\n".join(parts) if parts else body
    start = text.find("{")
    if start < 0:
        raise ValueError("reponse JSON illisible")
    try:
        obj, _end = json.JSONDecoder().raw_decode(text[start:])
    except ValueError as exc:
        raise ValueError("reponse JSON illisible: %s" % str(exc)[:80])
    return obj


def rsm(tool, args):
    _post({"jsonrpc": "2.0", "id": 1, "method": "initialize",
           "params": {"protocolVersion": "2024-11-05", "capabilities": {},
                      "clientInfo": {"name": "hermes-inbox-poll-gate", "version": "1.0"}}})
    try:
        _post({"jsonrpc": "2.0", "method": "notifications/initialized", "params": {}})
    except Exception:
        pass
    res = _post({"jsonrpc": "2.0", "id": 2, "method": "tools/call",
                 "params": {"name": tool, "arguments": args}})
    if "error" in res:
        raise RuntimeError("erreur MCP: %s" % str(res["error"])[:120])
    payload = res.get("result") or {}
    if payload.get("isError"):
        raise RuntimeError("outil en erreur")
    text = "".join(c.get("text", "") for c in payload.get("content", []) if c.get("type") == "text")
    # Le texte de l'outil = le JSON demande, suivi d'un pied de chronometre (« [⏱ … ms] ») :
    # on ne decoque que le premier objet JSON complet.
    start = text.find("{")
    if start < 0:
        raise ValueError("sortie d'outil sans JSON")
    try:
        obj, _end = json.JSONDecoder().raw_decode(text[start:])
    except ValueError as exc:
        raise ValueError("sortie d'outil illisible: %s" % str(exc)[:80])
    return obj


def unread_of(args):
    """Nombre de non-lus d'une boite (None si la reponse n'est pas lisible)."""
    data = rsm("roosync_messages", args)
    return int(data.get("unread") or 0), data


def main():
    try:
        seat_n, seat = unread_of({"action": "inbox", "status": "unread", "limit": 20,
                                  "as": SEAT, "format": "json"})
        if seat.get("workspace_id") not in (None, "hermes-agent"):
            print("GATE_INDISPONIBLE: boite inattendue (%s) — run conserve" % seat.get("workspace_id"))
            return 0
        try:
            box_n, _box = unread_of({"action": "inbox", "status": "unread", "limit": 20,
                                     "format": "json"})
        except Exception as exc:
            print("GATE_PARTIEL: copie machine illisible (%s) — run conserve" % str(exc)[:80])
            box_n = 1
        total = seat_n + box_n
        if total == 0:
            return 0  # stdout vide => l'agent n'est pas appele
        detail = []
        for msg in (seat.get("messages") or [])[:20]:
            if str(msg.get("status", "")).lower() != "unread":
                continue
            detail.append("- %s | de %s | %s | %s" % (
                msg.get("id"), msg.get("from"), msg.get("priority"),
                str(msg.get("subject") or "")[:90]))
        print("INBOX_NON_LU: %d message(s) a traiter (siege %d, copie machine %d)" % (total, seat_n, box_n))
        for line in detail:
            print(line)
    except Exception as exc:
        print("GATE_INDISPONIBLE: %s — run conserve (fail-open)" % str(exc)[:120])
    return 0


if __name__ == "__main__":
    sys.exit(main())
