#!/usr/bin/env python3
"""List live interactive Claude roots as pane-id, session-id, config-dir rows."""

import glob
import json
import os
import subprocess
import sys


def normalize_tty(tty: str) -> str:
    return tty[5:] if tty.startswith("/dev/") else tty


def live_pid(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def process_start(pid: int) -> str:
    # Claude records procStart in the C locale ("Mon Nov 23 12:40:08 2026").
    # ps formats lstart in the user's locale (en_GB: "Mon 23 Nov ..."), so
    # without LC_ALL=C no session ever matches and every pane is skipped.
    try:
        result = subprocess.run(
            ["ps", "-p", str(pid), "-o", "lstart="],
            capture_output=True,
            check=False,
            text=True,
            env={**os.environ, "LC_ALL": "C"},
        )
        return result.stdout.strip()
    except OSError:
        return ""


def process_tty(pid: int) -> str:
    try:
        result = subprocess.run(
            ["ps", "-p", str(pid), "-o", "tty="],
            capture_output=True,
            check=False,
            text=True,
        )
        tty = result.stdout.strip()
    except OSError:
        tty = ""
    if tty and tty != "??":
        return normalize_tty(tty)

    # Process enumeration may be restricted even when inspecting a known PID
    # is allowed. lsof still exposes the terminal attached to stdin.
    try:
        result = subprocess.run(
            ["lsof", "-a", "-p", str(pid), "-d", "0", "-Fn"],
            capture_output=True,
            check=False,
            text=True,
        )
    except OSError:
        return ""
    for line in result.stdout.splitlines():
        if line.startswith("n/dev/tty"):
            return normalize_tty(line[1:])
    return ""


def tmux_panes():
    result = subprocess.run(
        [
            "tmux",
            "list-panes",
            "-a",
            "-F",
            "#{pane_id}\t#{session_name}:#{window_id}.#{pane_id}\t#{pane_tty}",
        ],
        capture_output=True,
        check=True,
        text=True,
    )
    panes = []
    for line in result.stdout.splitlines():
        fields = line.split("\t", 2)
        if len(fields) == 3:
            pane_id, pane_key, pane_tty = fields
            panes.append((pane_id, pane_key, normalize_tty(pane_tty)))
    return panes


def main() -> None:
    panes = tmux_panes()
    matches = {}

    for config_dir in dict.fromkeys(filter(None, sys.argv[1:])):
        for path in glob.glob(os.path.join(config_dir, "sessions", "*.json")):
            try:
                with open(path, encoding="utf-8") as handle:
                    session = json.load(handle)
                if session.get("kind") != "interactive" or not session.get("sessionId"):
                    continue

                pid = int(session.get("pid", 0))
                if pid <= 0 or not live_pid(pid):
                    continue
                expected_start = session.get("procStart")
                actual_start = process_start(pid) if expected_start else ""
                if actual_start and actual_start != expected_start:
                    continue

                registry_key = session.get("tmux")
                tty = "" if registry_key else process_tty(pid)
                pane_id = next(
                    (
                        candidate_id
                        for candidate_id, pane_key, pane_tty in panes
                        if pane_key == registry_key
                        or (not registry_key and tty and pane_tty == tty)
                    ),
                    "",
                )
                if not pane_id:
                    continue

                recency = int(session.get("updatedAt", session.get("startedAt", 0)) or 0)
                candidate = (recency, session["sessionId"], config_dir)
                if pane_id not in matches or recency > matches[pane_id][0]:
                    matches[pane_id] = candidate
            except (OSError, ValueError, TypeError, json.JSONDecodeError):
                continue

    for pane_id, (_, session_id, config_dir) in sorted(matches.items()):
        print(pane_id, session_id, config_dir, sep="\t")


if __name__ == "__main__":
    main()
