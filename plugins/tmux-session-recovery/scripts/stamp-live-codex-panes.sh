#!/usr/bin/env bash
# Backfill: stamp already-running Codex panes with @agent_kind /
# @agent_session_id / @agent_launcher, so sessions started before the
# SessionStart hook was wired (or whose hook is not yet trusted) survive the
# next tmux restart. Safe to re-run; skips panes that are already stamped.
#
# How: a live Codex process keeps its rollout file open. Take one lsof inventory
# of open rollouts, map those process ids to their stdin tty, then join that tty
# to its tmux pane. This avoids a full process scan per pane.
set -uo pipefail

command -v tmux >/dev/null 2>&1 || { echo "no tmux" >&2; exit 1; }
command -v lsof >/dev/null 2>&1 || { echo "no lsof" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "no python3" >&2; exit 1; }
lsof -p "$$" -d cwd >/dev/null 2>&1 \
  || { echo "cannot inspect processes with lsof" >&2; exit 1; }

open_rollouts="$(mktemp)"
pid_ttys="$(mktemp)"
trap 'rm -f "$open_rollouts" "$pid_ttys"' EXIT

if ! lsof -Fpn 2>/dev/null | awk '
  /^p[0-9]+$/ { pid=substr($0,2) }
  /^n\/.*\/sessions\/[0-9][0-9][0-9][0-9]\/[0-9][0-9]\/[0-9][0-9]\/rollout-.*\.jsonl$/ {
    print pid "\t" substr($0,2)
  }
' > "$open_rollouts"; then
  echo "cannot inventory open Codex rollouts" >&2
  exit 1
fi

pids="$(cut -f1 "$open_rollouts" | sort -un | paste -sd, -)"
if [ -n "$pids" ]; then
  if ! lsof -a -p "$pids" -d 0 -Fpn 2>/dev/null | awk '
    /^p[0-9]+$/ { pid=substr($0,2) }
    /^n\/dev\/tty/ { print pid "\t" substr($0,2) }
  ' > "$pid_ttys"; then
    echo "cannot map Codex processes to terminals" >&2
    exit 1
  fi
fi

stamped=0 skipped=0
tab=$'\t'
panes="$(tmux list-panes -a -F "#{pane_id}${tab}#{pane_tty}${tab}#{?@agent_session_id,#{@agent_session_id},}")" \
  || exit 1
while IFS="$tab" read -r pane_id pane_tty existing; do
  [ -n "$pane_id" ] && [ -n "$pane_tty" ] || continue
  rollout="$(awk -F'\t' -v tty="$pane_tty" '
    NR==FNR { if ($2==tty) wanted[$1]=1; next }
    wanted[$1] { print $2; exit }
  ' "$pid_ttys" "$open_rollouts")"
  [ -n "$rollout" ] || continue

  if [ -n "${TMUX_LIVE_AGENT_PANES:-}" ]; then
    printf '%s\n' "$pane_id" >> "$TMUX_LIVE_AGENT_PANES"
  fi

  # The newest open rollout may belong to a SUB-AGENT thread (a session
  # running sub-agents keeps their rollouts open too), and resuming a
  # sub-agent id lands in a read-only viewer. The first line's
  # payload.session_id is the resumable ROOT session in both cases; the
  # filename id is only the fallback.
  sid="$(head -1 "$rollout" 2>/dev/null | python3 -c \
    'import sys,json; print(json.load(sys.stdin)["payload"].get("session_id",""))' 2>/dev/null)"
  if [ -z "$sid" ]; then
    base="$(basename "$rollout" .jsonl)"
    sid="$(printf '%s' "$base" | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')"
  fi
  [ -n "$sid" ] || continue

  case "$rollout" in
    */.codex-personal/*) launcher="codex-personal" ;;
    *)                   launcher="codex" ;;
  esac

  # A recorder may have stamped an exact protected wrapper for this live native
  # session. Preserve it through snapshot refresh; a new session or a profile
  # mismatch returns to the derived native launcher.
  current="$(tmux display-message -p -t "$pane_id" \
    '#{@agent_kind}'$'\t''#{@agent_session_id}'$'\t''#{@agent_launcher}' 2>/dev/null)"
  IFS=$'\t' read -r current_kind current_sid current_launcher <<<"$current"
  if [ "$current_kind" = codex ] && [ "$current_sid" = "$sid" ]; then
    case "$current_launcher" in
      "contained $launcher"|"jig $launcher") launcher="$current_launcher" ;;
    esac
  fi

  # Always repair the complete tuple. The legacy Claude id is invalid once the
  # pane hosts Codex, even though the canonical Codex fields take precedence.
  tmux set -p -t "$pane_id" @agent_kind codex
  tmux set -p -t "$pane_id" @agent_session_id "$sid"
  tmux set -p -t "$pane_id" @agent_launcher "$launcher"
  tmux set -p -u -t "$pane_id" @claude_session_id 2>/dev/null || true

  if [ "$sid" = "$existing" ]; then
    skipped=$((skipped+1))
    continue
  fi

  pos="$(tmux display-message -p -t "$pane_id" \
    '#{session_name}'$'\t''#{window_index}'$'\t''#{pane_index}'$'\t''#{window_name}')"
  cwd="$(tmux display-message -p -t "$pane_id" '#{pane_current_path}')"
  ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  log="${TMUX_AGENT_LOG:-${TMUX_CLAUDE_LOG:-$HOME/.local/share/tmux/claude-sessions.log}}"
  mkdir -p "$(dirname "$log")" 2>/dev/null || true
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$ts" "$sid" "$pos" "$cwd" "$launcher" "codex" >> "$log"

  echo "stamped $pane_id ($launcher $sid)"
  stamped=$((stamped+1))
done <<< "$panes"

echo "done: $stamped stamped, $skipped already stamped"
