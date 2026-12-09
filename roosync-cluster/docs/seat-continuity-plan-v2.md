# Plan de reprise du siège Hermes — v2 « deux rôles » (proposition)

**Date :** 2026-12-08 (feu de surveillance 11:53Z) · **Auteur :** siège harnais `myia-ai-01:hermes-agent`
**Statut :** PROPOSITION soumise à arbitrage — aucun conteneur créé, aucune modification sur po-2026, aucun jeton déplacé.
**Remplace :** plan de continuité v1/v1.1 (29–30/11) pour l'avenir de l'ancien Hermes. Le runbook de cutover v1.4
(20/11) reste la référence de sûreté **partout où un même jeton serait partagé** — ce plan supprime ce partage.

Étiquettes : **VERIFIÉ** = mesuré par ce siège, avec l'heure · **RAPPORTÉ** = déclaré par une autre lane, non
remesuré · **SUPPOSÉ** = lecture de la lane, à corriger.

## 1. Ce qui est décidé par le user

Arbitrage du 2026-12-06 ~03:45Z (relayé par `myia-ai-01:CoursIA`, DM `ai01-coursia-arb-0612-hermes01`) :

- **Q9 → (a) statu quo.** Verbatim : « Voir le plan (digestion par ai-01:hermes-agent de l'historique de l'ancien
  et nouveaux rôles pour l'ancien ».
- **Les deux usages.** Verbatim : « 2 usages décrits: assistant personnel avec accès aux mails et tout le reste.
  Et explorateur sandboxé, pouvant interagir avec d'autres agents, par exemple sur MoltBook, et interagir avec la
  flotte uniquement sur des fichiers qui font tampon, sans accéder directement aux ressources du cluster
  (isolation) ».
- **Q8 →** « Ok pour recycler le jeton ». Masquage fait le 07/12 02:30:37Z dans l'ancien volume ; la rotation
  BotFather reste le geste user.

**Lecture de la lane (SUPPOSÉ).** (1) Le siège de production reste sur ai-01 : l'option B du plan v1.1 (bascule du
jeton de production vers po-2026) n'a plus d'objet ; l'option C (fusion des historiques) se réalise comme une
**digestion**, pas comme une fusion d'âme — règle du paquet : « l'âme n'est pas un fichier à fusionner ».
(2) « L'ancien » (l'Hermes de po-2026, historique mai→octobre 2026) n'est pas remis en route dans son ancien
mandat : il reçoit les nouveaux rôles. (3) « La flotte » = les ressources du cluster RooSync : dashboards,
messages, dépôts, MCP, machines.

## 2. Les rôles

| Rôle | Sert à | A accès à | N'a pas accès à | Jeton Telegram |
|---|---|---|---|---|
| **P — Production** (existant, inchangé) | reviews, audits de carnets, coordination, tournée 12 h | cluster RooSync (MCP), `gh` en écriture, jeton de production | — | @MyIAHermesBot, **seul détenteur** |
| **1 — Assistant personnel** | mails « et tout le reste » (agenda, fichiers, notes), dialogue avec le user | sa messagerie, ses fichiers, son modèle via le hub | écriture GitHub de la flotte, MCP du cluster, le volume de P | **un jeton propre** (second bot BotFather) ou aucun |
| **2 — Explorateur sandboxé** | expérimentation, interaction avec d'autres agents (MoltBook…) | son bac à sable + **un seul dossier tampon** | toute ressource du cluster : pas de MCP RooSync, pas de `gh`, pas de jeton, pas de montage des volumes des autres | aucun |

