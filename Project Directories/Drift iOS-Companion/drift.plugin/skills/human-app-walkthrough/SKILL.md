---
name: human-app-walkthrough
description: "Human-style visual app testing loop for web, desktop, and mobile apps. Use when the user asks Codex to test screens, buttons, forms, navigation, features, flows, or an entire app like a human would: analyze the screen as an image, click/type/scroll through the UI, verify results, keep a coverage map, and repeat until the reachable app surface is tested."
---

# Human App Walkthrough

## Goal

Test the app like a careful human operator: look at the current screen, understand the visible controls, perform the next realistic action, verify the result visually and functionally, record what was covered, and continue until the reachable product surface has been exercised.

Do not stop after a single smoke test. Build a coverage map and loop through screens, menus, buttons, forms, modals, empty/error/loading states, and primary workflows.

Use the local session UI for substantial walkthroughs. It is the visual operator console for the test: real Start Session button, live app preview for web targets, latest screenshot/artifact preview for native targets, current step/status, diagnostic rail, artifacts list, visible timeline, and persistent JSON/Markdown/problem recordings. Use the CLI or MCP server when another agent, IDE, script, or test runner needs to communicate with the recorder.

## Tool Routing

Choose the most observable tool for the app surface:

- Web app on localhost, file URL, or browser tab: use the `browser` skill/plugin first when available.
- Web app without Browser access: use the `playwright` skill and its CLI wrapper.
- Native desktop app or authenticated browser already open in a user profile: use Computer Use after checking current app state.
- iOS app: use `ios-simulator` or `xcodebuildmcp` if the task needs simulator build/run/control.
- API-only verification is not enough for this skill. Use it only to support a visible workflow finding.

For web work, combine DOM snapshots with screenshots. DOM snapshots identify stable controls; screenshots catch visual layout, disabled-looking controls, overlays, clipping, and state changes.

## Background Diagnostics

Run diagnostics alongside the visible walkthrough. A screen can look fine while the browser console, network layer, server logs, worker logs, or simulator logs show the real bug.

Before the first action, identify the available diagnostic sources:

- Browser console: use Browser `tab.dev.logs()` when available, or Playwright/DevTools console capture.
- Network/API: watch failed requests, 4xx/5xx responses, blocked CORS, redirects, stalled uploads/downloads, and unexpected response bodies when tooling exposes them.
- Dev server logs: keep the app server terminal output visible or capture it to a log file when starting the server.
- Backend/worker logs: tail relevant local worker/API logs for flows that trigger jobs, uploads, webhooks, email, media processing, or database sync.
- Native/mobile logs: use simulator or app logs for iOS/native flows.

During the loop, check diagnostics after every action that changes state, submits data, loads data, uploads/downloads, authenticates, or opens an expensive screen. Record relevant lines in the session UI's diagnostics fields, tied to the exact screen and action.

Treat these as findings even when the visible UI seems acceptable:

- Browser uncaught exceptions or hydration/runtime errors.
- Failed API request, 500, unexpected 401/403, CORS error, or request loop.
- Console error tied to a clicked control or rendered screen.
- Server stack trace or worker failure after a UI action.
- Stale pending request that leaves loaders or buttons in an inconsistent state.
- Download/upload request succeeds but file is missing, corrupt, empty, or wrong type.

## AI Feature Testing

Yes: test AI-powered app features when the app exposes them and safe test credentials/data are available. Treat AI flows as product workflows plus model-quality checks.

For AI chat, generation, search, agent, transcription, TTS, image, ranking, recommendation, or automation features:

- Use safe, synthetic prompts and fixtures. Do not enter private user data, secrets, payment data, or real customer content unless the user explicitly approves the exact data and destination.
- Record prompt, visible output, latency, streaming behavior, cancellation behavior, retry/regenerate behavior, and error handling.
- Test empty prompt, normal prompt, long prompt, malformed input, unsupported file/type, network failure, and rate-limit/auth states when feasible.
- Verify UI states: disabled submit while running, stop/cancel, loading/progress, partial streaming, final result, copy/download/save, and retry.
- Check diagnostics: model/API request failures, 401/403, 429, 500, timeout, malformed response, missing tool result, and frontend parse errors.
- For qualitative output, judge against the app's stated job: relevance, completeness, tone, formatting, grounding/citations when expected, and whether the UI honestly communicates uncertainty.
- Record model issues as `finding` events and UX/product opportunities as `design-review` events.

Do not claim model quality is fully validated from one prompt. Use a small prompt matrix and state the remaining risk.

## Design Review And Variation Loop

When the user asks to test or improve design while walking the app:

1. Capture the current screen and interaction state.
2. Compare against product-specific best practices: clarity, hierarchy, density, control discoverability, accessibility, responsive behavior, loading/error states, and repeated-use ergonomics.
3. Use project design guidance and relevant design skills when changing code. For substantial UI redesigns, use `refero-design` / `refero-first-ui-build` for references and `anti-slop-design-review` before handoff when available.
4. Record each design issue as a `design-review` event with route, component, file/line if known, recommendation, and variant.
5. Create variations only when they test a real decision. Name the hypothesis, change one major variable at a time, and preserve the original behavior unless the user asks to replace it.
6. After implementing a variation, re-run the walkthrough on the affected screen and record the before/after evidence.

Good variation examples:

- Denser operational layout versus spacious marketing-like layout.
- More explicit AI progress states versus minimal loader.
- Sidebar action group versus floating toolbar.
- Inline validation versus modal error summary.
- Compact table controls versus card list controls.

Avoid generic visual churn. A design recommendation should connect to a user workflow, comprehension problem, accessibility issue, conversion goal, or repeated-use efficiency.

## Communication Interfaces

All interfaces write the same session files under `~/.codex/walkthrough-sessions` by default. When bundled inside Drift, resolve scripts from `${CLAUDE_PLUGIN_ROOT}/skills/human-app-walkthrough/scripts` or from this skill's installed directory.

### UI

Start or reuse the local control panel:

```bash
python3 ${CLAUDE_PLUGIN_ROOT}/skills/human-app-walkthrough/scripts/walkthrough_ui.py \
  --port 8765 \
  --data-dir ~/.codex/walkthrough-sessions
```

Open `http://127.0.0.1:8765` and use **Start session** for manual/operator visibility.

For powerful visual testing, keep this UI open while the automation runs:

- The center pane is the operator view: target iframe when possible, otherwise the latest captured screenshot or screen-recording artifact.
- The top metrics show step volume, passes, failures, and blocked/review states.
- The timeline is the human-readable recording of observations, actions, findings, and design reviews.
- The inspector is where every step gets its screen, route, component, expected/actual result, recommendation, and diagnostics.
- The diagnostics rail should receive browser console errors, failed network calls, server logs, worker logs, and simulator logs tied to the exact action.
- Attach screenshots, screen recordings, traces, and exported reports as artifacts so the UI becomes the playback surface and the final evidence bundle. Image and video artifacts render inline in the preview.

### CLI

Use the CLI when Codex, shell scripts, CI, or an IDE task needs to write into a session:

```bash
WALKTHROUGH=${CLAUDE_PLUGIN_ROOT}/skills/human-app-walkthrough/scripts/walkthrough_cli.py

SESSION_ID=$(python3 "$WALKTHROUGH" start \
  --app "App name" \
  --target "http://localhost:3000" \
  --scope "End-to-end visible workflow" | python3 -c 'import sys,json; print(json.load(sys.stdin)["id"])')

python3 "$WALKTHROUGH" event \
  --session "$SESSION_ID" \
  --type action \
  --screen "Settings" \
  --action "Clicked Save" \
  --expected "Toast appears" \
  --actual "Toast appears" \
  --status passed

python3 "$WALKTHROUGH" finding \
  --session "$SESSION_ID" \
  --screen "Dashboard" \
  --action "Clicked Refresh" \
  --expected "Data reloads" \
  --actual "Loader stayed active" \
  --status failed \
  --severity P1 \
  --network "GET /api/items 500" \
  --console "Uncaught TypeError"
```

### Generic iOS Adapter

Use the bundled iOS adapter for Drift-style app testing:

```bash
python3 ${CLAUDE_PLUGIN_ROOT}/skills/human-app-walkthrough/scripts/ios_walkthrough.py \
  --repo "$PWD" \
  --build-install \
  --record-video
```

Useful options:

```bash
# Resolve project, scheme, and simulator without building.
python3 ${CLAUDE_PLUGIN_ROOT}/skills/human-app-walkthrough/scripts/ios_walkthrough.py --repo "$PWD" --mode plan

# Build/install/launch a known scheme.
python3 ${CLAUDE_PLUGIN_ROOT}/skills/human-app-walkthrough/scripts/ios_walkthrough.py \
  --repo "$PWD" \
  --project "MyApp.xcodeproj" \
  --scheme "MyApp" \
  --build-install

# Capture app-specific UI-test surfaces when the app supports launch arguments.
python3 ${CLAUDE_PLUGIN_ROOT}/skills/human-app-walkthrough/scripts/ios_walkthrough.py \
  --repo "$PWD" \
  --build-install \
  --surface home \
  --surface settings \
  --surface onboarding

# Capture an already-installed simulator app when the build scheme is blocked.
python3 ${CLAUDE_PLUGIN_ROOT}/skills/human-app-walkthrough/scripts/ios_walkthrough.py \
  --repo "$PWD" \
  --bundle-id "com.example.MyApp"
```

The adapter infers the Xcode project/workspace, scheme, simulator, built `.app`, and bundle id when possible. It records a walkthrough session, screenshots, simulator logs, optional video, launch results, and blockers into the same operator console.

### MCP

Use the MCP server when Codex, Claude, IDE agents, or another harness can call tools directly:

```bash
python3 ${CLAUDE_PLUGIN_ROOT}/skills/human-app-walkthrough/scripts/walkthrough_mcp.py
```

Tools exposed:

- `start_walkthrough_session`
- `record_walkthrough_event`
- `record_walkthrough_artifact`
- `export_walkthrough_problems`
- `finish_walkthrough_session`
- `list_walkthrough_sessions`
- `get_walkthrough_session`

## Walkthrough Loop

1. Establish scope.
   Identify the app URL, bundle, simulator target, or current screen. If scope is vague, infer the main runnable target from repo scripts or active app state.

2. Start the session UI and recording.
   Prefer `scripts/walkthrough_ui.py` for real app audits when the user wants a visible operator panel:

   ```bash
   python3 ${CLAUDE_PLUGIN_ROOT}/skills/human-app-walkthrough/scripts/walkthrough_ui.py \
     --port 8765 \
     --data-dir ~/.codex/walkthrough-sessions
   ```

   Open `http://127.0.0.1:8765`, press **Start session**, and keep recording observations/actions/findings as the walkthrough runs. If the UI is not visible or another automation needs to communicate, use `scripts/walkthrough_cli.py` or the MCP server instead.

   If a full UI is unnecessary, use `scripts/new_report.py` for a markdown-only report:

   ```bash
   python3 ${CLAUDE_PLUGIN_ROOT}/skills/human-app-walkthrough/scripts/new_report.py \
     --app "App name" \
     --target "http://localhost:3000" \
     --out output/walkthrough
   ```

3. Observe before acting.
   Capture the current URL/screen name, visible controls, screenshot, console/runtime errors, network/API failures, server logs if available, and obvious blocked states.

4. Build the action frontier.
   List visible actions a human would try: nav items, buttons, links, tabs, filters, menus, toggles, form fields, upload/drop areas, keyboard shortcuts, drawers, modals, and destructive actions requiring confirmation.

5. Pick the next action by priority.
   Cover high-value product flows first, then navigation breadth, then edge states. Avoid repeating actions that return to a previously verified state unless new inputs or state make them meaningfully different.

6. Act like a user.
   Click, type, select, drag, scroll, upload a safe local test fixture, submit, go back, or open/close UI. Do not perform real purchases, sends, deletes, production writes, or irreversible account changes without explicit user approval.

7. Verify the result.
   After every action, wait for UI stabilization, capture a fresh observation, and check the expected result: navigation, toast, modal, state change, validation error, saved value, download, upload, or disabled/enabled state. Also scan diagnostics for new console errors, failed requests, and backend/server log lines caused by the action.

8. Record coverage and findings.
   Mark the action as passed, failed, blocked, or needs review in the session UI. Include the screen, control, input used, expected behavior, actual behavior, evidence path or screenshot, and diagnostic text when relevant.

9. Continue until done.
   Stop only when the frontier is empty, remaining paths are blocked by credentials/data/approval, or the user-specified time/scope limit is reached. Report untested areas explicitly.

## Coverage Model

Track states as `screen + mode + key data state`, not just URLs. Examples:

- `/settings`, profile tab, valid saved profile
- `/settings`, profile tab, required field validation
- editor, preview playing, trim handles changed
- dashboard, empty state
- dashboard, populated state, filter applied

Treat these as distinct coverage items:

- Primary navigation route
- Secondary tab or sidebar item
- Modal open and close paths
- Form happy path and validation path
- Toggle on/off behavior
- Upload/download path
- Search/filter/sort path
- Empty/loading/error/success state
- Responsive or viewport-specific layout when relevant
- Auth/permission boundary when safe to test

Read `references/coverage-checklist.md` when the app is broad or the user asks for a full audit.

## Human-Like Heuristics

- Prefer visible affordances over hidden DOM-only elements.
- If multiple controls look similar, inspect labels, tooltips, and surrounding context before clicking.
- Scroll like a user would to reveal lower content, sticky footers, and hidden actions.
- Use realistic inputs, including invalid inputs for validation checks.
- Revisit screens after state-changing actions to confirm persistence.
- Check that disabled, loading, and selected states are visually clear.
- Watch for overlap, clipped text, offscreen modals, blocked clicks, stale loaders, and console errors.
- If the UI gets stuck, try one human recovery action: close modal, Escape, back, refresh, or return to home. Then record the stuck state.

## Done Criteria

A walkthrough is complete when the final report includes:

- Scope tested and tool used
- Screens/states covered
- Actions performed
- Pass/fail/blocked table
- Screenshots or traces for important states
- Console, network, and app/server log evidence for failures
- IDE/CI problem export when findings map to routes, components, files, or lines
- Design-review recommendations and variants when design was in scope
- Bugs with reproduction steps
- Explicit untested surfaces and why
- Recommended next verification, if blocked

Do not claim "entire app tested" unless every reachable feature in the coverage map was exercised or listed as blocked.
