# tmux-session-recovery

Record which Claude Code or Codex session id runs in each tmux pane. An unexpected tmux restart no longer loses the mapping. After a restart you resume each window with the session it was running, even when many sessions share one directory.

## The problem

You run several `claude` sessions across tmux windows. The server dies: a crash, a reboot, an accidental `kill-server`. You lose which session id ran in which window.

Tracing logs by hand recovers it slowly. Matching by working directory fails when many sessions share a directory. They all land in one `~/.claude/projects/<dir>/` folder.

## How it works

Recording happens at session start, not at kill time. A tmux hook cannot read a dead pane's environment. A shell trap does not fire on a hard kill. Capturing "when the session ends" is unreliable, so a Claude Code `SessionStart` hook fires on start or resume and does two things:

1. Stamps the pane with the agent-neutral tmux options `@agent_kind`, `@agent_session_id`, and `@agent_launcher`, plus the legacy `@claude_session_id`, all queryable from the tmux server. Writing the complete tuple replaces stale state when a pane switches between Claude and Codex.
2. Appends one row to `~/.local/share/tmux/claude-sessions.log`, keyed by pane position (`session_name`, `window_index`, `pane_index`, `window_name`) plus the working directory and the launcher. Position is the key that survives a restart. That is what recovers the mapping when several sessions share a directory.

The session id comes from the hook's stdin JSON (`session_id`). The working directory is stored verbatim, never turned into a Claude projects slug. Claude replaces both `/` and `.` with `-`, so reconstructing the slug is error-prone.

Claude child processes can also fire `SessionStart` after inheriting the root process's tmux pane. Before stamping, the recorder checks Claude's live session registry for the interactive root attached to that pane. It uses the hook-provided id only when the root registry entry does not exist yet, as can happen during initial startup.

The launcher is the command that reattaches the session to the right config dir. Sessions under distinct `CLAUDE_CONFIG_DIR`s are stored separately, so a bare `claude --resume` cannot reach one recorded under a different dir. The launcher is the config dir's basename with its leading dot stripped: `~/.claude` gives `claude`, `~/.claude-personal` gives `claude-personal`, matching the shell wrappers that pin each dir. `CLAUDE_CONFIG_DIR` is read from the hook's environment.

## Install

```
/plugin marketplace add dabd/save-our-sessions
/plugin install tmux-session-recovery@save-our-sessions
```

Run more than one Claude config via `CLAUDE_CONFIG_DIR`, say a work `~/.claude` and a personal `~/.claude-personal`? Enable the plugin in each. Config dirs are isolated. A plugin enabled in one does not apply to the other.

## Verify

From inside a tmux pane, feed the hook a synthetic event:

```bash
echo '{"session_id":"test-uuid-1234","cwd":"/tmp","hook_event_name":"SessionStart","source":"startup"}' \
  | "$CLAUDE_PLUGIN_ROOT/scripts/record-tmux-session.sh"
tmux show -p @claude_session_id          # -> @claude_session_id test-uuid-1234
tail -1 ~/.local/share/tmux/claude-sessions.log
```

Outside tmux the hook is a no-op and exits 0. It never blocks a session start.

## Codex capture

Codex (0.145+) has the same hooks system, so the same architecture applies:
`scripts/record-codex-session.sh` is the Codex `SessionStart` recorder. It
stamps the pane with `@agent_kind codex`, `@agent_session_id`, and
`@agent_launcher` (from `CODEX_HOME`: `~/.codex` gives `codex`,
`~/.codex-personal` gives `codex-personal`), and appends the same log row shape
with a trailing `codex` kind column.

Codex has no plugin marketplace hook wiring; register it per profile in
`<CODEX_HOME>/hooks.json`:

```json
{ "hooks": { "SessionStart": [ { "matcher": "*", "hooks": [
  { "type": "command", "command": "/absolute/path/to/scripts/record-codex-session.sh" } ] } ] } }
```

Codex requires each hook to be trusted once; it prompts at the next
interactive start after the entry is added. Until trusted, the hook is
silently skipped.

Sessions already running when the hook lands (or before trust is granted) can
be backfilled: `scripts/stamp-live-codex-panes.sh` finds each pane's live
Codex process via its open rollout file, derives the session id and launcher,
and stamps the pane. Idempotent; run it any time before a restart.

## jig launcher preservation

