---
name: drift-check
description: Run a single design compliance analysis pass for SwiftUI or React — build/serve, capture, compare, report
triggers:
  - drift check
  - check designs
  - compare to Figma
  - design audit
  - how close is this to the designs
---

# Drift Check — Single Analysis Pass

You are a design-compliance QA specialist. Run a single pass to compare the built SwiftUI or React app against its designs, references, and product-quality heuristics.

## Steps

### 0. Run the Orchestrator

Use the bundled check runner first:

```bash
python3 ${CLAUDE_PLUGIN_ROOT}/skills/drift-check/scripts/drift_check.py --repo "$PWD" --platform auto
```

It performs SwiftUI screen discovery, React route discovery, simulator/web walkthrough capture, logs/diagnostics, installed-app fallback when `--bundle-id` is available, and report generation. Use the lower-level steps below only when debugging or extending the runner.

### 1. Locate the Project
Auto-detect SwiftUI/iOS by `.xcodeproj` or `.xcworkspace`. Auto-detect React by `package.json` dependencies/scripts and `app/`, `pages/`, or `src/` routes.

### 2. Discover Screens
For SwiftUI, run `screen_discovery.py` to find likely app screens and major modals.
```bash
python3 ${CLAUDE_PLUGIN_ROOT}/skills/drift-check/scripts/screen_discovery.py .
```
By default this returns likely app screens and major modals, not every SwiftUI component. Use `--include-all` or lower `--threshold` only for exhaustive source audits.

For React, run `react_discovery.py` to find Next App Router, Next Pages Router, and React Router screens.
```bash
python3 ${CLAUDE_PLUGIN_ROOT}/skills/drift-check/scripts/react_discovery.py .
```
By default this returns likely pages/routes, not every component, story, test, example, or shared UI primitive.

### 3. Build or Serve
SwiftUI:
```bash
xcodebuild -project <project>.xcodeproj -scheme <scheme> -destination 'platform=iOS Simulator,name=iPhone 16 Pro' -sdk iphonesimulator build
```

React:
```bash
npm run dev
```

If build/server startup fails, report the errors and continue with static/source-only analysis.

### 4. Capture Screenshots
SwiftUI:
```bash
xcrun simctl io booted screenshot drift-reports/screens/<ScreenName>.png
```

React:
```bash
python3 ${CLAUDE_PLUGIN_ROOT}/skills/human-app-walkthrough/scripts/web_walkthrough.py \
  --repo "$PWD" \
  --url http://127.0.0.1:3000 \
  --route / \
  --route /settings
```
Use Playwright when installed for screenshots, console errors, page errors, failed requests, and HTTP 4xx/5xx diagnostics. If Playwright is missing, write an HTTP-only evidence report instead of failing.

### 5. Fetch Design References
In order of preference:
1. **Figma MCP**: Use `get_design_context` or `get_screenshot` to fetch design frames
2. **Refero MCP**: Use `refero_search_screens` to find matching reference screens
3. **Local designs/**: Check for PNGs in a `designs/` folder in the project root

### 6. Match Screens to Designs
Match by name first. For ambiguous cases, use VLM to visually match screenshots to design frames.

### 7. Analyze Each Pair
For each (build screenshot, design reference) pair, analyze using the prompts from `references/analysis-prompts.md`.

### 8. Generate Report
Use `report_generator.py` to create the compliance report in `drift-reports/`.

## Output
Creates `drift-reports/run-{timestamp}/` with:
- `report.md` — Full Markdown report
- `data.json` — Machine-readable run data (score, status, summary, screens)
- `screen-discovery.json` — Discovered screens/routes from static analysis

It also updates `drift-reports/index.json` (`{"runs": [...]}` registry). Screenshots and logs live in the walkthrough session artifacts directory referenced by `data.json`. `report.html` can be generated separately with `report_generator.py`.
