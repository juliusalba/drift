---
description: What to work on next across every project on this Mac, ranked by Claude, plus a cleanup plan
argument-hint: "[refresh|show|cleanup|start <item-id>]"
---

Drift keeps one picture of what is happening on this Mac: running and failed jobs, Claude sessions, dev servers, git repos, open pull requests and the nightly doctor's list. It ranks what to do next. DriftBar's Today tab shows the same list.

Run the step that matches `$ARGUMENTS` (default `show`):

- `show`: print the current ranked list.
  ```bash
  python3 "${CLAUDE_PLUGIN_ROOT}/assistant/today.py" show
  ```
- `refresh`: take a fresh snapshot and rank again if anything changed (one Claude call on the account in `~/.config/drift/config.json`, about a minute).
  ```bash
  python3 "${CLAUDE_PLUGIN_ROOT}/assistant/today.py" refresh
  ```
- `cleanup`: build the cleanup plan, then show it. Apply a step only when the user says so, with `cleanup.py apply jobs` or `cleanup.py apply worktrees`.
  ```bash
  python3 "${CLAUDE_PLUGIN_ROOT}/assistant/today.py" cleanup-plan && cat ~/.cache/drift/assistant/cleanup.json
  ```
- `start <item-id>`: start that ranked item's brief as a tracked Claude session (it shows in DriftBar and in `job list`).
  ```bash
  python3 "${CLAUDE_PLUGIN_ROOT}/assistant/run.py" --item <item-id>
  ```

After `show` or `refresh`, tell the user the top three items in plain sentences, with the repo and what each needs. Data lives in `~/.cache/drift/assistant/` (`snapshot.json`, `priorities.json`, `cleanup.json`, `runs/`).
