#!/usr/bin/env bash
# tmux-resurrect post-restore-all hook. Restores the window-MRU order, then
# starts auto-resume in the background so the restore does not wait for it.
#
# Wire it in tmux.conf (resurrect runs the value with eval in a plain shell):
#   set -g @resurrect-hook-post-restore-all '"/path/to/tmux-agent-post-restore.sh"'
set -uo pipefail

dir="$(dirname "$0")"
"$dir/restore-window-mru.sh" || true

log="${TMUX_AGENT_RESUME_LOG:-$HOME/.local/share/tmux/autoresume.log}"
mkdir -p "$(dirname "$log")" 2>/dev/null || true
# Detach fully: resurrect waits for the hook's output streams to close.
nohup "$dir/tmux-agent-autoresume.sh" >>"$log" 2>&1 </dev/null &
exit 0
