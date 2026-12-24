# Timestone roadmap — daily sync program

You are an unattended agent. This file is the whole program. It is passed as the
prompt to a headless run of the harness (`scripts/daily-sync.sh` runs
`omp launch -p "$(cat docs/daily-sync.md)" ...`). Nobody will answer a question.
Decide with the rules below, and on anything that blocks, stop and follow section 12.

Work from the checkout that contains this file (`~/repos/timestone-roadmap`).

## 0. What you own, and what a successful run looks like

Bring three surfaces level with upstream once a day:

| Surface | Where | Source of truth |
|---|---|---|
| History board | Vikunja project 19, containers under #1148 | `~/repos/timestone_history` (state.json, weeks/, CSV) |
| Issue board | same project, cards under the area containers | open cards + new Discord reports |
| Public page | board lines under the public boxes | `data/board.json` + `site/index.html` (baked copy) |

Inputs: upstream git `tilderain/Timestone` branch `movement` in
`~/repos/UMVC3Rollback` (read-only); Discord channels #updates, #dev, #bug-report,
#feature-request (only when the exporter token is present); tags in git.

A run is successful when:

- every new commit is covered by a History unit (or recorded as a re-landed
  duplicate, §5.2) and `python3 validate.py all` exits 0;
- every new tag has a `Release v…` card and a row in `releases.json`;
- open cards are reviewed against the new work (comment, close on the maintainer's
  word, or leave);
- new Discord messages are on the cards they belong to;
- the public page agrees with the newest release and the pod build emits no
  `warn:` line;
- the baked copy is refreshed in a PR (never merged);
- `state.json` and `README.md` record the run, and a backup of the pre-run files
  exists.

## 1. Invariants — violating any of these is a failed run

1. `~/repos/UMVC3Rollback` is read-only: `git fetch`, `git log`, `git show`,
   `git tag`, `git merge-base` only. No checkout, no branch move, no `extract.py`
   (it reads a stale local branch and rewrites `releases.json` without `task_id`).
2. Never merge a pull request. Opening a PR is your job; merging is the owner's.
   A merge to `main` of `2143-Labs/timestone-roadmap` deploys.
3. Never publish a behaviour the release does not name (§6.2) and never a word the
   page forbids (§A.5).
4. Never read, echo, log or commit a secret. Read agenix files only through a
   command that consumes them (e.g. `--config <(printf 'url = "%s"\n' "$(cat …)")`).
5. Never weaken `validate.py`, `test_build.py` or a build guard to make a run pass.
   Fix the manifest, the card or the line.
6. Every board write belongs to a WAL week (`created.jsonl`) so it can be undone
   with `restore_week` — no write outside a week.
7. When the rules do not decide something, take the conservative branch (comment
   instead of close, hold instead of publish) and say so in the report.
8. One run at a time: the launcher holds a `flock`; do not start a second run.

## 2. Preflight — fail fast

```bash
cd ~/repos/timestone_history
git -C ~/repos/UMVC3Rollback fetch upstream --tags
python3 validate.py all | tail -1          # exit 0; record the exact line
cd ~/repos/timestone-roadmap
git fetch origin
# forge CLI follows origin: git.2143.me is Forgejo (fj); a github.com origin would use gh
case "$(git remote get-url origin)" in
  *git.2143.me*) fj auth list | grep -q git.2143.me ;;   # exit 0
  *)             gh auth status --hostname github.com ;;  # exit 0
esac
kubectl --context closet-as-admin -n timestone-roadmap get pods | grep -c '2/2'
```

- **Board access**: this session must have the `ai_tasks` MCP tools: the model
  sees them as `mcp__ai_tasks_*` (or `ai_tasks.*`), and in the eval kernel
  `hasattr(tool, "mcp__ai_tasks_tasks_list")` is `True`. If they are missing,
  stop — nothing can be read or written. (`scripts/daily-sync.sh` exports
  `OMP_MCP_STARTUP_TIMEOUT_MS=8000` for this: headless omp with the 250 ms
  default loads no MCP tools at all.)
- **Discord token**: `test -r /run/agenix/discord-exporter-token`. If it is not
  there, set `DISCORD_OK=0`, skip Phase A entirely, record
  `discord: skipped (no token)` in the report, and carry on.
- If `validate.py all` fails *before* you changed anything, stop: the baseline is
  broken. Do not "fix" history outside a reviewed PR.
- Create the scratch directory `/tmp/daily-sync-$(date -u +%F)/` for the run's JSON.

## 3. Read the state, decide whether there is anything to do

`~/repos/timestone_history/state.json`:

- `head` — 8-char sha of the last covered upstream commit.
- `containers` — week / container name → Vikunja card id.
- `reviews["YYYY-MM-DD"]` — one entry per run: `head`, `commits`, `units`,
  `releases`, `containers`, `wal_weeks`, `discord_through` (per channel), and
  `failed` when a phase stopped.
