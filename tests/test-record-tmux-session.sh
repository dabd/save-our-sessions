#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
recorder="$repo/plugins/tmux-session-recovery/scripts/record-tmux-session.sh"
codex_recorder="$repo/plugins/tmux-session-recovery/scripts/record-codex-session.sh"
snapshot="$repo/plugins/tmux-session-recovery/scripts/tmux-agent-snapshot.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/home"
cat > "$tmp/bin/tmux" <<'FAKE_TMUX'
#!/usr/bin/env bash
set -euo pipefail

case "$1" in
  set)
    if [[ " $* " == *' -u '* ]]; then
      option="${*: -1}"
      awk -F'\t' -v option="$option" '$1!=option' "$TMUX_TEST_STATE" > "$TMUX_TEST_STATE.next"
      mv "$TMUX_TEST_STATE.next" "$TMUX_TEST_STATE"
      exit 0
    fi
    while [ "$#" -gt 2 ]; do shift; done
    awk -F'\t' -v option="$1" '$1!=option' "$TMUX_TEST_STATE" > "$TMUX_TEST_STATE.next"
    mv "$TMUX_TEST_STATE.next" "$TMUX_TEST_STATE"
    printf '%s\t%s\n' "$1" "$2" >> "$TMUX_TEST_STATE"
    ;;
  display-message)
    format="${*: -1}"
    case "$format" in
      *window_id*) printf '%s\n' "$TMUX_TEST_PANE_KEY" ;;
      *pane_tty*) printf '%s\n' "$TMUX_TEST_PANE_TTY" ;;
      *@agent_kind*@agent_session_id*@agent_launcher*)
        kind="$(awk -F'\t' '$1=="@agent_kind"{v=$2} END{print v}' "$TMUX_TEST_STATE")"
        id="$(awk -F'\t' '$1=="@agent_session_id"{v=$2} END{print v}' "$TMUX_TEST_STATE")"
        launcher="$(awk -F'\t' '$1=="@agent_launcher"{v=$2} END{print v}' "$TMUX_TEST_STATE")"
        printf '%s\t%s\t%s\n' "$kind" "$id" "$launcher"
        ;;
      *@agent_kind*@agent_launcher*)
        kind="$(awk -F'\t' '$1=="@agent_kind"{v=$2} END{print v}' "$TMUX_TEST_STATE")"
        launcher="$(awk -F'\t' '$1=="@agent_launcher"{v=$2} END{print v}' "$TMUX_TEST_STATE")"
        printf '%s\t%s\n' "$kind" "$launcher"
        ;;
      *@agent_launcher*) awk -F'\t' '$1=="@agent_launcher"{v=$2} END{print v}' "$TMUX_TEST_STATE" ;;
      *) printf '%b\n' "$TMUX_TEST_POSITION" ;;
    esac
    ;;
  list-panes)
    format="${*: -1}"
    if [[ "$format" == *pane_pid* ]]; then
      exit 0
    fi
    if [[ "$format" == *window_id* ]]; then
      printf '%%7\ttest:@1.%%7\t%s\n' "$TMUX_TEST_PANE_TTY"
      exit 0
    fi
    if [[ "$format" == *pane_tty* ]]; then
      id="$(awk -F'\t' '$1=="@agent_session_id"{v=$2} END{print v}' "$TMUX_TEST_STATE")"
      printf '%%7\t%s\t%s\n' "$TMUX_TEST_PANE_TTY" "$id"
      exit 0
    fi
    if [[ "$format" == *pane_current_path* ]]; then
      printf 'test\t1\t0\twindow\t/work\n'
      exit 0
    fi
    if [[ "$format" == *pane_current_command* ]]; then
      printf '%%7\t%s\n' "${TMUX_TEST_CURRENT_COMMAND:-2.1.245}"
      exit 0
    fi
    kind="$(awk -F'\t' '$1=="@agent_kind"{v=$2} END{print v}' "$TMUX_TEST_STATE")"
    id="$(awk -F'\t' '$1=="@agent_session_id"{v=$2} END{print v}' "$TMUX_TEST_STATE")"
    launcher="$(awk -F'\t' '$1=="@agent_launcher"{v=$2} END{print v}' "$TMUX_TEST_STATE")"
    printf 'test\t1\t0\twindow\t%s\t%s\t%s\n' "$kind" "$id" "$launcher"
    ;;
  list-windows)
    exit 0
    ;;
  *)
    printf 'unexpected tmux command: %s\n' "$*" >&2
    exit 1
    ;;