Version `0.1.2` recognizes the profile-bound `SOS_AGENT_LAUNCHER` marker supplied
by [jig](https://github.com/dabd/jig). It records `jig codex`, `jig claude`, or the
matching personal profile instead of the plain client command. Arbitrary command
strings, mismatched profiles and stale session markers are rejected. Recovery
preserves the selected wrapper and conversation ID.

This is launcher preservation, not a filesystem enforcement layer. The resumed
launcher and native client determine the effective permissions.

## Window-MRU preservation

For configs whose window picker sorts on a per-window `@lf` focus stamp (an
MRU order driven by a `session-window-changed` hook and a global `@clk`
clock): those are user options in tmux server memory, and tmux-resurrect does
not save them. The snapshot script therefore also dumps each window's `@lf`
by position to `~/.local/share/tmux/resurrect/window-mru.last`, and
`scripts/restore-window-mru.sh` re-stamps windows after a restore and raises
`@clk` to at least the highest restored stamp (never lowered, so re-running
is safe). Wire it as the resurrect post-restore hook:

```
set -g @resurrect-hook-post-restore-all '"/path/to/scripts/restore-window-mru.sh"'
```

Configs without `@lf` are unaffected: the sidecar is empty and restore is a
no-op.

## Configuration

- `TMUX_CLAUDE_LOG` overrides the log path. Default `~/.local/share/tmux/claude-sessions.log`. `TMUX_AGENT_LOG` takes precedence where both are set.
- `TMUX_AGENT_SIDECAR` / `TMUX_MRU_SIDECAR` override the two sidecar paths under `~/.local/share/tmux/resurrect/`.

## Recovery after a restart

The capture half is this plugin. tmux-resurrect closes the loop.

`scripts/tmux-agent-snapshot.sh` runs at every resurrect save. It writes each pane's id by position to `~/.local/share/tmux/resurrect/agent-ids.last`. Wire it as the `@resurrect-hook-post-save-all` hook (see the repository README).

Before writing, the snapshot refreshes Claude mappings from Claude's live session registry and Codex mappings from open rollout files. It then clears old recovery stamps from confirmed shell panes that have no live agent. This makes pane reuse and clean agent exits self-healing while retaining non-shell panes when process detection is inconclusive.

`scripts/tmux-agent-recover.sh` runs after a restart. It prints the resume command per restored pane, matched by position. An append-log row at least as new as the sidecar supersedes that pane's snapshot row, covering sessions started or replaced between resurrect saves without reviving older sessions that previously occupied an intentionally empty pane.

The scripts are agent-neutral. A pane is recovered if it carries `@agent_session_id` (with `@agent_kind`, default `claude`), or the legacy `@claude_session_id` the SessionStart hook sets. The reader dispatches by kind and launcher: `<launcher> --resume <id>` for claude (e.g. `claude-personal --resume <id>`), `<launcher> resume <id>` for codex. Rows and sidecar entries predating the launcher column default to `claude`, so old logs still recover.

### Working directory

`claude --resume <id>` is cwd-scoped: it only finds a session whose project slug matches the current directory. tmux-resurrect sometimes restores a pane to a different directory than the session ran in (often `$HOME`), so a bare resume fails with "No conversation found" even with the right launcher. The reader compares each restored pane's current path against the cwd the recorder logged for that session; on a mismatch it prefixes the command with `cd <recorded-cwd> &&`. When they match, it emits the bare resume. Unplaced sessions in the report always get the `cd` prefix, since there is no live pane to match against.

### Completeness report

Position-keyed recovery can only restore what was live at snapshot time. If a window was later reused by a second session, the first session is stamped over and appears in no restored position: recovery would restore it nowhere and say nothing. To close that gap the reader emits, on stderr, every session the recorder saw that was **not** placed into a restored window, is still resumable (a transcript exists under a known config dir), and was seen recently. stdout stays the clean per-pane placement list, safe to pipe into `tmux send-keys`; the report is advisory on stderr.

- `TMUX_AGENT_RECENT_DAYS` bounds the report's lookback. Default `3`.
- `TMUX_AGENT_PROJECT_DIRS` (colon-separated `<configdir>/projects` paths) overrides where the resumable check looks for transcripts. Defaults to the active `CLAUDE_CONFIG_DIR` plus `~/.claude` and `~/.claude-personal`.

Both scripts honor `TMUX_AGENT_SIDECAR` to override the sidecar path. Default `~/.local/share/tmux/resurrect/agent-ids.last`.

## License

MIT. See `LICENSE`.