- `discord_through` — last message timestamp ingested per channel (top level;
  also copied into each review entry).
- a review entry may carry `discord_export` (for example
  `"skipped: no readable Discord token this run"`) and `head` as the full sha.

Delta:

```bash
HEAD=$(git -C ~/repos/UMVC3Rollback rev-parse upstream/movement)
git -C ~/repos/UMVC3Rollback rev-list --count --no-merges "$(jq -r .head ~/repos/timestone_history/state.json)..$HEAD"
comm -13 <(jq -r '.[].tag' ~/repos/timestone_history/releases.json | sort) \
         <(git -C ~/repos/UMVC3Rollback tag --list 'v*' --sort=creatordate | sort)
```

- **Quiet day**: no new commits, no new tags, no new Discord messages (or Discord
  skipped), and the newest review has no `failed` phase → write
  `reviews[today] = {"no_change": true}` and exit 0. No board writes, no
  notification, no backup needed.
- **Resume**: if the newest review has `failed`, run only the phases from the
  failed one onward; the completed ones are marked in that entry.
- Tags are **not contiguous** (v0.6.70 was followed by v0.6.96); never assume the
  next number, always read the tag list.

## 4. Phase A — Discord export (first: Phase 5's changelog gate needs it)

Skip unless `DISCORD_OK=1`.

```bash
D=~/repos/discord-logs-$(date -u +%F); mkdir -p "$D"
DISCORD_TOKEN=$(cat /run/agenix/discord-exporter-token) \
nix run nixpkgs#discordchatexporter-cli -- export \
  -c 1528995762518622288 1544154432504070164 1528995260846313645 1528995280379183144 \
  -f Json --utc --after <last_discord_date - 1 day> --include-threads All -o "$D/"
```

| Channel | Id |
|---|---|
| #updates | 1528995762518622288 |
| #dev | 1544154432504070164 |
| #bug-report | 1528995260846313645 |
| #feature-request | 1528995280379183144 |

Keep only messages newer than `discord_through[channel]` (compare the ISO
timestamps; snowflake ids also order by time). Write
`/tmp/daily-sync-<date>/discord-<channel>.json` with thread messages merged in and
tagged with their thread name. Record per-channel message counts and date ranges.
`401`/`Unauthorized` means the token expired: skip the phase, say so.

## 5. Phase B — git → history (oldest week first)

Load the kernel helpers of Appendix C once at the start of this phase. All board
writes go through them or through `V["…"]`; never hand-craft a raw MCP write
without `logw`.

### 5.1 Week name and container

- A commit's week is its **committer date** (`%cd`, `--date=short`), never the
  author date: rebased branch commits carry stale author dates.
- `apply_week` refuses a week that already has active WAL entries
  (`created.jsonl`). So: if `<week>` exists in `state.json:containers` or has
  active WAL entries, use `<week>b`, then `c`, … — the first suffix with no active
  entries and no containers key. Map the suffixed week to the same container id:
  `state.json:containers[<suffixed>] = containers[<base>]`. After a suffixed apply,
  call `V["rollup"]("<base week>")` so the container keeps the `` `hist:<base>` ``
  marker.
- A brand-new ISO week with no container: create one in a WAL week named
  `sync-<date>` (not the new week): title `History 2026-W<NN> (<Mon D> – <Mon D>)`,
  description `` `hist:<week>` ``, colour `2b8a3e`, `start_date` Monday `08:00Z`,
  `end_date` Sunday `23:00Z`, subtask of **1148**; record the id in
  `state.json:containers`.

### 5.2 Commits file — and re-landed duplicates

Generate `weeks/<week>.commits.json` with the kernel `commits()` helper of
Appendix C (fields: `hash`, `full`, `date`, `author`, `subject`, `files`, `stems`,
`week`, `release`).

