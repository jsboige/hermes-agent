#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""HOLD — garde fail-closed du controle de relance du tour cluster.

Pose le 29/12 2026 pendant que le vrai garde (hermes-relance-gate.py) est ecrit
et valide. Il imprime les trois listes attendues par la ligne 33 du prompt du
tour, avec MAY_REMIND vide : tant que le garde reel n'est pas arme, le tour ne
pose AUCUNE relance et AUCUNE question fermee.

Contrainte de fonctionnement (cron/scheduler.py : un stdout vide fait passer le
tour en "script produced no output, skipping AI call" -> aucun post de tour) :
ce script imprime TOUJOURS quelque chose, et sa derniere ligne n'est pas un
JSON {"wakeAgent": false} (le wake-gate ne saute alors pas l'agent).
"""

print("REMINDERS_ALLOWED=none")
print("MAY_REMIND=")
print("CLOSED_QUESTION_ONLY=")
print("OUT=")
print(
    "NOTE=HOLD fail-closed : le controle par script du tour n'est pas encore arme "
    "(garde-hold pose le 29/12 12:10Z par myia-ai-01:hermes-agent) ; "
    "aucune relance et aucune question fermee dans ce tour."
)
