# Drift IDE and CLI Bridge

Drift should sit underneath the user's normal coding surface. The user can keep
Claude Code, Codex, Cursor, Xcode, VS Code, or a terminal chat UI open while
Drift runs as a local evidence and QA layer.

## Integration Model

Use Drift through one of three local surfaces:

- CLI runner: `$DRIFT_PLUGIN_ROOT/skills/drift-check/scripts/drift_check.py`
- Walkthrough MCP: `$DRIFT_PLUGIN_ROOT/skills/human-app-walkthrough/scripts/walkthrough_mcp.py`
- Session files: `~/.codex/walkthrough-sessions/*.json`, `*.md`, `*.problems.json`

Agents should call the CLI for a full run, then read the JSON report paths from
stdout. IDE extensions should use the MCP or read session files directly to show
live screenshots, logs, diagnostics, and problems.

## Full Check Command

```bash
python3 $DRIFT_PLUGIN_ROOT/skills/drift-check/scripts/drift_check.py --repo "$PWD" --platform auto
```

Common React run:

```bash
python3 $DRIFT_PLUGIN_ROOT/skills/drift-check/scripts/drift_check.py \
  --repo "$PWD" \
  --platform react \
  --url http://127.0.0.1:3000 \
  --route / \
  --route /settings
```

Common SwiftUI run:

```bash
python3 $DRIFT_PLUGIN_ROOT/skills/drift-check/scripts/drift_check.py \
  --repo "$PWD" \
  --platform ios \
  --project MyApp.xcodeproj \
  --scheme MyApp \
  --surface home \
  --surface settings
```

The command prints machine-readable JSON:

```json
{
  "status": "completed",
  "platform": "react",
  "mode": "web-walkthrough",
  "report": "drift-reports/run-YYYYMMDD-HHMMSS/report.md",
  "data": "drift-reports/run-YYYYMMDD-HHMMSS/data.json",
  "walkthrough": "~/.codex/walkthrough-sessions/session.md",
  "screenshots": 4,
  "logs": 1
}
```

## IDE Contract

An IDE integration should:

1. Start a Drift run with the CLI or MCP.
2. Tail the latest session JSON for `events`, `artifacts`, and `latest_visual_artifact`.
3. Render screenshots/video on one side and events/logs/problems on the other.
4. Surface `*.problems.json` as diagnostics when a problem has `file` and `line`.
5. Let the user tap/click through the visible simulator or web viewport when the active session supports manual control.

The chat UI remains wherever the user already works. Drift only supplies the
observable app state, screenshots, network/console/log evidence, and structured
problem output that those agents can use.

## Capture Expectations

- SwiftUI: build/install or launch installed simulator app, capture screenshots,
  optional video, simulator logs, launch failures, and UI-test surfaces.
- React: discover Next/Vite/React routes, start or attach to a dev server,
  capture route screenshots, console errors, page errors, failed requests, and
  HTTP 4xx/5xx responses when Playwright is installed.
- Degraded mode: if Playwright, simulator, or build tooling is unavailable,
  Drift still writes a report with the exact missing capability and fallback
  evidence gathered.