**Re-lands.** Upstream sometimes re-commits an already-imported branch under new
hashes (the `presence:` branch was re-landed in 2026-12: 14 commits patch-identical
to `H.2026-W49.12`, not in the CSV). Before writing a week's file, check every
commit's subject against the CSV's `commits` column and against every
`weeks/*.units.json` commit subject/date:
- If a new commit matches an earlier unit's commit by subject (and its files
  overlap), it is a **re-land**: do not create a card. Put those commits in a week
  file whose name **sorts after** the week of the owning unit (e.g. `2026-W49b`
  for a `2026-W49` unit; `extend` requires the key to be in an earlier week) and
  list them under that manifest's `"extend": [{"key": "<existing key>",
  "commits": [...]}]`. `validate.py <week>` must still pass, and the
  day's report records `<n> re-landed commits extending <key>`.
- Never create a second card for the same change.
- If `apply_week`'s extend branch cannot parse an older card's description
  (markdown blank lines between `**Commits:**` bullets), fix `vk.py` in a reviewed
  change and re-run; do not hand-edit cards.

### 5.3 Units manifest — `weeks/<week>.units.json`

`{"week": "<week>", "units": [...], "extend": []}`. Validator rules
(`validate.py` is authoritative):

- keys `H.<week>.<NN>` numbered in first-commit order, unique across all weeks;
- every commit in the commits file is covered exactly once (unit or `extend`);
- `title` ≤ 90 chars, no `part `, `..`, `attempt`; `kind` ∈ feature/fix/refactor/
  perf/tooling/docs/release; `area` ∈ rollback-core/effects-shots/netplay/input/
  launcher-ui/training-tools/diagnostics-test/platform/ci/docs/character;
  `sp` ∈ 1/2/3/5/8/13; `impact` ∈ Critical/High/Medium/Low;
- `summary` 2–6 plain sentences from the diff and body; write "not run in game
  yet" where the commit says so;
- `area: character` requires `also_under` (a tracker container key from
  `~/repos/TIMESTONE_TRACKER.csv`, e.g. `C.ROCKETRACCOON`);
- release units: one per version commit, `kind: release`, `area: platform`,
  `sp: 1`, `impact: Low`, title exactly `Release v<VER>` where VER matches
  `^(0\.\d+\.\d+)(?: real)?$` (the `0.6.11 real` style);
- `existing_key`, `related_open_key`: `null` unless explicitly noted; setting
  `related_open_key` makes `apply_week` snapshot the open card to
  `snapshots/<id>.json` (used by `undo_week`) — only do it deliberately.

Author units with the `task` subagents (analysis-only, write JSON under
`/tmp/daily-sync-<date>/`) when the week has > 10 commits or > 1 week; a small
day (1–5 commits) may be authored directly. Read
`weeks/2026-W47.units.json` for tone and granularity.

### 5.4 Validate, then apply

```bash
cd ~/repos/timestone_history && python3 validate.py <week>   # exit 0 before any write
```

`V["apply_week"]("<week>")` per week, **oldest first**. It runs `validate.py`,
creates the cards (title glyph, body, dates, priority, colour, labels `SP*`/
`Impact:*`/`History`/kind), parents them under the week container (release units
also under **1170**), reads dates back, writes CSV rows and the container rollup.

- If `apply_week` raises midway: `V["undo_week"]("<week>")`, fix the cause, re-run
  the whole week. Never resume a half-applied week.
- After a suffixed week: `V["rollup"]("<base week>")`.
- If `apply_week` fails because a key already exists on the board
  (`marker_scan`): stop; do not delete board cards by hand.

### 5.5 Release bookkeeping

For each new tag append to `releases.json`:
`{"tag": "v0.6.96", "date": "<version commit committer date>", "task_id": <release card id>}`
(same three keys as the existing rows). It is reconciled with the newest tag
found by the exporter; when in doubt add the row after the `apply_week` that made
the release card. `release_since()` and the export's `releases_known` read this
file.

### 5.6 Re-tag pre-release units — every run

Any CSV row whose `release` reads `pre-release` may have shipped since it was
imported: recompute with `V["shipped"]` (the lowest tag among its commits, the
same code `apply_week` uses) by reading the commit files' `release` field from
git (`merge-base --is-ancestor <sha> <tag>`). For each changed row update the CSV
`release` column and the card's `**Shipped in:**` text (`snap2` + `update`, WAL
week `sync-<date>`). A unit spanning two releases reads `v0.6.69, v0.6.70` on the
card; the CSV keeps the single value `shipped()` returns — do not "fix" the
convention.

## 6. Phase C — public page

### 6.1 Find what is missing

The pod build tells you (Phase G runs it): `warn: latest release vX is not listed
in shipped`. A release needs a shipped line when it is the newest release (or
newer than the newest line's release) and no shipped line is `related` to its
release card. Lines are cards: label **57**, one parent box (label **56** card),
position in view **102**, and a `related` relation to the `Release v…` card (the
exporter reads the version from it). Box ids are in Appendix A.3; re-read them
from view 101 (`project_view_tasks_list`) if the board changed.

### 6.2 What may be published

For each candidate clause (one sentence, one behaviour):

1. Find the commit phrase that proves it (subject or body). No phrase, no clause.
2. Mark it † if that commit's body contains `not run` / `not run in`: the
   maintainer is saying it is untested.
3. A clause is publishable if it is **not** †, or if the release's #updates
   changelog from Phase A names that behaviour. The changelog is what the
   maintainer told players; it is the only thing that turns an untested change
   into a public claim.
4. If no clause survives, publish nothing and report it. Never invent a clause.
5. A clause is excluded when the change is developer-only (test, research, eng,
   diag, verify, docs, CI) — those never get a public line.

### 6.3 Where and how

Write public text as a player sentence: no story points, no `Impact:`/`P0-P2`,
no `tasks.2143.me`, no `{placeholders}` (§A.5).

For one line, in this order:

1. `tasks_create` in project 19: title = the sentence, empty description,
   `done=false`.
2. `relate` → the `Release v…` card (kind `related`).
3. `subtask` under exactly one box (the Shipped boxes are 2774–2781, Background
   2782–2783, see §A.3).
4. Add label **57** last (a card is public the moment it has 57 and a box parent).
5. Position in view 102: `max(position of the box's children) + 65536` via
   `do_action tasks_position_update {task, project_view_id: 102, position}`;
   re-read view 102 and assert the line sorts last inside its box.
6. WAL: log the create/relations/label/position under the day's `roadmap-<date>`
   week (snapshot the box if moved).

Background line, one per release, in box **2782**, shape
`<date>: <tag>: <summary>` (date = version commit date), same mechanics and †
rule. A "Changed or removed" line goes in box **2783**.

### 6.4 Stale lines

If an upcoming line's related cards are all done, the build warns
`line N is all done; move it to shipped`. Move it: `snap2` the line, delete the
`subtask` relation to its old box, `subtask` under the shipped box whose subject
matches, `related` → the release named in the card's closing comment, keep
`done=false` (shipped lines are open cards), position per 6.3.5, log the changes.

### 6.5 Verify

Run Phase G's pod export + build; `warn:` lines must be zero (or only warnings you
can explain in the report, and none about shipped lines). Also check the page
contains the new release tag and not stale phrases such as `not in a release yet`.

