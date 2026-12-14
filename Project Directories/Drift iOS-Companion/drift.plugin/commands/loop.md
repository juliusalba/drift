---
description: Full autonomous QA loop until pixel-perfect
---
Run the complete Drift loop: build -> human walkthrough -> capture screenshots/logs -> analyze -> fix visual issues -> rebuild -> re-check -> repeat.

Options (passed as args or asked interactively):
- Max iterations (default: 5)
- Severity threshold (default: skip cosmetic-only issues)
- Target screens (default: all)
- Walkthrough step budget (default: 40)
- Evidence capture (default: screenshots + simulator/app logs + report data)

Use the bundled `human-app-walkthrough` skill for the exploration phase and the bundled design skills (`impeccable`, `design-taste-frontend`, `refero-first-ui-build`, `refero-design`, `project-design-profile`, `anti-slop-design-review`) for the critique/fix phase. The loop should prove what it tested with screenshots, tap steps, logs, and report artifacts before claiming coverage.

For iOS apps, start the evidence loop with:

```bash
python3 ${CLAUDE_PLUGIN_ROOT}/skills/human-app-walkthrough/scripts/ios_walkthrough.py \
  --repo "$PWD" \
  --build-install \
  --record-video
```

Then continue interacting through the operator UI or simulator tooling until the reachable app surface is covered.
