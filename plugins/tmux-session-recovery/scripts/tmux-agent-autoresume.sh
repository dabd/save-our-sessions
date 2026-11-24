#!/usr/bin/env bash
# After a tmux-resurrect restore, resume each restored pane's agent session by
# typing the command tmux-agent-recover.sh prints into that pane.
#
# Safeguards:
# - Waits before starting, then types one command every few seconds, so a
#   freshly booted machine is not hit by every agent starting at once.
# - Skips a pane unless a plain shell runs in its foreground with no Claude or
#   Codex process on its terminal.
# - Skips a session id that is already running anywhere.
# - Skips every pane of a session id that the snapshot places more than once,
#   because a stale snapshot would otherwise start one conversation twice.
#
# Turn it off with:  set -g @sos-auto-resume off
# Tuning (seconds):  TMUX_AGENT_RESUME_INITIAL_DELAY (default 10)
#                    TMUX_AGENT_RESUME_DELAY (default 5)
# Writes what it did to TMUX_AGENT_RESUME_LOG
# (default ~/.local/share/tmux/autoresume.log).
set -uo pipefail

recover="${TMUX_AGENT_RECOVER:-$(dirname "$0")/tmux-agent-recover.sh}"
initial_delay="${TMUX_AGENT_RESUME_INITIAL_DELAY:-10}"
delay="${TMUX_AGENT_RESUME_DELAY:-5}"

command -v tmux >/dev/null 2>&1 || exit 0
[ "$(tmux show -gv @sos-auto-resume 2>/dev/null)" = off ] && exit 0

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }

# agent_on_tty <tty> -> 0 if a Claude or Codex process runs on that terminal.
agent_on_tty() {
  ps -t "${1#/dev/}" -o command= 2>/dev/null \
    | grep -qE '(^|/)(claude|codex)( |$)'
}

# session_running <id> -> 0 if any process command line carries this id.
# Snapshot ps first: in a pipeline the grep for the id would list itself.
session_running() {
  local procs
  procs="$(ps -Ao command= 2>/dev/null)"
  printf '%s\n' "$procs" | grep -qF -- "$1"
}

sleep "$initial_delay"
plan="$("$recover" 2>/dev/null)" || true
[ -n "$plan" ] || { log "nothing to resume"; exit 0; }

# The session id is the last word of each "<target> (<name>) -> <command>" line.
dups="$(printf '%s\n' "$plan" | awk '{print $NF}' | sort | uniq -d)"

printf '%s\n' "$plan" | while IFS= read -r line; do
  target="${line%% *}"
  cmd="${line#* -> }"
  id="${line##* }"
  [ -n "$target" ] && [ "$cmd" != "$line" ] || continue

  if [ -n "$dups" ] && printf '%s\n' "$dups" | grep -qxF -- "$id"; then
    log "skip $target: $id is placed in more than one pane"; continue
  fi
  pane="$(tmux display -p -t "$target" '#{pane_tty}'$'\t''#{pane_current_command}' 2>/dev/null)" \
    || { log "skip $target: no such pane"; continue; }
  tty="${pane%%$'\t'*}"
  fg="${pane#*$'\t'}"
  case "$fg" in
    sh|bash|dash|ksh|zsh|fish) ;;
    *) log "skip $target: $fg is running"; continue ;;
  esac
  if agent_on_tty "$tty"; then
    log "skip $target: an agent already runs on $tty"; continue
  fi
  if session_running "$id"; then
    log "skip $target: $id is already running"; continue
  fi

  tmux send-keys -t "$target" "$cmd" Enter && log "resumed $target: $cmd"
  sleep "$delay"
done