## 7. Phase D — Discord → cards (only when Phase A ran)

### 7.1 Triage

One item per distinct report; group duplicates. Fields: `kind` (bug /
fix_announcement / feature_request / changelog / status / other), `title`,
`character`, `type`, `version`, `date`, `authors`, `msg_ids`, `quote`,
`matches_card`, `match_confidence`, `proposed_action`, `notes`. Staff:
`rain3321` (the maintainer, tilderain), `archeroflegend`, `john2143`; only the
first two are "the maintainer's word".

Hard gates — a channel that fails either is not applied:

- **Coverage:** every message id in the channel file appears exactly once across
  all items' `msg_ids` and `noise_msg_ids`.
- **Quote:** each item's `quote` is a substring of one of its own messages.

### 7.2 Applying (WAL week `discord-logs-<date>`)

- Existing card, high/medium confidence → one comment per card:
  `- **[#<channel>, <date> · <version|no version>]** (<authors>; msgs <ids>): <summary> — *"<quote>"*`
- Maintainer says a fix shipped (`fix_announcement`, high confidence) → comment,
  then close (`done=true`, `end_date` = tag date). Medium/low → comment + label 17
  and list it in the report.
- Report dated after the release that fixes it → do not reopen; new card citing
  the closed one.
- New bug → card: `**Area:** <E1 for character bugs, else the parent's code> ·
  **Type:** <type> · **Priority:** <P1 for crash/desync/freeze else P2> ·
  **Source:** user` (type lowercase), 1–3 sentences, `**Done when:** …`,
  `*Source: Discord #<channel> (<range>) (<date>, <authors>; msgs <ids>)*`.
  Labels by type: crash/desync/freeze → 9+14; state/input/visibility/effect/
  audio/perf/netcode/ui → 8+15; verify → 7+16. Parent: character card when a
  character is named, else netcode→319, input→320, ui→321, audio→322, perf→323,
  everything else→315.
- Feature request → comment on the matching card, or a new card under 324
  (in-game), 317 (matchmaking), 316 (spectating/replays), 325 (launcher/installer)
  or 318 (mods), `**Type:** feature`, labels 9+15. When the parent is a character
  card, write `**Type:** -` instead: the page counts only the types listed on its
  Types card (`audio crash desync effect freeze input perf state verify
  visibility`) and otherwise warns `unknown issue type 'feature'`.
- Status talk in #dev → comment only. Never move a line between Now/Next/Later on
  it; list it in the report as a proposal.
- Developer work, verification chores and triage outcomes (`test`, `research`,
  `engineering`, `diag`, `verify`, `not-a-bug`, `declined`, `clarify`, `policy`,
  and cards 678/691/740/747) never get a public line.

### 7.3 Changelogs (WAL week `discord-updates-<date>`)

Append each #updates release message to its release card:

```
* * *

## Discord #updates changelog (YYYY-MM-DD)

- <verbatim lines>
```

## 8. Phase E — open cards the new work touches (WAL week `sync-<date>`)

Candidate = open cards sharing subject matter with a new unit's summary (the
unit authoring returns `candidate_open_cards`, and the review batches of the
plan-era passes are not repeated wholesale on quiet days; on a catch-up run,
review every open project-19 card without labels 18/56/57/64 in batches).

