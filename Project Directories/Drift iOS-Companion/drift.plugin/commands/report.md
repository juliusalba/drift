---
description: Summarise the latest Drift check and open its dashboard
---

1. Find the newest `drift-reports/run-*/` folder in this project. If there is none, say so and suggest `/drift:check`.
2. Read its `data.json` and summarise in five lines or fewer: when it ran, how many screens were captured and how many are clean, the console error and failed request counts, and the routes that need attention. If `status` is `no-evidence`, say nothing was captured and quote `failure`.
3. Open the dashboard: `bash "${CLAUDE_PLUGIN_ROOT}/scripts/dashboard.sh" "$PWD"`. Give the user the URL it prints.
