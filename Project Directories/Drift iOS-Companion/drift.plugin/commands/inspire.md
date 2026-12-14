---
description: Pull design inspiration from Refero, 21st.dev, and Figma tokens into SwiftUI
---

# /drift-inspire — Design Inspiration from Real Products

Pull design inspiration from Refero (real app screenshots), 21st.dev (production components), and your Figma tokens to upgrade a screen's visual design.

## Usage

```
/drift-inspire [ScreenName] [--style moody|minimal|vibrant] [--reference app_name]
```

## What It Does

1. **Reads** the target SwiftUI view (or asks which screen to work on)
2. **Loads bundled design guidance** (`project-design-profile`, `impeccable`, `design-taste-frontend`)
3. **Searches Refero** for how top apps design the same screen type
4. **Gets component patterns** from 21st.dev Magic for specific UI elements
5. **Fetches your Figma tokens** (if Figma MCP is connected) for brand consistency
6. **Synthesizes** the best patterns into SwiftUI code using your design system
7. **Runs anti-slop review** before accepting the change
8. **Validates** the result with a drift-check pass

## Examples

```
/drift-inspire SettingsView
/drift-inspire OnboardingView --style moody
/drift-inspire LoginView --reference linear
/drift-inspire                    # Asks which screen to work on
```

## Required MCPs

- **Refero MCP** — for real-world screen references (required)
- **Figma MCP** — for your design tokens (optional, recommended)
- **21st.dev Magic** — for component inspiration (optional)

## Skill Reference

See `skills/drift-inspire/SKILL.md` for the full workflow and pattern reference. The plugin also bundles `skills/impeccable`, `skills/refero-first-ui-build`, `skills/refero-design`, `skills/design-taste-frontend`, `skills/project-design-profile`, and `skills/anti-slop-design-review`; use those as first-class local references rather than assuming the user's machine already has them installed.