esac
FAKE_TMUX
cat > "$tmp/bin/ps" <<'FAKE_PS'
#!/usr/bin/env bash
if [[ " $* " == *' lstart= '* ]]; then
  printf '%s\n' "${TMUX_TEST_PS_START:-}"
else
  printf '%s\n' "${TMUX_TEST_PS_TTY:-??}"
fi
FAKE_PS
cat > "$tmp/bin/lsof" <<'FAKE_LSOF'
#!/usr/bin/env bash
if [ "${TMUX_TEST_LSOF_FAIL:-0}" = 1 ]; then
  exit 1
fi
if [[ " $* " == *' -a '* ]] && [ -n "${TMUX_TEST_LSOF_TTY:-}" ]; then
  printf 'p%s\nn%s\n' "${TMUX_TEST_LSOF_PID:-$$}" "$TMUX_TEST_LSOF_TTY"
elif [ -n "${TMUX_TEST_LSOF_ROLLOUT:-}" ]; then
  printf 'p%s\nn%s\n' "${TMUX_TEST_LSOF_PID:-$$}" "$TMUX_TEST_LSOF_ROLLOUT"
elif [ -n "${TMUX_TEST_LSOF_TTY:-}" ]; then
  printf 'p%s\nn%s\n' "${TMUX_TEST_LSOF_PID:-$$}" "$TMUX_TEST_LSOF_TTY"
fi
FAKE_LSOF
chmod +x "$tmp/bin/tmux" "$tmp/bin/ps" "$tmp/bin/lsof"

export HOME="$tmp/home"
export PATH="$tmp/bin:$PATH"
export TMUX_PANE='%7'
export TMUX_TEST_PANE_KEY='test:@1.%7'
export TMUX_TEST_PANE_TTY='/dev/ttys007'
export TMUX_TEST_POSITION='test\t1\t0\twindow'
export TMUX_TEST_STATE="$tmp/tmux-state"
export TMUX_AGENT_LOG="$tmp/agent.log"
export TMUX_CLAUDE_LOG="$TMUX_AGENT_LOG"

reset_case() {
  : > "$TMUX_TEST_STATE"
  : > "$TMUX_AGENT_LOG"
  rm -rf "$tmp/config" "$HOME/.claude" "$HOME/.claude-personal" \
    "$HOME/.codex" "$HOME/.codex-personal"
  mkdir -p "$tmp/config/sessions"
  export CLAUDE_CONFIG_DIR="$tmp/config"
  export TMUX_TEST_PANE_TTY='/dev/ttys007'
  unset ANTHROPIC_BASE_URL SOS_AGENT_LAUNCHER TMUX_TEST_PS_TTY TMUX_TEST_PS_START
  unset TMUX_TEST_LSOF_PID TMUX_TEST_LSOF_TTY TMUX_TEST_LSOF_ROLLOUT TMUX_TEST_LSOF_FAIL TMUX_TEST_CURRENT_COMMAND
}

run_hook() {
  local id="$1"
  printf '{"session_id":"%s","cwd":"/work"}\n' "$id" | "$recorder"
}

run_codex_hook() {
  local id="$1"
  printf '{"session_id":"%s","cwd":"/work"}\n' "$id" | "$codex_recorder"
}

last_value() {
  local option="$1"
  awk -F'\t' -v option="$option" '$1==option{v=$2} END{print v}' "$TMUX_TEST_STATE"
}

assert_eq() {
  local expected="$1" actual="$2" label="$3"
  if [ "$expected" != "$actual" ]; then
    printf 'FAIL %s: expected <%s>, got <%s>\n' "$label" "$expected" "$actual" >&2
    exit 1
  fi
}

reset_case
printf '@agent_kind\tcodex\n@agent_session_id\told-codex\n' > "$TMUX_TEST_STATE"
run_hook root-before-registry
assert_eq claude "$(last_value @agent_kind)" 'root fallback kind'
assert_eq root-before-registry "$(last_value @agent_session_id)" 'root fallback unified id'
assert_eq root-before-registry "$(last_value @claude_session_id)" 'root fallback legacy id'

