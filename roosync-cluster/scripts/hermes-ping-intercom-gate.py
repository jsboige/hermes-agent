#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Contrôle préalable (wake-gate) du job `ping-intercom` — siège myia-ai-01:hermes-agent.

Demande `myia-ai-01:roo-extensions` (#1997, 30/12 22:34Z ; réponse du 31/12 01:30Z) :
« un contrôle préalable pour hermes-inbox-poll et ping-intercom, avant le 05/01, avec la
forme de relance-gate.py ». Mesure qui borne le périmètre (même message) : pr-review reste tel quel.

MECANIQUE (cron/scheduler_pregate.py, cron/scheduler.py) :
- le champ `script` du job est un WAKE-GATE : stdout vide => l'agent n'est PAS appele ;
  sortie non vide => stdout injecte en tete du prompt, l'agent tourne ;
- un script en erreur n'annule PAS le job : l'agent tourne quand meme => FAIL-OPEN ici.

REGLE : stdout vide SI ET SEULEMENT SI rien n'attend Hermes, sur trois sondes :
  (1) LOTS — `lot_sweep.py` du skill cluster-coordination-check (l'instrument meme du job,
      lecture seule, 60 h) ne relève AUCUN lot ouvert de sa main (leçon de l'owner du 10/12 :
      aucun lot silencieux — la garde reste jouée à CHAQUE tick, par le script, sans modèle) ;
  (2) MENTIONS — aucun message des 150 dernières minutes, ni du bot ni du système, ne vise
      Hermes (lane `hermes-agent` dans le corps, « hermes » dans la première ligne, ou un
      TAG de tâche + hermes) ;
  (3) FENETRE — la lecture couvre bien les 150 minutes (sinon on ne sait pas : on réveille).
Toute erreur, toute sortie illisible, toute fenêtre non couverte => UNE ligne sur stdout et
l'agent tourne comme avant. La dernière ligne n'est JAMAIS le JSON wakeAgent=false.

Sortie : texte court sur stdout. Aucun secret n'est imprimé. Lecture seule.
"""

import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone

RSM_URL = os.environ.get("RSM_MCP_URL", "http://192.168.0.47:9090/roo-state-manager/mcp")
HERMES_HOME = os.environ.get("HERMES_HOME") or "/opt/data"
TIMEOUT = float(os.environ.get("GATE_HTTP_TIMEOUT", "45"))
WINDOW_MIN = 150          # fenêtre du job elle-même (élargie par le harnais le 13/12)
PAGE = 60                 # messages servis par la lecture
LOT_SWEEP = os.path.join(HERMES_HOME, "skills", "cluster-ops",
                         "cluster-coordination-check", "scripts", "lot_sweep.py")
LOT_SWEEP_TIMEOUT = 170   # même borne que les appels MCP du script

LANE = re.compile(r"hermes-agent", re.I)
FIRST_LINE = re.compile(r"\bhermes\b", re.I)
TAGGED = re.compile(r"\[(TASK|WAKE|DELEGATED|ROUTE|ACK)[^\]]*\]", re.I)
ANY_TAG = re.compile(r"\[(TASK|WAKE|DELEGATED|ROUTE)[^\]]*\].*hermes|hermes.*\[(TASK|WAKE|DELEGATED|ROUTE)[^\]]*\]",
                     re.I | re.S)

_SESSION = {"id": None}


def _token():
    """Bearer du proxy MCP — lu, jamais imprimé."""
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


def _first_json(text):
    start = text.find("{")
    if start < 0:
        raise ValueError("reponse sans JSON")
    try:
        obj, _end = json.JSONDecoder().raw_decode(text[start:])
    except ValueError as exc:
        raise ValueError("JSON illisible: %s" % str(exc)[:80])
    return obj


def _post(payload, timeout=TIMEOUT):
    headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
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
    text = body
    if not text.lstrip().startswith("{"):
        parts = [ln.strip()[5:].strip() for ln in body.splitlines() if ln.strip().startswith("data:")]
        text = "\n".join(parts) if parts else body
    return _first_json(text)


def rsm(tool, args):
    _post({"jsonrpc": "2.0", "id": 1, "method": "initialize",
           "params": {"protocolVersion": "2024-11-05", "capabilities": {},
                      "clientInfo": {"name": "hermes-ping-intercom-gate", "version": "1.0"}}})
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
    # Le texte de l'outil = le JSON demandé, suivi d'un pied de chronomètre (« [⏱ … ms] »).
    return _first_json(text)


def _ts(value):
    try:
        return datetime.fromisoformat(str(value).replace("Z", "+00:00")).astimezone(timezone.utc)
    except Exception:
        return None


def open_lots():
    """(ouverts, lisible) — verdict de l'instrument de lots du job, joué sans modèle."""
    if not os.path.isfile(LOT_SWEEP):
        return ["lot_sweep.py absent"], False
    proc = subprocess.run([sys.executable, LOT_SWEEP, "--since-hours", "60", "--limit", "40"],
                          capture_output=True, text=True, timeout=LOT_SWEEP_TIMEOUT)
    out = (proc.stdout or "")
    if proc.returncode != 0:
        return ["lot_sweep rc=%s" % proc.returncode], False
    if "LOT ? (id non lisible" in out:
        return ["LOT ? (id non lisible)"], False
    verdict = ""
    for line in out.splitlines():
        if line.strip().startswith("OUVERTS"):
            verdict = line.split(":", 1)[1].strip() if ":" in line else ""
    if not verdict:
        return ["verdict OUVERTS absent"], False
    if verdict.lower() == "aucun":
        return [], True
    return [v.strip() for v in verdict.split(",") if v.strip()], True


def main():
    try:
        lots, lots_ok = open_lots()
        data = rsm("roosync_dashboard", {"action": "read", "type": "workspace",
                                          "workspace": "cluster-coordination", "section": "intercom",
                                          "intercomLimit": PAGE, "format": "json"})
        messages = ((data.get("data") or {}).get("intercom") or {}).get("messages") or []
        if not isinstance(messages, list):
            raise ValueError("messages illisibles")
        now = datetime.now(timezone.utc)
        floor = now - timedelta(minutes=WINDOW_MIN)
        hits, oldest, newest = [], None, None
        for msg in messages:
            ts = _ts(msg.get("timestamp"))
            if ts is None:
                continue
            oldest = ts if oldest is None or ts < oldest else oldest
            newest = ts if newest is None or ts > newest else newest
            if ts < floor:
                continue
            author = msg.get("author") or {}
            if (author.get("machineId"), author.get("workspace")) == ("myia-ai-01", "hermes-agent"):
                continue  # mes propres posts (« Hermes pr-review … »)
            if author.get("machineId") == "system":
                continue  # résumés de condensation
            content = str(msg.get("content") or "")
            first = content.strip().splitlines()[0] if content.strip() else ""
            if LANE.search(content) or FIRST_LINE.search(first) or ANY_TAG.search(content):
                hits.append("%s %s" % (ts.strftime("%H:%MZ"), str(msg.get("id"))[:48]))
        # Fenêtre couverte : soit la page va au-dela de la fenêtre (le plus vieux message
        # servi est plus ancien que floor), soit la page contient TOUT l'intercom (rien
        # d'omis en amont) — la fenêtre est alors couverte meme si elle est calme.
        omitted = int(((data.get("truncation") or {}).get("olderOmitted") or 0))
        covered = bool(messages) and (oldest is not None and oldest <= floor or omitted == 0)
        if hits or lots or not lots_ok or not covered:
            parts = []
            if hits:
                parts.append("%d message(s) des %d min visant Hermes: %s" % (len(hits), WINDOW_MIN, "; ".join(hits[:6])))
            if lots:
                parts.append("lots a verifier: %s" % ", ".join(lots[:6]))
            if not lots_ok:
                parts.append("verdict lots illisible (%s)" % ", ".join(lots[:2]))
            if not covered:
                parts.append("fenetre %d min non couverte par la lecture" % WINDOW_MIN)
            print("PING_INTERCOM: " + " | ".join(parts))
        # sinon : stdout vide => l'agent n'est pas appelé
    except Exception as exc:
        print("GATE_INDISPONIBLE: %s — run conserve (fail-open)" % str(exc)[:120])
    return 0


if __name__ == "__main__":
    sys.exit(main())
