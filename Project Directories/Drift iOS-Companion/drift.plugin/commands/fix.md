---
description: Fix the problems the latest Drift check found, then re-check
argument-hint: "[route or screen name]"
---

Fix what the latest Drift check found in this project.

1. Find the newest `drift-reports/run-*/data.json` (largest folder name). If there is none, run `/drift:check` first.
2. Take the screens whose `status` is `review` or `fail`. If the user named a route or screen in `$ARGUMENTS`, take only that one.
3. For each screen, read its `console`, `network` and `problems` lists and look at its capture (`screenshot_path`, relative to `drift-reports/`). For each item:
   - Uncaught errors and console errors: find the component or module that throws and fix the cause.
   - Failed requests (4xx, 5xx, failed): find the code that makes the request. Fix a wrong URL, a missing asset or a missing route. If the server or a third party is at fault, say so instead of changing code.
   - Problems from the walkthrough: follow their `recommendation` and `file`/`line` when given.
4. Keep each change to what the error needs. Don't restyle or refactor unrelated code.
5. Run `/drift:check` again and compare: list each item as fixed, still failing, or new.

Do not commit. Tell the user which files changed and what is left.