export CODEX_HOME="$tmp/.codex-personal"
run_codex_hook codex-after-claude
assert_eq codex "$(last_value @agent_kind)" 'Claude to Codex kind'
assert_eq codex-after-claude "$(last_value @agent_session_id)" 'Claude to Codex id'
assert_eq codex-personal "$(last_value @agent_launcher)" 'Claude to Codex launcher'
assert_eq '' "$(last_value @claude_session_id)" 'Claude to Codex clears legacy id'
unset CODEX_HOME

# Contained launchers are an explicit, profile-bound opt-in. The recorder must
# never turn an arbitrary environment value into a recovery command.
reset_case
export CODEX_HOME="$HOME/.codex"
mkdir -p "$CODEX_HOME"
export SOS_AGENT_LAUNCHER='contained codex'
run_codex_hook contained-codex
assert_eq 'contained codex' "$(last_value @agent_launcher)" 'contained Codex launcher'
export SOS_AGENT_LAUNCHER='contained codex-personal'
run_codex_hook mismatched-contained-codex
assert_eq codex "$(last_value @agent_launcher)" 'mismatched Codex launcher falls back'
export SOS_AGENT_LAUNCHER='jig codex'
run_codex_hook jig-codex
assert_eq 'jig codex' "$(last_value @agent_launcher)" 'Jig Codex launcher'
export SOS_AGENT_LAUNCHER='jig codex-personal'
run_codex_hook mismatched-jig-codex
assert_eq codex "$(last_value @agent_launcher)" 'mismatched Jig Codex launcher falls back'
export SOS_AGENT_LAUNCHER='codex; rm -rf /'
run_codex_hook arbitrary-contained-codex
assert_eq codex "$(last_value @agent_launcher)" 'arbitrary Codex launcher falls back'
unset SOS_AGENT_LAUNCHER CODEX_HOME

reset_case
export CLAUDE_CONFIG_DIR="$HOME/.claude-personal"
mkdir -p "$CLAUDE_CONFIG_DIR/sessions"
export SOS_AGENT_LAUNCHER='contained claude-personal'
run_hook contained-claude
assert_eq 'contained claude-personal' "$(last_value @agent_launcher)" 'contained Claude launcher'
export SOS_AGENT_LAUNCHER='contained claude'
run_hook mismatched-contained-claude
assert_eq claude-personal "$(last_value @agent_launcher)" 'mismatched Claude launcher falls back'
export SOS_AGENT_LAUNCHER='jig claude-personal'
run_hook jig-claude
assert_eq 'jig claude-personal' "$(last_value @agent_launcher)" 'Jig Claude launcher'
export SOS_AGENT_LAUNCHER='jig claude'
run_hook mismatched-jig-claude
assert_eq claude-personal "$(last_value @agent_launcher)" 'mismatched Jig Claude launcher falls back'
export SOS_AGENT_LAUNCHER='contained claude-personal; rm -rf /'
run_hook arbitrary-contained-claude
assert_eq claude-personal "$(last_value @agent_launcher)" 'arbitrary Claude launcher falls back'
unset SOS_AGENT_LAUNCHER

reset_case
cat > "$tmp/config/sessions/root.json" <<JSON
{"pid":$$,"sessionId":"root-from-registry","kind":"interactive","tmux":"test:@1.%7","updatedAt":20}
JSON
run_hook child-id
assert_eq root-from-registry "$(last_value @agent_session_id)" 'child resolves root unified id'
assert_eq root-from-registry "$(last_value @claude_session_id)" 'child resolves root legacy id'
assert_eq root-from-registry "$(awk -F'\t' 'END{print $2}' "$TMUX_AGENT_LOG")" 'child logs root id'

reset_case
cat > "$tmp/config/sessions/other.json" <<JSON
{"pid":$$,"sessionId":"other-pane","kind":"interactive","tmux":"test:@2.%8","updatedAt":30}
JSON
cat > "$tmp/config/sessions/dead.json" <<'JSON'
{"pid":99999999,"sessionId":"dead-root","kind":"interactive","tmux":"test:@1.%7","updatedAt":40}
JSON
run_hook current-root
assert_eq current-root "$(last_value @agent_session_id)" 'ignore other and dead registries'

reset_case
export TMUX_TEST_PS_TTY='ttys007'
cat > "$tmp/config/sessions/old.json" <<JSON
{"pid":$$,"sessionId":"old-registry-root","kind":"interactive","updatedAt":50}
JSON
run_hook child-on-old-root
assert_eq old-registry-root "$(last_value @agent_session_id)" 'old registry tty fallback'

