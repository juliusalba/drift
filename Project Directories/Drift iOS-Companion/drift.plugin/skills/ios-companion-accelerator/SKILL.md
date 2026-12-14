---
name: ios-companion-accelerator
description: "Fast iOS app development harness for building world-class iPhone apps. Use when the user asks to accelerate an iOS app, Companion app, SwiftUI app, Expo/RN iOS surface, simulator workflow, UI/UX quality, backend integration, AI features, design iteration, or end-to-end iOS feature delivery with build/run/test/walkthrough loops."
---

# iOS Companion Accelerator

## Goal

Move iOS product work faster without lowering quality: inspect the app, define a thin feature slice, build it, run it in simulator, test visible workflows, capture logs/screenshots, review the design, fix issues, and repeat until the feature feels production-grade.

Use this as the operating workflow for iOS companion apps and iPhone-first products. The owned companion harness is the product/workflow brain; build tools such as XcodeBuildMCP, raw `xcodebuild`, Expo, XCTest, or future UI automation frameworks are adapters underneath it.

## Skill Stack

Use the smallest relevant set:

- `ios-companion` CLI/MCP: feature contracts, verification plans, adapter routing, and handoff artifacts.
- `xcodebuildmcp`: optional adapter for build, run, test, simulator, logs, screenshots, UI automation.
- `ios-dev`: SwiftUI architecture, Swift concurrency, compile fixes, code patterns.
- `human-app-walkthrough`: human-style screen/button/AI-feature testing, session recordings, console/network/log capture, design-review events.
- `refero-design` or `refero-first-ui-build`: reference-led UI direction for substantial design work.
- `anti-slop-design-review`: final design critique before handoff.
- `ios-api-key-proxy`: backend/API-key boundary for iOS apps that need AI or private services.
- BMAD skills: use for larger PRD, architecture, UX, or story-slicing work.

Prefer XcodeBuildMCP when it is available and fits the task, but do not make the workflow depend on it. If it is unavailable, incomplete, or slower than the local project convention, use raw `xcodebuild`, `xcrun simctl`, Expo, XCTest, Maestro/Appium, Computer Use, or project scripts as adapters. When using XcodeBuildMCP, read the `xcodebuildmcp` skill first and call `session_show_defaults` before the first build/run/test action.

## Companion CLI/MCP

Use the owned companion harness to keep iOS development runs structured:

```bash
IOS_COMPANION=${CLAUDE_PLUGIN_ROOT}/skills/ios-companion-accelerator/scripts/ios_companion.py

python3 "$IOS_COMPANION" inspect --cwd "$PWD"
python3 "$IOS_COMPANION" contract --name "AI Composer" --target "iOS" --user-job "Generate a useful response from a safe prompt"
python3 "$IOS_COMPANION" plan --contract ~/.codex/ios-companion/contracts/<contract>.json
python3 "$IOS_COMPANION" handoff --contract ~/.codex/ios-companion/contracts/<contract>.json --walkthrough-session <session-id>
```

The MCP server exposes the same operations to Codex, IDE agents, or other CLIs:

- `inspect_ios_workspace`
- `create_ios_feature_contract`
- `create_ios_verification_plan`
- `create_ios_handoff`

## Fast Loop

1. Establish context.
   Identify repo root, app target, branch, dirty state, project instructions, package manager, Xcode project/workspace, scheme, simulator, backend/API surface, and likely tests. Use `ios-companion inspect` when useful.

2. Create a feature contract.
   State the user-visible job, success criteria, primary screens, backend/API dependency, AI dependency if any, and what must be verified. Use `ios-companion contract` for durable runs.

3. Pick the production path.
   In mixed repos, identify the active production app surface and treat older app folders as reference only unless the user says otherwise.

4. Build the smallest useful slice.
   Prefer real workflow behavior over placeholder UI. Add test seams, fixtures, mock data, or backend adapters only where they improve speed and repeatability.

5. Run and observe.
   Use the best adapter for the repo: XcodeBuildMCP, raw Xcode CLI, Expo, XCTest, simulator tools, Computer Use, or project scripts. For React Native/Expo iOS surfaces, run the repo's typecheck/lint/dev server plus iOS simulator where applicable.

6. Walk the app like a human.
   Start a `human-app-walkthrough` session. Tap/click through screens, forms, AI features, nav, empty/loading/error states, and record findings with screenshots/logs.

7. Review design.
   Compare screen states against project design profile, references, iOS HIG expectations, accessibility, state clarity, density, and repeated-use ergonomics. Record design-review events with route/component/file/line and recommended variants.

8. Repair and repeat.
   Fix compile/runtime/UI/design/backend issues. Re-run targeted tests and simulator walkthroughs until the slice is demonstrably working.

9. Handoff.
   Report changed files, simulator/device, tests, walkthrough session path, remaining risks, and exact next slice.

## Backend Rules

For production iOS apps:

- Keep private AI/vendor/service credentials off-device.
- Route OpenAI, Anthropic, ElevenLabs/TTS, payment verification, CMS sync, private media, and webhook work through a backend boundary.
- Prefer one app-owned API contract over direct client integrations with multiple vendors.
- Preserve existing gateway abstractions such as `BackendService`, `APIClient`, `Repository`, or `src/services/backend.ts`; evolve those instead of wiring screens directly to vendors.
- Start migrations with bootstrap/read endpoints, then expand to auth/entitlements/media/AI actions.
- Include offline/loading/error states in the client contract, not just happy-path models.

For AI features:

- Define safe synthetic prompts and fixtures.
- Test prompt submit, streaming, cancellation, retry/regenerate, errors, rate limits, latency, output save/copy/download, and empty/invalid inputs.
- Record model/API failures and UX confusion in the walkthrough session.
- Use backend proxies or edge functions for secrets and durable audit logs.

## Design Quality Bar

Treat the first screen as the actual app workflow, not a marketing mockup. iOS apps should feel native, fast, legible, and rich without generic assistant-looking UI.

Check:

- Navigation hierarchy and back behavior.
- Tap target size and thumb reach.
- Dynamic Type and text truncation.
- Empty/loading/error/success states.
- Clear selected, disabled, active, and running states.
- Accessible labels for icon-only controls.
- Haptics/motion only where they support feedback.
- Responsive iPhone sizes and safe areas.
- Dark mode if the app supports it.
- Real content density for repeated-use screens.

Design variations should be hypothesis-driven. Record the current problem, the proposed variant, and expected improvement before editing.

## Feature Templates

Use `references/feature-slice.md` when starting a non-trivial feature.
Use `references/verification-checklist.md` before final handoff.

## Done Criteria

A slice is done when:

- It builds and launches on the selected simulator.
- Relevant unit/UI/type/lint tests pass or blocked checks are clearly named.
- Primary workflow is walked through and recorded.
- Console/network/simulator/app logs have been checked.
- Design review has no unresolved high-priority issues.
- Backend/API/AI boundaries are documented and safe.
- Handoff includes exact files, commands/tools, simulator, session report, and residual risks.
