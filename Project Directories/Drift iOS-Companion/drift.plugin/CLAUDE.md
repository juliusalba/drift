# Drift — Design Co-Pilot for SwiftUI and React

Drift is an autonomous design-compliance QA agent and design co-pilot for SwiftUI and React apps. It builds or serves your project, captures screens/routes, cross-references designs, watches logs/network/console diagnostics, pulls inspiration from real products, fixes visual code, and loops until the app is visibly better.

## Available Commands

### QA & Compliance
- `/drift:check` — Run a single analysis pass (build → capture → compare → report)
- `/drift:fix` — Auto-fix design discrepancies found by drift-check
- `/drift:loop` — Full autonomous loop: check → fix → rebuild → re-check → repeat
- `/drift:report` — Generate/view compliance report from the latest run

### Design Inspiration
- `/drift:inspire` — Pull design patterns from Refero + 21st.dev, synthesize into SwiftUI
- `/drift:assets` — Find stock photos, apply effects (grain/duotone/gradient), export to Xcode assets

## Bundled Design Intelligence

Drift ships with a curated design skill stack so installs do not depend on the author's local machine:

- `impeccable` — production-grade UI design, critique, polish, accessibility, typography, layout, and motion guidance.
- `anti-slop-design-review` — final pass against generic AI UI patterns, weak hierarchy, fake polish, and repetitive layouts.
- `refero-first-ui-build` and `refero-design` — reference-first design workflows using real product patterns when Refero is available.
- `design-taste-frontend` — senior product UI defaults for dense, usable app screens.
- `project-design-profile` — durable product/design context capture so future Drift runs keep the same taste.
- `ios-companion-accelerator` — iOS-focused build, simulator, verification, and workflow acceleration.
- `human-app-walkthrough` — screen-aware simulator testing with screenshots, tap/click actions, logs, artifacts, and report output.
- React route discovery and web walkthrough capture — Next/Vite/React route screenshots, console errors, page errors, failed requests, and HTTP 4xx/5xx diagnostics when Playwright is installed.

When Drift is asked to improve a screen, prefer this order:

1. Capture current app state with `/drift:check`.
2. Run a human-style walkthrough when the task is app QA, workflow testing, or coverage discovery.
3. Load or create the project design profile.
4. Use Refero/Figma references when available.
5. Apply `impeccable` and `design-taste-frontend` rules while making visual-only SwiftUI changes.
6. Run `anti-slop-design-review`.
7. Rebuild, recapture, and write a report with screenshots and remaining issues.

## IDE and CLI Bridge

Drift should run underneath the user's normal coding surface. Claude Code, Codex, Cursor, Xcode, VS Code, and terminal agents can keep their own chat UI and call Drift through:

- `$DRIFT_PLUGIN_ROOT/skills/drift-check/scripts/drift_check.py --repo "$PWD" --platform auto`
- `$DRIFT_PLUGIN_ROOT/skills/human-app-walkthrough/scripts/walkthrough_mcp.py`
- `~/.codex/walkthrough-sessions/*.json`, `*.md`, and `*.problems.json`

For the detailed integration contract, see `IDE_BRIDGE.md`.

## Key Principles

1. **Visual-only edits**: Drift only modifies visual properties (colors, spacing, fonts, layout, sizing, shape, component presentation). Never touch business logic.
2. **Regression guarding**: Every iteration compares ALL screens against the previous iteration. Net-negative changes get reverted.
3. **Confidence thresholds**: Only auto-fix discrepancies with confidence > 0.7. Lower confidence items get flagged as comments.
4. **Git safety**: Every iteration is a separate commit that can be reviewed or reverted.
5. **Free assets only**: Stock photos come from Unsplash/Pexels (free commercial license).
6. **Evidence over taste claims**: every design recommendation should cite a screenshot, source file, reference, heuristic, or simulator observation.

## MCP Dependencies

- **Figma MCP** (required): Fetches design frames and design tokens
- **Refero MCP** (recommended): Real-world screen patterns from top apps
- **21st.dev Magic MCP** (optional): Production-ready component inspiration

## Data Directory

All reports, screenshots, and analysis data are written to `drift-reports/` in the project root.

## Companion App

**DriftBar** — Native macOS menu bar app that watches Xcode builds and shows compliance scores inline. Lives in `DriftBar/`.

## Effect Presets (for /drift-assets)

`editorial` · `vibrant` · `moody` · `minimal` · `hero` · `dark_ui` · `warm_glow` · `cool_tone`