reset_case
export TMUX_TEST_LSOF_TTY='/dev/ttys007'
cat > "$tmp/config/sessions/old.json" <<JSON
{"pid":$$,"sessionId":"lsof-root","kind":"interactive","updatedAt":55}
JSON
run_hook child-with-restricted-ps
assert_eq lsof-root "$(last_value @agent_session_id)" 'old registry lsof fallback'

reset_case
export TMUX_TEST_PANE_TTY='/dev/pts/3'
export TMUX_TEST_PS_TTY='pts/3'
cat > "$tmp/config/sessions/linux.json" <<JSON
{"pid":$$,"sessionId":"linux-root","kind":"interactive","updatedAt":56}
JSON
run_hook linux-child
assert_eq linux-root "$(last_value @agent_session_id)" 'linux tty normalization'

reset_case
export TMUX_TEST_PS_START='Fri Aug 28 12:00:00 2026'
cat > "$tmp/config/sessions/reused.json" <<JSON
{"pid":$$,"sessionId":"stale-reused-pid","kind":"interactive","procStart":"Thu Aug 27 12:00:00 2026","tmux":"test:@1.%7","updatedAt":57}
JSON
run_hook current-after-pid-reuse
assert_eq current-after-pid-reuse "$(last_value @agent_session_id)" 'reused pid registry ignored'

reset_case
export CLAUDE_CONFIG_DIR="$tmp/.claude-personal"
mkdir -p "$CLAUDE_CONFIG_DIR/sessions"
run_hook personal-root
assert_eq claude-personal "$(last_value @agent_launcher)" 'personal launcher'

reset_case
export ANTHROPIC_BASE_URL='https://api.kimi.example/v1'
run_hook kimi-root
assert_eq claude-kimi "$(last_value @agent_launcher)" 'backend launcher'

# Snapshot refresh preserves a contained launcher only for the same live
# session and the matching normal profile. Codex learns the profile from its
# open rollout; Claude learns it from every configured live registry path.
reset_case
codex_rollout="$HOME/.codex/sessions/2026/09/10/rollout-2026-09-10T00-00-00-contained-codex.jsonl"
mkdir -p "$(dirname "$codex_rollout")"
printf '%s\n' '{"payload":{"session_id":"contained-codex"}}' > "$codex_rollout"
export TMUX_TEST_LSOF_ROLLOUT="$codex_rollout"
export TMUX_TEST_LSOF_TTY='/dev/ttys007'
export TMUX_TEST_LSOF_PID=12345
printf '@agent_kind\tcodex\n@agent_session_id\tcontained-codex\n@agent_launcher\tcontained codex\n' > "$TMUX_TEST_STATE"
"$repo/plugins/tmux-session-recovery/scripts/stamp-live-codex-panes.sh" >/dev/null
assert_eq 'contained codex' "$(last_value @agent_launcher)" 'Codex refresh preserves same contained session'
tmux set -p -t "$TMUX_PANE" @agent_launcher 'jig codex'
"$repo/plugins/tmux-session-recovery/scripts/stamp-live-codex-panes.sh" >/dev/null
assert_eq 'jig codex' "$(last_value @agent_launcher)" 'Codex refresh preserves same Jig session'
tmux set -p -t "$TMUX_PANE" @agent_session_id old-codex
"$repo/plugins/tmux-session-recovery/scripts/stamp-live-codex-panes.sh" >/dev/null
assert_eq codex "$(last_value @agent_launcher)" 'Codex refresh drops mismatched contained session'

