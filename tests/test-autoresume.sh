#!/usr/bin/env bash
# Tests tmux-agent-autoresume.sh against fake tmux, ps and recover commands.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
autoresume="$repo/plugins/tmux-session-recovery/scripts/tmux-agent-autoresume.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"

# Fake tmux: panes come from $TMUX_TEST_PANES ("<target> <tty> <fg>" rows),
# send-keys appends to $TMUX_TEST_SENT, @sos-auto-resume from $TMUX_TEST_OPT.
cat > "$tmp/bin/tmux" <<'FAKE'
#!/usr/bin/env bash
case "$1" in
  show) printf '%s\n' "${TMUX_TEST_OPT:-}" ;;
  display)
    row="$(awk -v t="$4" '$1==t' "$TMUX_TEST_PANES")"
    [ -n "$row" ] || exit 1
    set -- $row
    printf '%s\t%s\n' "$2" "$3"
    ;;
  send-keys) printf '%s|%s\n' "$3" "$4" >> "$TMUX_TEST_SENT" ;;
  *) echo "unexpected tmux $*" >&2; exit 2 ;;
esac
FAKE

# Fake ps: `-t <tty>` lists $TMUX_TEST_TTY_PROCS rows for that tty,
# `-Ao command=` lists $TMUX_TEST_ALL_PROCS.
cat > "$tmp/bin/ps" <<'FAKE'
#!/usr/bin/env bash
if [ "$1" = -t ]; then
  awk -v t="$2" '$1==t { $1=""; sub(/^ /,""); print }' "$TMUX_TEST_TTY_PROCS"
else
  cat "$TMUX_TEST_ALL_PROCS"
fi
FAKE

cat > "$tmp/recover" <<'FAKE'
#!/usr/bin/env bash
cat "$TMUX_TEST_PLAN"
FAKE
chmod +x "$tmp/bin/tmux" "$tmp/bin/ps" "$tmp/recover"

cat > "$tmp/panes" <<'ROWS'
s:1.0 /dev/ttys001 zsh
s:2.0 /dev/ttys002 2.1.331
s:3.0 /dev/ttys003 zsh
s:4.0 /dev/ttys004 zsh
s:5.0 /dev/ttys005 zsh
s:6.0 /dev/ttys006 zsh
s:7.0 /dev/ttys007 zsh
ROWS
cat > "$tmp/plan" <<'ROWS'
s:1.0 (idle) -> claude --resume id-idle
s:2.0 (agent in foreground) -> claude --resume id-fg
s:3.0 (agent on tty) -> claude --resume id-tty
s:4.0 (dup a) -> claude --resume id-dup
s:5.0 (dup b) -> claude --resume id-dup
s:6.0 (already running) -> claude --resume id-running
s:7.0 (needs cd) -> cd /work/dir && claude-personal --resume id-cd
s:9.0 (gone) -> claude --resume id-gone
ROWS
printf '/dev/ttys003 /Users/x/.local/bin/claude\nttys003 /Users/x/.local/bin/claude\n' > "$tmp/tty_procs"
printf '/Users/x/.local/bin/claude --resume id-running\n' > "$tmp/all_procs"

run() {
  : > "$tmp/sent"
  PATH="$tmp/bin:$PATH" \
  TMUX_AGENT_RECOVER="$tmp/recover" TMUX_AGENT_RESUME_INITIAL_DELAY=0 TMUX_AGENT_RESUME_DELAY=0 \
  TMUX_TEST_PANES="$tmp/panes" TMUX_TEST_SENT="$tmp/sent" TMUX_TEST_PLAN="$tmp/plan" \
  TMUX_TEST_TTY_PROCS="$tmp/tty_procs" TMUX_TEST_ALL_PROCS="$tmp/all_procs" \
  TMUX_TEST_OPT="${1:-}" "$autoresume" > "$tmp/out"
}

fail() { echo "FAIL: $*"; echo "--- sent"; cat "$tmp/sent"; echo "--- log"; cat "$tmp/out"; exit 1; }

run
expected="s:1.0|claude --resume id-idle
s:7.0|cd /work/dir && claude-personal --resume id-cd"
[ "$(cat "$tmp/sent")" = "$expected" ] || fail "resumed panes"
grep -q 'skip s:2.0: 2.1.331 is running' "$tmp/out" || fail "foreground agent not skipped"
grep -q 'skip s:3.0: an agent already runs' "$tmp/out" || fail "tty agent not skipped"
grep -q 'skip s:4.0: id-dup is placed in more than one pane' "$tmp/out" || fail "dup a not skipped"
grep -q 'skip s:5.0: id-dup is placed in more than one pane' "$tmp/out" || fail "dup b not skipped"
grep -q 'skip s:6.0: id-running is already running' "$tmp/out" || fail "running id not skipped"
grep -q 'skip s:9.0: no such pane' "$tmp/out" || fail "missing pane not skipped"

run off
[ ! -s "$tmp/sent" ] || fail "@sos-auto-resume off still sent keys"

echo "PASS test-autoresume"