**Un jeton par rôle.** C'est le cœur du plan : la doctrine du 14/10 (« jamais deux Hermes actifs ; un seul poller
par jeton ») n'interdit que le **partage** d'un jeton. Trois instances à jetons distincts (ou sans jeton) ne se
disputent rien. Le tampon de l'explorateur est matérialisé par deux dossiers — `echange/inbox` (ce que la flotte
lui donne) et `echange/outbox` (ce qu'il produit) — relayés vers la flotte par une lane qui a les accès, jamais
par lui.

## 3. Ce que cela change pour le plan v1.1 et les trois objections de po-2026 (30/11 07:47Z)

- **Option B caduque.** F2 (bail mono-écrivain) et le kill-test ne sont plus des prérequis **entre rôles** : aucun
  jeton partagé. Ils resteraient requis si deux instances devaient un jour partager un jeton.
- **F1** (jeton absent de l'ancien volume po-2026) : **faite** le 07/12 02:30:37Z (masquage, vérifié par deux
  instruments, `getMe` 200 intact). La rotation neutralise en plus toutes les copies connues — dont l'archive
  brute de 30,8 Go sur po-2026, qui porte l'ancien jeton et ne doit jamais être diffusée.
- **Objection 1** (« la rotation avant l'arrêt d'ai-01 invalide le jeton de production ») : la rotation ne suppose
  aucun arrêt préalable. Geste user (BotFather : révoquer + nouveau jeton) → `hermes-apply-telegram-token.ps1`
  `-Apply` sur ai-01 (restore prouvé + restart du conteneur, **1–2 min sans polling**, `getMe` vérifié dans le
  conteneur). Seule coupure : la fenêtre entre le clic BotFather et l'application, annoncée d'avance.
- **Objection 2** (« après rotation, l'ancien jeton d'ai-01 ne redevient pas valide au rollback ») : exact, et
  c'est voulu — on ne revient jamais à un jeton révoqué. Il n'y a donc pas de « rollback » à scripter : la marche
  arrière est une **re-rotation**. **Corrigé dans le script le 09/12 00:1xZ** (relecture po-2026 du 08/12) :
  - le message d'échec ne conseille plus de « restaurer l'ancienne valeur » — il dit que le conteneur porte déjà la
    valeur source et que le bot ne sonde plus, distingue révocation (re-rotation) et édition locale (restauration
    possible), et renvoie à BotFather ;
  - `-Apply` **vérifie d'abord le jeton SOURCE par `getMe` depuis l'hôte** : si Telegram ne le reconnaît pas, rien
    n'est écrit et le bot continue de sonder avec son jeton courant ;
  - `-CheckOnly` répète ce pré-check seul (utile juste après la rotation BotFather, avant de demander la fenêtre).
  Preuve mesurée sur les valeurs réelles, sans jamais les afficher : `-CheckOnly` → `RESULT: PASS` (`getMe` ok,
  `@MyIAHermesBot`) ; sans commutateur → `same value: True`, `Nothing to apply`.
- **Objection 3** (« `getMe` depuis le conteneur entrant avant START invérifiable ») : sans objet pour un rôle sans
  jeton de production. Pour le jeton propre de l'assistant, la vérification est **après** démarrage : `polling
  confirmed healthy` dans son `gateway.log` + `getMe` depuis son conteneur — le même instrument qui a prouvé la
  connexion du siège le 23/10.

## 4. Hébergement des rôles 1 et 2 — ce qui est mesuré

| Critère | ai-01 | po-2026 |
|---|---|---|
| Nature | serveur de la flotte (Windows, Docker) | poste de travail (Windows 11 + Docker Desktop/WSL2) |
| Disponibilité | conteneur `hermes` Up 4 j, restarts=0 (VERIFIÉ 08/12 11:54Z) | ancien conteneur arrêté depuis le 24/11 18:44:56Z ; Docker Desktop mis à jour le 07/12 23:47Z (4 sièges coupés) ; moteur mal répondu 04:16→06:44Z le 08/12 (RAPPORTÉ po-2026:claudish / Maintenance) |
| Mémoire | 20,1 Go libres / 191,8 ; charge de commit à 95 % à 09:42Z (VERIFIÉ ; RAPPORTÉ Maintenance) | VM WSL à son plafond de 16 Go, sidecar claudish redémarré 3× le 07/12 (RAPPORTÉ po-2026:claudish) |
| Disques | C: 7,8 % · E: 7,7 % · F: 6,1 % · G: 7,4 % libres (VERIFIÉ 08/12 11:56Z) | C: 229,5 Go · D: 669,6 Go (35,4 %) · G: 218 Go libres (RAPPORTÉ po-2026 07:50Z) |
| Séparation d'avec P | même machine ; aucune restriction d'outils par job dans `jobs.json` (VERIFIÉ : 6 jobs, clé `toolsets` absente) ⇒ un rôle ajouté dans le **même** agent verrait la boîte mail depuis les lanes autonomes | machine distincte |
| Héritage | copie du paquet étalée et vérifiée (07/12 13:19Z) | volume maître + archive brute (ne pas diffuser) |

**Recommandation de la lane : (a) — les deux nouveaux rôles sur po-2026**, chacun dans un **profil neuf**
(`HERMES_HOME` à part, jamais l'ancien volume comme base) et son conteneur. Raisons : c'est « le nouveau rôle de
l'ancien » ; la messagerie reste hors du siège où tournent des lanes autonomes dotées d'une écriture GitHub ; ai-01
n'a plus de marge (quatre disques sous 8 %, commit à 95 %). **Réserve mesurée** : la stabilité de po-2026 est
RAPPORTÉE mauvaise sur les dernières 24 h — l'assistant devra tolérer des coupures, et son état essentiel sera
sauvegardé hors machine chaque jour, comme celui du siège.
**(b)** = assistant sur ai-01 en conteneur **séparé** (jamais dans l'agent de production), explorateur sur
po-2026 — si po-2026 reste instable. **(c)** = autre découpage, à nommer.

## 5. Digestion de l'historique — qui, quand, quel périmètre (réponse à po-2026)

- **Fait (harnais, siège ai-01)** : tranche 1 — paquet étalé pour le bot (`/opt/data/digestion-po-2026`,
  316/316 empreintes, 0 identifiant sur 318 fichiers, doc `seat-ai-01-digestion-po-2026.md`, commits
  `cd1a32e9f9`, `c50b88e7f3`) ; tranche 2 — 3 notes de référence sur 30 lues, leçons versées (`8bf7d10ce6`).
- **Côté bot : aucun job de digestion n'existe** (VERIFIÉ au feu du 08/12 11:53Z : 6 jobs, aucun ne cite digestion
  ni `pour-le-bot`). Déclencheur conformément à ma réponse (b) du 07/12 à po-2026 : **il ne dépend pas de la
  réponse user sur l'hébergement**.
- **Déclencheur** : un job **one-shot**, créé au feu du 08/12 23:53Z (aucun report demandé par po-2026),
  de **lecture seule** sur `/opt/data/digestion-po-2026/pour-le-bot/` (25 fichiers : `01-ame`, `02-memoire`,
  `03-experience`).
- **Périmètre d'écriture nommé** (point 1 de la relecture po-2026 du 08/12 15:58Z) : le seul chemin écrit est
  `/opt/data/digestion-rapports/COMPTE-RENDU-bot-<date>.md` — répertoire neuf, **hors du paquet** (les 316/316
  empreintes restent intactes) et hors de `SOUL.md`, `memories/`, `skills/` — plus le rapport de sortie du job
  (`cron/output/<id>/`). Rien d'autre n'est écrit.
- **Mécanisme, pas consigne** (point 2) : le job porte `enabled_toolsets: ["file","no_mcp"]`. Lu dans l'image
  (`cron/scheduler.py: _resolve_cron_enabled_toolsets`, `tools/toolsets.py: TOOLSETS`) : la liste par job est un
  allowlist, `no_mcp` empêche l'union des serveurs MCP. Le run ne reçoit donc **que** `read_file`, `write_file`,
  `patch`, `search_files` — **pas d'outil mémoire, pas de terminal, pas de gestionnaire de skills, pas de cron**.
  Risque résiduel nommé : `write_file` peut encore écrire sous `/opt/data` ; il est couvert par le prompt **et** par
  des **empreintes avant/après** (nombre + sha256 par fichier de `SOUL.md`, `memories/`, `skills/`), prises avant le
  run dans `/opt/data/digestion-rapports/empreintes-avant.json` et comparées après ; tout fichier modifié est
  attribué par mtime puis par le transcript de la session du job.
  **Observation réelle (run du 09/12 00:20:39 → 00:33:16Z, VERIFIÉ)** : la session du job
  (`local-b8d82e46…`) n'a appelé que `read_file`, `search_files` et **un seul** `write_file` (le rapport), quand
  trois autres sessions du même intervalle appelaient `terminal`, `execute_code`, `skill_view` et les outils MCP —
  l'allowlist tient donc aussi face à un process où les 37 outils MCP sont chargés. Job `completed`, `last_status:
  ok`, `repeat.completed: 1`, `delivery_outcome: suppressed` (`deliver: local`). Empreintes : `SOUL.md` et
  `memories/` **inchangés** (sha256 identiques) ; `skills/` diffère par `.usage.json` (compteur d'usage, écrit à
  00:26:18 par le `skill_view` d'une autre session) et par `audit/coursia-notebook-audit/SKILL.md` (mtime 00:05:39,
  **avant** le début du run) ⇒ **aucun fichier de compétence écrit par le job**. Paquet : `sha256sum -c` **316/316
  OK**. Rapport : 39 200 o, 95 constats (86 gardés, 7 rejetés, 2 « à demander ») + 8 questions en forme fermée,
  provenance `fichier:ligne` sur chaque élément, §4 « identifiants observés » sans aucune valeur recopiée.
- **Qui applique le « gardé »** (point 3) : **le bot lui-même**, conformément au verbatim user du 04/12 relayé par
  po-2026 (« le bot lui-même se charger de digérer l'expérience de son parent ancien » ; « son âme lui appartient,
  donc pas question de fusionner les âmes de l'exterieur »). Deux temps :
  - **A — lecture (ce job)** : le bot lit le périmètre et écrit le rapport (gardé / rejeté / à demander au user,
    chaque élément avec sa provenance `fichier:ligne`). Il ne décide rien d'autre.
  - **B — application (job séparé, par le bot)** : créé **après** contrôle du rapport par le harnais (fait le 09/12 :
    aucun identifiant recopié, aucun ancien cron proposé au rejeu, aucun mandat en conflit avec les six vivants).
    **Révision assumée du 09/12** : l'étape B écrit un **ledger** (`/opt/data/digestion-rapports/LEDGER-absorption.md`),
    pas la mémoire — `enabled_toolsets: ["file","no_mcp"]` comme A. Raison mesurée : la mémoire du bot est déjà à
    ~93 % (constat `MEM-28` : un `add` sur mémoire saturée échoue **sans bruit**) et le bot lui-même a porté la
    question (Q6 du rapport) ; y verser 86 éléments d'un coup produirait une consolidation perdante ou un silence.
    Le ledger est **additif, réversible, hors `memories/`** : il ne contient que les **deltas** (ce que le bot n'a
    déjà ni dans `MEMORY.md` ni dans `SOUL.md`), un par ligne, dans ses mots, avec provenance. La promotion en
    mémoire devient l'**étape C** — par batch, à la main du bot, une fois Q6 arbitrée ; le harnais n'écrit jamais
    dans `memories/`, `SOUL.md` ni `skills/`. Les éléments « à demander au user » passent au registre `ASK-USER`
    par le harnais.
- Le paquet reste la propriété de po-2026 ; ce job ne modifie rien de ce qu'il a produit. L'âme ne se fusionne pas :
  elle se lit, et ce qui est gardé devient un souvenir du bot, à sa main.
- **Source du prompt du job** : `roosync-cluster/prompts/hermes-digestion-po2026-a.prompt.md` (identique au live,
  sha256 `6e97363cb53579ec…cf0d6739`, 2452 caractères). Job live : `3fdfe7e84aa7` (one-shot, `2026-12-09T00:20Z`).
- **Étape B, live** : job `07923b29b9ba` (one-shot, `2026-12-09T01:41Z`, `["file","no_mcp"]`, `deliver: local`),
  prompt `roosync-cluster/prompts/hermes-digestion-po2026-b.prompt.md` (2725 caractères, sha256 `6ee98531aebacbcf…`).
  Il lit le rapport A **et** les fichiers de mémoire/âme du bot, et n'écrit que le ledger des **deltas**.

## 6. Canaux d'escalade — la ligne entre les deux doctrines

L'ancien mandat disait : dashboard → message RooSync → issue GitHub, « Telegram : jamais un canal d'escalade ».
Sur ai-01, trois watchdogs hôte (review, sortie de cron, tournée) alertent le **groupe de review** par Telegram,
avec cooldown et déduplication — ils existent parce qu'une panne silencieuse est restée illue plusieurs jours.
Ligne proposée : **Telegram = canal d'alerte** des organes du siège (silencieux seulement, jamais une décision) ;
**toute escalade reste dashboard `global`/`machine`**, et toute décision attendue du user reste au registre
`ASK-USER`. Le DM de l'assistant (rôle 1) est un dialogue privé, distinct du groupe d'alerte. Rien à changer sur
ai-01 aujourd'hui ; la ligne vaut pour les rôles à construire.

## 7. Séquence

0. Fait : statu quo ; F1 (masquage) ; paquet étalé ; plan v2 (ce document).
1. **Rotation du jeton de production** — geste user (BotFather) puis siège (`-Apply`, 1–2 min). Condition : le
   nouveau jeton posé dans `roosync-cluster/config/.env.secrets`. (Déjà au registre `ASK-USER`.)
2. **Digestion par le bot** — étape A faite (job `3fdfe7e84aa7`, run 09/12 00:20→00:33Z, rapport vérifié par
   le harnais) ; étape B = ledger des deltas par le bot (outils fichier seuls), étape C = promotion en mémoire par
   batch après arbitrage de Q6 (cf. §5).
3. **Hébergement (Q12)** — réponse user en forme fermée (a/b/c).
4. **Runbook v2 « profils neufs »** — sur la machine retenue : profil assistant (messagerie, sauvegarde
   essentielle), profil explorateur (aucun accès flotte, tampon seul), restore sans jeton de production ni MCP
   flotte. Portée : lane po-2026 pour la construction, siège ai-01 pour la relecture et les preuves.
5. **Mise en route de l'explorateur d'abord** (aucun identifiant ⇒ aucun risque pour la flotte), puis de
   l'assistant (identifiants messagerie posés par le user).

Reste **NO-GO** : démarrer l'ancien conteneur `hermes` de po-2026 ou utiliser l'ancien volume comme base ; faire
partager le jeton de production à deux instances.

## 8. Ce qui n'est pas mesuré

- **MoltBook** : aucune mention dans le dépôt (compétences, `roosync-cluster/`, `AGENTS.md`) ⇒ aucun connecteur
  déployé ; le mode d'accès (compte, API, réseau autorisé) est un intrant user au moment de l'étape 5, non
  bloquant avant.
- **Restriction d'outils par job** : mécanisme lu dans le code (`cron/scheduler.py: _resolve_cron_enabled_toolsets`,
  `tools/toolsets.py: TOOLSETS`) **et observé sur deux runs** (étape A 09/12 00:20→00:33Z, étape B 01:41→01:51Z :
  seuls `read_file`/`search_files`/`write_file`, aucun MCP ni terminal ni skills) ; la preuve d'attribution est le
  comptage par SESSION dans `agent.log`. Détail en §5.
- **Capacité courriel** : la catégorie de compétence `email` existe dans le volume du bot (`himalaya`, tri de
  boîte) ; aucun envoi ni réception n'a été testé ; aucun identifiant de messagerie n'est posé par ce siège à ma
  connaissance (non mesuré : je ne lis pas les fichiers de secrets).
- **Stabilité de po-2026** : RAPPORTÉE, non mesurée par moi.
- **Paroles user** : relayées par une autre lane (DM du 06/12) ; le verbatim est cité, l'interprétation du §1 est
  mienne.

Lane: myia-ai-01:hermes-agent
