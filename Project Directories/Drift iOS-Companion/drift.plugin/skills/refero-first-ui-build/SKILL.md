---
name: refero-first-ui-build
description: Mandatory reference-first workflow for substantial UI, UX, app screen, dashboard, landing page, product page, onboarding, pricing, settings, editor, or redesign work. Use before implementing visual interfaces. Requires a design brief, Refero or real-reference research, pattern extraction, a chosen direction, implementation, and anti-slop review.
---

# Refero-First UI Build

Use this skill before substantial interface work. It exists to stop designs from starting with model defaults.

## Trigger

Use when the user asks to:

- Design, redesign, improve, polish, or build a screen, page, app, dashboard, editor, pricing page, onboarding flow, settings page, or marketing page.
- Make something feel premium, modern, intuitive, clean, beautiful, world-class, less AI, less generic, or more professional.
- Implement a Figma or screenshot design where reference interpretation matters.

Skip only for tiny UI fixes where research would be disproportionate, such as changing a button label or fixing a one-line spacing bug.

## Phase 0: Brief

Produce or infer a short design brief:

```text
I am designing [surface] for [audience] so they can [primary job].
It should feel [tone].
Main objection or friction: [objection].
What they should remember: [hook].
Constraints: [tech, brand, content, existing design system].
```

Ask at most one short question if a missing answer would materially change the design.

## Phase 1: Research

Use Refero MCP when available. If unavailable, use Figma, a supplied URL, browser research, screenshots, or another concrete visual source and say what replaced Refero.

Minimum useful Refero pass:

- 3 to 6 search queries across screen type, component, style, platform, and known product names.
- Inspect enough results to identify patterns.
- Deep-read 5 to 10 promising screens or flows when tool access allows.
- Include similar screens for strong examples when available.

Search by literal UI facts:

- Good: `pricing table`, `editor sidebar`, `settings preferences`, `dashboard filters`, `mobile onboarding`, `timeline editor`, `analytics overview`.
- Weak: `beautiful SaaS`, `modern interface`, `user friendly`.

## Phase 2: Extract Patterns

Write a compact synthesis before implementation:

- `Reference set`: products/screens/flows consulted.
- `Useful patterns`: hierarchy, density, navigation, content structure, controls, states, copy, motion, color, typography.
- `Rejected patterns`: common defaults that would harm this product.
- `Direction`: the specific design approach for this product.

Do not copy a reference. Use references to make better decisions.

## Phase 3: Implement

Implementation rules:

- Apps and tools should open into the real workflow, not a marketing hero.
- Use domain-specific data, controls, and states.
- Match the existing codebase and design system before inventing new primitives.
- Prefer stable dimensions for toolbars, cards, boards, grids, timelines, preview panes, and icon buttons.
- Use icons for common tool actions when the project has an icon library.
- Avoid text that explains the UI inside the UI. The UI should be self-evident.

## Phase 4: Verify

Run an appropriate verification pass:

- Type check, lint, tests, or build.
- Browser/simulator preview.
- Desktop and mobile visual checks.
- Console/runtime errors.
- Interaction smoke test for the main workflow.

Then run `anti-slop-design-review` before final handoff.

## Handoff

Final response should include:

- References used.
- What changed.
- Verification run.
- Any remaining risk or blocked check.
