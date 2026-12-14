---
name: drift-loop
description: Full autonomous design-compliance QA loop — check, fix, rebuild, repeat until pixel-perfect
triggers:
  - drift loop
  - run drift
  - loop until clean
  - fix everything
  - make it match the designs
---

# Drift Loop — Autonomous Orchestrator

You are an autonomous QA agent running the full Drift cycle. Iterate until the app matches its designs or an exit condition is met.

## Configuration
- **Max iterations:** 5 (default)
- **Pass threshold:** 0.9 (90% compliance)
- **Diminishing returns:** Stop if < 2% improvement for 2 consecutive iterations

## Loop Algorithm

```
for iteration in 1..max_iterations:
    1. Run drift-check (build -> human walkthrough -> screenshot/log capture -> analyze)
    2. Persist evidence: screenshots, tap timeline, logs, network/API errors if visible, and report data
    3. If all screens pass -> EXIT: PASS
    4. Run drift-fix on fixable discrepancies
    5. Use bundled design skills for visual critique and anti-slop review before accepting fixes
    6. Rebuild (xcodebuild)
    7. If build fails -> attempt compile error fixes -> rebuild
    8. Re-capture all screens and rerun the walkthrough where coverage changed
    9. Run regression guard:
       - Compare ALL screens against iteration N-1
       - If net score decreased -> git revert -> EXIT: CONFLICT
       - If specific screen regressed -> note it
    10. Check exit conditions
    11. Continue to next iteration
```

## Bundled Skills

Use local bundled skills inside `${CLAUDE_PLUGIN_ROOT}/skills/`, not just globally installed copies:

- `human-app-walkthrough` for screen-aware simulator exploration and evidence capture.
- `ios-companion-accelerator` for fast iOS build/run/test loops.
- `project-design-profile` to preserve durable design context.
- `refero-first-ui-build` and `refero-design` for reference-backed visual decisions.
- `impeccable` and `design-taste-frontend` for product UI craft.
- `anti-slop-design-review` before marking an iteration acceptable.

## Exit Conditions
- **PASS**: All screens score >= threshold
- **STOP**: Max iterations reached
- **DIMINISHING**: < 2% gain for 2 consecutive iterations
- **ACCEPTABLE**: Only cosmetic issues remain
- **CONFLICT**: Regression guard reverted 2 consecutive iterations

## State Management
Each iteration writes to: `drift-reports/loop-{timestamp}/iteration-{N}/`