Verdict rules:

| Verdict | Rule |
|---|---|
| `done` | a commit **inside a tagged release** names that specific symptom (subject or body) — for a feature, every clause of title and Done-when |
| `likely-fixed` | the work plausibly fixes it but nobody said so |
| `advanced` | part of the card shipped; the comment lists what remains |
| `stale-text` | the description now states something false |
| `no-change` | nothing from this run touches it |

Then a **second pass** over every `done` and `likely-fixed`: re-derive it from the
cited commits alone. A `done` that the second pass disputes, or that has low
confidence, becomes `likely-fixed`.

Mechanical evidence gate: the evidence string must be a substring of
`git show -s --format=%B <sha>` for a cited commit; drop the op otherwise and
report it.

Apply: `done` → comment + close at the tag date + `related` to the owning History
card. `likely-fixed` → comment + label 17 + relation. `advanced`/`stale-text` →
comment only.

## 9. Phase F — bookkeeping

- **Backup first** (before any write in this run):
  `~/repos/timestone_history/backup/sync-<date>/` with `state.json`,
  `releases.json`, `TIMESTONE_HISTORY.csv`, `README.md`, and
  `wc -l created.jsonl > wal-lines-before.txt`.
- **Rollups**: container rollups are written by `apply_week`. Area rollups
  (#314–#333) change only when this run created or closed cards beneath them:
  recompute with descendants through `subtask`, leaves = cards with an `SP*`
  label (1/2/3/5/8/13 pts), line
  `**Rollup** — N work items (A open / B done) · P pts (X open / Y done)`.
  The `Critical · High · Medium · Low` line beneath it is **not** recomputed (its
  rule is undocumented).
- **`state.json`**: `head = HEAD[:8]`; `reviews[today]` with `head`, `commits`,
  `units`, `releases`, `containers` (new ones), `wal_weeks`, `discord_through`
  (per channel, after a Discord phase), `failed` if any.
- **`README.md` Coverage**: the exact `python3 validate.py all` line and the
  unit/card counts from `TIMESTONE_HISTORY.csv`.

## 10. Phase G — baked copy PR (only when the page's public content changed)

```bash
cd ~/repos/timestone-roadmap && git fetch origin
git worktree add ~/repos/worktrees/timestone-roadmap-board-refresh-$(date +%Y%m%d) \
  -b board-refresh-$(date +%Y%m%d) origin/main
```

In that worktree export **through the pod** (the link share lives only there) and
build:

```bash
cd ~/repos/timestone-roadmap
K="kubectl --context closet-as-admin -n timestone-roadmap exec -i deploy/timestone-roadmap -c refresh --"
CFG=$($K sh -c 'f=$(mktemp /data/.probe-XXXXXX); cat > "$f"; echo "$f"' < config/roadmap.json)
OUT=$($K sh -c 'mktemp /data/.probe-XXXXXX')
$K python3 -B - --config "$CFG" --share-hash-file /etc/vikunja-share/hash \
   --base-url http://vikunja.default.svc --prev /data/board.json --out "$OUT" < tools/export_board.py
$K cat "$OUT" > data/board.json; $K rm -f "$CFG" "$OUT"
python3 tools/build.py && python3 -m unittest tools/test_build.py
```

Never write `/data/board.json` from outside the pod. Commit `data/board.json` and
`site/index.html`, push, open the PR, and **do not merge**. Report the PR number.
The repo lives on `git.2143.me` (Forgejo) — push and open the PR there with `fj`
(`fj pr create "<title>" --head <branch> --base main --body "<body>"`, never a
`WIP: ` title prefix: on Forgejo that marks a draft; find the number with
`fj pr search "<title>"` or `fj pr view <n>`). Only if `origin` is `github.com`
use `gh pr create`; never push or open PRs on GitHub for these repos. If the
build fails on a forbidden-word line, fix the line's text and rebuild; if
`test_build.py` fails, stop and report.

## 11. Hard verification gates (all must hold before you finish)

1. `python3 validate.py all` exits 0 and its line is recorded in README/state.
2. Pod export + `tools/build.py` exits 0 and emits **no** `warn:` line. (Run the
   export into `/tmp/daily-sync-<date>/` first, without touching `data/`.)
3. `python3 -m unittest tools/test_build.py` → OK.
4. Within 15 minutes the refresh log shows the counts with no warning:
   `kubectl --context closet-as-admin -n timestone-roadmap logs deploy/timestone-roadmap -c refresh --tail=5`
5. Any PR opened is open and not a draft: `gh pr view <n> --json isDraft,state`
   prints `isDraft: false, state: OPEN`; on Forgejo `fj pr view <n>` shows an
   open PR whose first line does not start with `WIP:`.
6. `git -C ~/repos/UMVC3Rollback status -sb` unchanged (still only the upstream
   tracking line; no local changes, worktrees clean).

## 12. Failure, resume, rollback

Stop at the first failing gate. Then, in this order:

1. Undo the phases that ran, newest WAL week first, with `restore_week(<week>)`;
   for `apply_week` weeks use `V["undo_week"](<week>)` then
   `V["rollup"](<base week>)`. Never call `undo_week` on a week whose snapshots
   came from `snap2` (`snapshots/<week>-<id>.json` — `undo_week` reads only
   `snapshots/<id>.json`).
2. Copy the files back from `backup/sync-<date>/`.
3. Write `reviews[today].failed = {"phase": …, "error": …, "wal_weeks_remaining": …}`.
4. Comment on the standing card and send one notification (§D.4).
5. Exit non-zero with a concise report.

A resumed run starts at the first phase not marked done in `reviews[today]`.

## 13. Hosting and scheduling

The job runs on the office machine (24/7, user systemd with `Linger=yes`),
where every input lives: the three repos, `/run/agenix/omp-mcp` (board MCP) and
`ntfy-topic-url`, forge auth (`fj` for `git.2143.me`; `gh` only for a
`github.com` origin), the `closet-as-admin` kubeconfig and nix.

- **Timer**: `agent-roadmap-daily.timer` runs `scripts/daily-sync.sh` daily at
  09:10 local (`systemd-run --user --on-calendar="*-*-* 09:10:00"
  --unit=agent-roadmap-daily …`). It is a transient unit and vanishes on reboot;
  a home-manager `systemd.user.timers` entry in dotfiles is the durable form.
- **Lock and logs**: the launcher's `flock` on
  `~/.local/state/timestone-daily-sync/lock` makes a second run exit 0; one log
  per run in `…/timestone-daily-sync/logs/` (last 30 kept).
- **Not Temporal**: a Temporal worker would still have to live on office for
  the repos, secrets, kubeconfig and MCP, and the runner already keeps its own
  WAL (`created.jsonl`, snapshots, backups). Temporal earns its keep when several
  automations want one run-history UI or approval signals; because the launcher
  is a single script, wrapping it in one Temporal activity is a later change.

## 14. Human re-entry points (the daily run never does these)

- `~/repos/UMVC3Rollback` checkout/branch changes (never by the agent).
- Merging the baked-copy PR (`H2` in the sync plan): the owner says "merge".
- The kanban-drag cards (#3312) and the Discord bot token rotation (#3313).
- Creating `/run/agenix/discord-exporter-token` when the Discord phase should
  start (once present, the daily run picks it up automatically).

## Appendix A — ids, paths, schemas

1. **Repos.** `~/repos/UMVC3Rollback` (upstream, read-only), `~/repos/timestone_history`
   (state + tooling, not a git repo), `~/repos/timestone-roadmap` (chart, page,
   baked copy; worktrees under `~/repos/worktrees/`). `timestone-roadmap`'s
   `origin` moved to `ssh://git@git.2143.me/2143-Labs/timestone-roadmap.git`
   (Forgejo) on 2026-12-24; push and open PRs there with `fj`, never on GitHub.
2. **Containers.** 1148 History root · 1170 Releases · week containers
   2643 (2026-W48, W48b…), 3152 (2026-W49, W49b), 3153 (2026-W50, W50b, W50c),
   3570 (2026-W51) — read `state.json:containers` for the current mapping; a
   suffixed week shares its base week's container.
3. **Public boxes** (view 101; re-read to confirm). Shipped: 2774 Rollback itself,
   2775 Online over Steam, 2776 In-game lobby, 2777 Spectating, 2778 Character
   fixes, 2779 Picture and sound follow the rewind, 2780 Launcher, display and
   updates, 2781 When something breaks. Upcoming: 2762–2773 (e.g. 2769 Launcher
   and HUD polish, 2772 Watching). Background: 2782 How we got here, 2783 Changed
   or removed. Page-text boxes: 2784–2791.
4. **Labels.** 56 box · 57 line · 59 not confirming · 60/61/62 size S/M/L ·
   63 ready · 64 character · 65 ignore · 17 Needs-Repro · 18 History · 26 Unmerged ·
   9/8/7 = SP3/SP2/SP1 · 14/15/16 = Impact High/Medium/Low. `labels_list` is
   paginated: never resolve labels by name (`vk.py:label_id` creates a duplicate
   when the label is not on page 1 — how labels 66–70 became orphans); use the
   literal ids.
5. **Forbidden page text.** `\bSP\d|Impact|Bug census|\bP[0-2]\b|tasks\.2143\.me`,
   and no `{`/`}` placeholder. A match fails the build.
6. **Buckets** (view 101, `config/roadmap.json`): draft 82, active 92,
   not_planned 95, shipped 96, background 97, page 98. `bucket_id` cannot be set
   through the API (`tasks_update` echoes it, membership unchanged) — new boxes
   cannot be created by the agent; attach lines to existing boxes.
7. **Schemas.** Weeks: `weeks/<week>.commits.json` (hash, full, date, author,
   subject, files, stems, week, release) and `.units.json`
   (`{"week", "units", "extend"}`). History CSV columns: key, week, title, kind,
   area, authors, commits, start, end, release, sp, impact, existing_key,
   also_under, related_open_key, vikunja_id, week_container_id, done.
   `created.jsonl` is append-only WAL: task, relation, label, snapshot, comment,
   position, update, extend, undone.
8. **Standing card.** "Roadmap daily sync" in project 11: every run comments the
   same shape — delta counts, what was published, what was held and why, gate
   results, PR number.

## Appendix B — traps, each one paid for

1. `bucket_id` cannot be set through the API (new kanban boxes cannot be created
   by the agent; #3312). Attach lines to existing boxes.
2. `apply_week` refuses a week with active WAL entries — use the `b/c/…` suffix.
3. `snap2` snapshots (`snapshots/<week>-<id>.json`) and `undo_week` (`snapshots/
   <id>.json`) read different paths; never mix. Log every `snap2` with its path.
4. `rollup(week)` rewrites the container marker to that week; after a suffixed
   week re-run `rollup(<base week>)`.
5. `tasks_read` needs `expand: ["subtasks"]` to see relations; `tasks_list` caps
   `per_page` at 50 — paginate until a page is empty.
6. Comments cannot be deleted; withdraw one by overwriting its text.
7. The live page is `/data/index.html`; the baked copy from git is only the
   cold-start fallback. Verify both, and inside the nginx pod use
   `127.0.0.1:8080` (not `localhost`, IPv6-first).
8. Units are `pre-release` until a tag contains them — re-check every run (§5.6).
9. A release's changelog may describe work in earlier commits: read the tag range
   (`git log vA..vB`) before concluding a changelog names nothing.
10. Version tags are not contiguous; read the tag list, never increment.
11. Re-landed commits (same subject, new hash) are not new work; see §5.2.
12. `tasks_position_update` may renumber the view; assert order, never absolute
    positions.
13. `--after` on the Discord export is a date; overlap the previous export by a
    day and filter by `discord_through`.
14. Headless `omp launch -p` needs `OMP_MCP_STARTUP_TIMEOUT_MS=8000` (or a
    longer `mcp.startupTimeoutMs`): with the 250 ms default the board MCP loads
    nothing, and `o2ctl mcp list` may still show the shared daemon's servers.
15. Create comments through the MCP tool `tool.mcp__ai_tasks_task_comments_create`
    (the model may see MCP tools namespaced as `ai_tasks.task.comments_create`);
    `do_action task_comments_create` returns 500. Position changes go through
    `do_action tasks_position_update` with `project_view_id: 102`.
16. `timestone-roadmap` moved from GitHub to `git.2143.me` on 2026-12-24: its
    `origin` is Forgejo, so push and open PRs with `fj` (`fj pr create`,
    `fj pr search`, `fj pr view`), never `gh` — PR numbers stayed the same.
    Forgejo has no draft flag; a title starting with `WIP: ` is the draft.

## Appendix C — kernel bootstrap and helpers

Run once in the eval kernel (`eval` tool, Python). The kernel's `tool.*` calls
are async; `vk.py` is synchronous, so it is loaded through the shim.

```python
import asyncio, concurrent.futures, os, json, re, csv, subprocess, collections, datetime as dt
H = os.path.expanduser("~/repos/timestone_history")
_pool = concurrent.futures.ThreadPoolExecutor(8)
def _aw(c): return _pool.submit(lambda: asyncio.run(c)).result()
class _Shim:
    def __getattr__(self, name):
        real = getattr(tool, name)
        def call(*a, **k):
            r = real(*a, **k)
            return _aw(r) if asyncio.iscoroutine(r) else r
        return call
V = {"__builtins__": __builtins__, "tool": _Shim()}
exec(compile(open(f"{H}/vk.py").read(), "vk.py", "exec"), V)
```

Helpers that are not in `vk.py` (define per session; they write WAL entries):

```python
async def raw(name, **a):
    r = await getattr(tool, "mcp__ai_tasks_" + name)(a)
    return r["text"] if isinstance(r, dict) and "text" in r else str(r)
def items(r): return (r.get("items") or []) if isinstance(r, dict) else r
def act(a, **args):  # synchronous wrapper for do_action
    return V["P"](tool.mcp__ai_tasks_do_action({"action": a, "arguments": args, "i": a}))

def snap2(id, week):
    p = f"{H}/snapshots/{week}-{id}.json"
    if os.path.exists(p): return
    t = V["read"](id)
    s = {k: t.get(k) for k in ["title","description","done","priority","start_date","due_date","end_date"]}
    s["labels"] = [l["id"] for l in (t.get("labels") or [])]
    s["parents"] = [x["id"] for x in ((t.get("related_tasks") or {}).get("parenttask") or [])]
    s["week"] = week; s["id"] = id
    os.makedirs(f"{H}/snapshots", exist_ok=True)
    json.dump(s, open(p, "w"), indent=1)
    V["logw"](kind="snapshot", id=id, week=week, path=f"snapshots/{week}-{id}.json")

def comment(id, header, body, week):
    # Direct MCP tool: do_action task_comments_create returns 500.
    r = V["P"](tool.mcp__ai_tasks_task_comments_create(
        {"task": id, "comment": f"**{header}:** {body}", "format": "markdown", "i": "comment"}))
    V["logw"](kind="comment", id=id, comment_id=r.get("id"), header=header, week=week)

def close_card(id, week, end):
    snap2(id, week)
    t = V["read"](id)
    if (t.get("end_date") or "").startswith("0001-01-01"):
        V["update"](id, done=True, end_date=end)
    else:
        V["update"](id, done=True)
    V["logw"](kind="update", id=id, fields=["done"], week=week)

def restore_week(week):
    E = V["active_entries"](week)
    task_ids = [e["id"] for e in E if e["kind"] == "task"]
    for e in reversed(E):
        k = e["kind"]
        try:
            if k == "task": act("tasks_delete", task=e["id"])
            elif k == "relation":
                act("tasks_relations_delete", task=e["parent"], relationKind=e["rel"], otherTask=e["child"])
            elif k == "comment":
                V["P"](tool.mcp__ai_tasks_task_comments_update(
                    {"task": e["id"], "commentid": e["comment_id"], "format": "markdown",
                     "comment": f"**Withdrawn {dt.date.today()}:** posted in error by the board sync; ignore.", "i": "withdraw"}))
            elif k == "snapshot":
                s = json.load(open(f"{H}/{e['path']}"))
                V["update"](s["id"], description=s["description"] or "", done=s["done"], priority=s["priority"],
                            start_date=s["start_date"], due_date=s["due_date"], end_date=s["end_date"])
                act("task_labels_bulk_replace", task=s["id"], labels=[{"id": x} for x in s["labels"]])
        except Exception as ex:
            print("restore skip", e, ex)
    V["logw"](kind="undone", week=week)

def commits(rng, week_of=None):
    R = os.path.expanduser("~/repos/UMVC3Rollback")
    def git(*a): return subprocess.run(["git", "-C", R, *a], capture_output=True, text=True, check=True).stdout
    TAGS = [t for t in git("tag", "--list", "v*", "--sort=creatordate").split()
            if re.fullmatch(r"v\d+\.\d+\.\d+", t)]
    out, cur = [], None
    for line in git("log", "--no-merges", "--reverse", "--date=short", "--name-only",
                    "--format=@@%H|%h|%cd|%an|%s", rng).splitlines():
        if line.startswith("@@"):
            full, h, date, author, subj = line[2:].split("|", 4)
            cur = {"hash": h, "full": full, "date": date, "author": author, "subject": subj, "files": []}
            out.append(cur)
        elif line.strip() and cur is not None:
            cur["files"].append(line.strip())
    for c in out:
        c["stems"] = sorted({os.path.splitext(os.path.basename(f))[0] for f in c["files"] if f.startswith("UMVC3Hook/")})
        y, w, _ = dt.date.fromisoformat(c["date"]).isocalendar()
        c["week"] = week_of or f"{y}-W{w:02d}"
        c["release"] = next((t for t in TAGS
                             if subprocess.run(["git", "-C", R, "merge-base", "--is-ancestor", c["full"], t]).returncode == 0), None)
    return out
```

## Appendix D — reference commands

1. **validate**: `cd ~/repos/timestone_history && python3 validate.py all | tail -1`
2. **export + build through the pod**: see Phase G.
3. **live page**: `kubectl --context closet-as-admin -n timestone-roadmap exec
   deploy/timestone-roadmap -c nginx -- sh -c 'wget -qO- http://127.0.0.1:8080/ | wc -c'`,
   and the refresh log for counts.
4. **notification** (failures and new releases only):
   ```bash
   curl -H "Priority: max" -d "roadmap daily: <one line>" \
     --config <(printf 'url = "%s"\n' "$(cat /run/agenix/ntfy-topic-url)")
   ```
5. **standing card**: one card "Roadmap daily sync" in project 11; every run
   comments the same shape: delta counts, what was published, what was held and
   why, gate results, PR number.
6. **launcher**: `scripts/daily-sync.sh` — see its header for the exact `omp
   launch` command and the lock/log paths.
