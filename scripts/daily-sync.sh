#!/usr/bin/env bash
# Timestone roadmap daily sync — unattended launcher.
#
# Scheduled on the office machine (24/7, user systemd with linger):
#
#   systemd-run --user --on-calendar="*-*-* 09:10" --unit=agent-roadmap-daily \
#     /home/john/repos/timestone-roadmap/scripts/daily-sync.sh
#
# A permanent timer (survives reboots) should be a home-manager
# systemd.user.services/timers entry; the transient unit above vanishes on reboot.
#
# It takes a single-run lock, checks the preconditions (repos, tools, omp's
# agenix MCP config), hands docs/daily-sync.md to a headless omp run, keeps one
# log per run and sends one ntfy notification when the run fails. The board MCP
# (ai_tasks) and the eval kernel that vk.py needs come from the omp profile:
# ~/.omp/agent/.mcp.json is a symlink to /run/agenix/omp-mcp.
#
# Overrides: SYNC_MAX_TIME (default 3h), SYNC_MODEL (optional),
#            ROADMAP_REPO (default the checkout this script lives in).
set -uo pipefail

REPO="${ROADMAP_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
PROMPT="$REPO/docs/daily-sync.md"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/timestone-daily-sync"
LOG_DIR="$STATE_DIR/logs"
LOCK="$STATE_DIR/lock"
NOTIFY_SECRET=/run/agenix/ntfy-topic-url
MAX_TIME="${SYNC_MAX_TIME:-3h}"
KEEP_LOGS=30

mkdir -p "$LOG_DIR"

# One run at a time. A second run exits 0 quietly: the first is still working.
exec 9>"$LOCK"
if ! flock -n 9; then
  echo "daily-sync: another run holds $LOCK; exiting 0"
  exit 0
fi

notify() {
  local msg="$1"
  [ -r "$NOTIFY_SECRET" ] || return 0
  curl -fsS -H "Priority: high" -d "$msg" \
    --config <(printf 'url = "%s"\n' "$(cat "$NOTIFY_SECRET")") >/dev/null 2>&1 || true
}

fail() {
  echo "daily-sync: $*" >&2
  notify "roadmap daily sync: $*"
  exit 1
}

cd "$REPO" || fail "cannot cd to $REPO"
[ -r "$PROMPT" ] || fail "prompt missing: $PROMPT"
[ -d "$HOME/repos/timestone_history" ] || fail "missing ~/repos/timestone_history"
[ -d "$HOME/repos/UMVC3Rollback" ] || fail "missing ~/repos/UMVC3Rollback"
command -v omp >/dev/null || fail "omp not on PATH"
# The forge CLI follows origin: git.2143.me is Forgejo (fj); a github.com origin
# would use gh.
REMOTE_URL="$(git -C "$REPO" remote get-url origin 2>/dev/null || true)"
case "$REMOTE_URL" in
  *git.2143.me*) command -v fj >/dev/null || fail "fj not on PATH (origin $REMOTE_URL)" ;;
  *)             command -v gh >/dev/null || fail "gh not on PATH (origin $REMOTE_URL)" ;;
esac
command -v kubectl >/dev/null || fail "kubectl not on PATH"
[ -r "$HOME/.omp/agent/.mcp.json" ] || fail "omp MCP config missing: ~/.omp/agent/.mcp.json"

# Headless omp drops MCP tools when the server has not answered within the
# 250 ms startup window (measured 2026-12-22: zero ai_tasks tools with the
# default; all 23 with a longer window). vk.py needs the eval kernel's
# tool.mcp__ai_tasks_* bridge, so give discovery time.
export OMP_MCP_STARTUP_TIMEOUT_MS="${OMP_MCP_STARTUP_TIMEOUT_MS:-8000}"

STAMP="$(date -u +%Y-%m-%dT%H%M%SZ)"
LOG="$LOG_DIR/$STAMP.log"
echo "daily-sync: start $STAMP (repo $REPO, max $MAX_TIME)" | tee -a "$LOG"

# Headless run. --no-session keeps the run out of the interactive session list,
# --wait-async waits for background jobs the agent starts, --max-time bounds the
# run, --auto-approve is required because there is nobody to answer a prompt.
args=(-p "$(cat "$PROMPT")" --cwd "$REPO" --no-session --wait-async
      --auto-approve --max-time "$MAX_TIME")
[ -n "${SYNC_MODEL:-}" ] && args+=(--model "$SYNC_MODEL")

omp launch "${args[@]}" >>"$LOG" 2>&1
rc=$?
echo "daily-sync: end $STAMP exit=$rc log=$LOG" | tee -a "$LOG"

# keep the logs bounded
find "$LOG_DIR" -maxdepth 1 -name '*.log' -printf '%T@ %p\n' 2>/dev/null \
  | sort -rn | tail -n +$((KEEP_LOGS + 1)) | cut -d' ' -f2- | xargs -r rm -f --

if [ "$rc" -ne 0 ]; then
  notify "roadmap daily sync failed (exit $rc) — log $LOG"
  exit "$rc"
fi
exit 0