reset_case
export CLAUDE_CONFIG_DIR="$HOME/.claude-personal"
mkdir -p "$CLAUDE_CONFIG_DIR/sessions"
cat > "$CLAUDE_CONFIG_DIR/sessions/live.json" <<JSON
{"pid":$$,"sessionId":"contained-claude","kind":"interactive","tmux":"test:@1.%7","updatedAt":59}
JSON
printf '@agent_kind\tclaude\n@agent_session_id\tcontained-claude\n@agent_launcher\tcontained claude-personal\n' > "$TMUX_TEST_STATE"
"$repo/plugins/tmux-session-recovery/scripts/stamp-live-claude-panes.sh"
assert_eq 'contained claude-personal' "$(last_value @agent_launcher)" 'Claude refresh preserves same contained session'
tmux set -p -t "$TMUX_PANE" @agent_launcher 'jig claude-personal'
"$repo/plugins/tmux-session-recovery/scripts/stamp-live-claude-panes.sh"
assert_eq 'jig claude-personal' "$(last_value @agent_launcher)" 'Claude refresh preserves same Jig session'
tmux set -p -t "$TMUX_PANE" @agent_session_id old-claude
"$repo/plugins/tmux-session-recovery/scripts/stamp-live-claude-panes.sh"
assert_eq claude-personal "$(last_value @agent_launcher)" 'Claude refresh drops mismatched contained session'
printf '@agent_launcher\tcontained claude; rm -rf /\n' >> "$TMUX_TEST_STATE"
"$repo/plugins/tmux-session-recovery/scripts/stamp-live-claude-panes.sh"
assert_eq claude-personal "$(last_value @agent_launcher)" 'Claude refresh drops invalid contained launcher'
tmux set -p -t "$TMUX_PANE" @agent_kind ''
tmux set -p -t "$TMUX_PANE" @agent_session_id contained-claude
tmux set -p -t "$TMUX_PANE" @agent_launcher 'contained claude-personal'
"$repo/plugins/tmux-session-recovery/scripts/stamp-live-claude-panes.sh"
assert_eq claude-personal "$(last_value @agent_launcher)" 'Claude refresh drops blank-kind contained launcher'
tmux set -p -t "$TMUX_PANE" @agent_kind other
tmux set -p -t "$TMUX_PANE" @agent_session_id contained-claude
tmux set -p -t "$TMUX_PANE" @agent_launcher 'contained claude-personal'
"$repo/plugins/tmux-session-recovery/scripts/stamp-live-claude-panes.sh"
assert_eq claude-personal "$(last_value @agent_launcher)" 'Claude refresh drops foreign-kind contained launcher'

reset_case
export CLAUDE_CONFIG_DIR="$tmp/custom/.claude"
mkdir -p "$CLAUDE_CONFIG_DIR/sessions"
cat > "$CLAUDE_CONFIG_DIR/sessions/live.json" <<JSON
{"pid":$$,"sessionId":"custom-claude","kind":"interactive","tmux":"test:@1.%7","updatedAt":60}
JSON
printf '@agent_kind\tclaude\n@agent_session_id\tcustom-claude\n@agent_launcher\tcontained claude\n' > "$TMUX_TEST_STATE"
"$repo/plugins/tmux-session-recovery/scripts/stamp-live-claude-panes.sh"
assert_eq claude "$(last_value @agent_launcher)" 'Claude refresh rejects custom home contained launcher'

# Snapshot-time reconciliation repairs a stale Codex tuple even if the Claude
# SessionStart hook was missed, and derives the current profile launcher.
reset_case
printf '@agent_kind\tcodex\n@agent_session_id\told-codex\n@agent_launcher\tcodex-personal\n' > "$TMUX_TEST_STATE"
cat > "$tmp/config/sessions/live.json" <<JSON
{"pid":$$,"sessionId":"reconciled-root","kind":"interactive","tmux":"test:@1.%7","updatedAt":60}
JSON
live_panes="$tmp/live-panes"
: > "$live_panes"
TMUX_LIVE_AGENT_PANES="$live_panes" \
  "$repo/plugins/tmux-session-recovery/scripts/stamp-live-claude-panes.sh"
assert_eq claude "$(last_value @agent_kind)" 'reconciler kind'
assert_eq reconciled-root "$(last_value @agent_session_id)" 'reconciler root id'
assert_eq config "$(last_value @agent_launcher)" 'reconciler profile launcher'
assert_eq '%7' "$(cat "$live_panes")" 'reconciler live pane output'

export TMUX_AGENT_SIDECAR="$tmp/agent-ids.last"
export TMUX_MRU_SIDECAR="$tmp/window-mru.last"
"$snapshot"
assert_eq $'test\t1\t0\twindow\tclaude\treconciled-root\tconfig' \
  "$(cat "$TMUX_AGENT_SIDECAR")" 'snapshot uses replacement tuple'

printf '@agent_kind\tclaude\n@agent_launcher\tclaude-kimi\n' >> "$TMUX_TEST_STATE"
: > "$live_panes"
TMUX_LIVE_AGENT_PANES="$live_panes" \
  "$repo/plugins/tmux-session-recovery/scripts/stamp-live-claude-panes.sh"
