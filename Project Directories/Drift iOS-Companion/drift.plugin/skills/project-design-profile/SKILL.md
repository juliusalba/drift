---
name: project-design-profile
description: Create or update a project-level DESIGN.md plus optional AGENTS.md/CLAUDE.md pointers so future sessions inherit the product's design taste. Use when starting a new project, after a design direction is chosen, when a project keeps drifting into generic UI, or when the user asks for persistent customization and preferences.
---

# Project Design Profile

Create durable project taste so each new session does not rediscover the same preferences.

## Goal

Produce a concise `DESIGN.md` in the project root, then link it from local agent instructions when appropriate. This file should describe how the product should look and behave, not generic design theory.

## Discovery

Read first:

- Existing `AGENTS.md`, `CLAUDE.md`, `.clauderules`, `README`, and docs.
- Package manifest and UI framework setup.
- Design system files: Tailwind config, CSS variables, theme files, component library, icon library, typography imports.
- Key screens or app routes.
- Recent screenshots, Figma links, Refero research, or reference URLs if present.

If the product has no clear design direction, run `refero-first-ui-build` research before finalizing the profile.

## DESIGN.md Template

```md
# Design Profile

## Product

- Audience:
- Primary workflows:
- What users should feel:
- What users should remember:

## Design Principles

- Principle 1:
- Principle 2:
- Principle 3:

## Reference Set

- Reference:
  - Why it matters:
  - What to borrow:
  - What not to copy:

## Visual Direction

- Layout density:
- Navigation:
- Typography:
- Color:
- Iconography:
- Motion:
- Imagery/media:

## UI Rules

- Prefer:
- Avoid:
- Required states:
- Responsive rules:

## Component Notes

- Buttons:
- Forms:
- Cards/tables/lists:
- Modals/drawers:
- Dashboards/editors:

## Verification

- Run:
- Visual checks:
- Known hazards:
```

## Agent Wiring

If the repo has `AGENTS.md` or `CLAUDE.md`, add a short pointer:

```md
- For product UI work, read `DESIGN.md` before designing or editing visual surfaces.
```

If neither exists and the repo has enough complexity, create a minimal `AGENTS.md`:

```md
# AGENTS.md

- For product UI work, read `DESIGN.md` before designing or editing visual surfaces.
- Follow existing setup, test, lint, and build commands from `README.md` or `package.json`.
```

## Quality Bar

Keep `DESIGN.md` short enough to be read every session. Prefer specific product rules over broad taste adjectives.

Bad:

- "Make it modern and clean."

Good:

- "This is an operations dashboard. Avoid hero sections. Default to dense tables, persistent filters, compact tabs, and clear empty/loading/error states."
