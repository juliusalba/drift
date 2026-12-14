---
description: Open the Drift dashboard for this project (screens, console errors, failed requests, history)
argument-hint: "[--stop]"
---

Start the Drift dashboard for the current project and open it in the browser:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/dashboard.sh" "$PWD" $ARGUMENTS
```

The first start installs the dashboard's packages and builds it, which takes about a minute. Later starts take a few seconds. It serves only on `127.0.0.1:4747`; set `DRIFT_DASHBOARD_PORT` to use another port. `--stop` shuts it down.

Tell the user the URL the script printed. If there are no checks yet, say that **Run check** in the dashboard or `/drift:check` here will make the first one. If the script fails, show the last lines of its log and the path it printed.
