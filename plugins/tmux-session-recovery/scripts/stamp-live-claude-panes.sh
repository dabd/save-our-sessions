#!/usr/bin/env bash
# Refresh live Claude panes from Claude's runtime session registry. This repairs
# panes whose SessionStart hook was installed late, was overwritten by a child
# session, or still carries a Codex tuple from earlier pane reuse.
set -uo pipefail

command -v tmux >/dev/null 2>&1 || { echo "no tmux" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "no python3" >&2; exit 1; }

"$(dirname "$0")/list-live-claude-sessions.py" \
  "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" "$HOME/.claude" "$HOME/.claude-personal" \
| while IFS=$'\t' read -r pane_id sid config_dir; do
  [ -n "$pane_id" ] && [ -n "$sid" ] || continue

  current="$(tmux display-message -p -t "$pane_id" \
    '#{@agent_kind}'$'\t''#{@agent_session_id}'$'\t''#{@agent_launcher}' 2>/dev/null)"
  IFS=$'\t' read -r current_kind current_sid current_launcher <<<"$current"
  profile_launcher="$(basename "$config_dir")"; profile_launcher="${profile_launcher#.}"
  [ -n "$profile_launcher" ] || profile_launcher=claude
  contained_launcher=""
  case "$config_dir" in
    "$HOME/.claude") contained_launcher="contained claude" ;;
    "$HOME/.claude-personal") contained_launcher="contained claude-personal" ;;
  esac
  if [ "$current_kind" = codex ]; then
    launcher="$profile_launcher"
  else
    case "$current_launcher" in
      ""|claude|claude-personal) launcher="$profile_launcher" ;;
      "$contained_launcher")
        if [ -n "$contained_launcher" ] && [ "$current_kind" = claude ] &&
           [ "$current_sid" = "$sid" ]; then
          launcher="$current_launcher"
        else
          launcher="$profile_launcher"
        fi
        ;;
      contained\ *) launcher="$profile_launcher" ;;
      *) launcher="$current_launcher" ;;
    esac
  fi

  tmux set -p -t "$pane_id" @agent_kind claude
  tmux set -p -t "$pane_id" @agent_session_id "$sid"
  tmux set -p -t "$pane_id" @claude_session_id "$sid"
  tmux set -p -t "$pane_id" @agent_launcher "$launcher"
  if [ -n "${TMUX_LIVE_AGENT_PANES:-}" ]; then
    printf '%s\n' "$pane_id" >> "$TMUX_LIVE_AGENT_PANES"
  fi
done