assert_eq claude-kimi "$(last_value @agent_launcher)" 'reconciler preserves Claude backend launcher'

reset_case
export TMUX_TEST_CURRENT_COMMAND=zsh
printf '@agent_kind\tclaude\n@agent_session_id\tclosed-root\n@agent_launcher\tclaude\n@claude_session_id\tclosed-root\n' > "$TMUX_TEST_STATE"
"$snapshot"
assert_eq '' "$(cat "$TMUX_AGENT_SIDECAR")" 'snapshot drops stale shell tuple'

reset_case
export TMUX_TEST_CURRENT_COMMAND=zsh
export TMUX_TEST_LSOF_FAIL=1
printf '@agent_kind\tclaude\n@agent_session_id\tkeep-on-detector-failure\n@agent_launcher\tclaude\n' > "$TMUX_TEST_STATE"
"$snapshot"
assert_eq keep-on-detector-failure "$(cut -f6 "$TMUX_AGENT_SIDECAR")" \
  'snapshot keeps stamps when a detector fails'

# An existing sidecar is authoritative for all older log rows, including
# positions it intentionally omits. A newer log row supersedes a stale sidecar
# row to close the autosave gap, and a missing sidecar retains log-only recovery.
recover="$repo/plugins/tmux-session-recovery/scripts/tmux-agent-recover.sh"
printf 'test\t1\t0\twindow\tclaude\tsnapshot-id\tclaude\n' > "$TMUX_AGENT_SIDECAR"
printf '2000-01-01T00:00:00Z\told-id\ttest\t1\t0\twindow\t/work\tclaude\tclaude\n' > "$TMUX_AGENT_LOG"
assert_eq 'test:1.0 (window) -> claude --resume snapshot-id' \
  "$("$recover" 2>/dev/null)" 'old log row does not replace sidecar'

printf 'test\t1\t0\twindow\tcodex\tcontained-id\tcontained codex\n' > "$TMUX_AGENT_SIDECAR"
: > "$TMUX_AGENT_LOG"
assert_eq 'test:1.0 (window) -> contained codex resume contained-id' \
  "$("$recover" 2>/dev/null)" 'contained Codex launcher survives sidecar recovery'

printf 'test\t1\t0\twindow\tcodex\tjig-id\tjig codex\n' > "$TMUX_AGENT_SIDECAR"
assert_eq 'test:1.0 (window) -> jig codex resume jig-id' \
  "$("$recover" 2>/dev/null)" 'Jig Codex launcher survives sidecar recovery'

printf '2099-01-01T00:00:00Z\tnew-id\ttest\t1\t0\twindow\t/work\tclaude\tclaude\n' > "$TMUX_AGENT_LOG"
assert_eq 'test:1.0 (window) -> claude --resume new-id' \
  "$("$recover" 2>/dev/null)" 'new log row replaces stale sidecar'

: > "$TMUX_AGENT_SIDECAR"
printf '2000-01-01T00:00:00Z\told-id\ttest\t1\t0\twindow\t/work\tclaude\tclaude\n' > "$TMUX_AGENT_LOG"
assert_eq '' "$("$recover" 2>/dev/null)" 'old log row ignored for omitted pane'

sidecar_epoch="$(stat -f '%m' "$TMUX_AGENT_SIDECAR" 2>/dev/null \
  || stat -c '%Y' "$TMUX_AGENT_SIDECAR")"
cutoff="$(date -u -r "$sidecar_epoch" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
  || date -u -d "@$sidecar_epoch" +%Y-%m-%dT%H:%M:%SZ)"
printf '%s\tequal-id\ttest\t1\t0\twindow\t/work\tclaude\tclaude\n' "$cutoff" > "$TMUX_AGENT_LOG"
assert_eq 'test:1.0 (window) -> claude --resume equal-id' \
  "$("$recover" 2>/dev/null)" 'same-second log row fills autosave gap'

rm "$TMUX_AGENT_SIDECAR"
printf '2000-01-01T00:00:00Z\tlog-only-id\ttest\t1\t0\twindow\t/work\tclaude\tclaude\n' > "$TMUX_AGENT_LOG"
assert_eq 'test:1.0 (window) -> claude --resume log-only-id' \
  "$("$recover" 2>/dev/null)" 'missing sidecar uses log fallback'

printf 'PASS test-record-tmux-session\n'
