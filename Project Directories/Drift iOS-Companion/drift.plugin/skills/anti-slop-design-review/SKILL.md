---
name: anti-slop-design-review
description: Review UI, UX, landing page, dashboard, editor, and product-page work for generic AI output before calling it done. Use after creating or modifying visual interfaces, especially when the user asks for better taste, less AI slop, stronger design, or a redesign. Checks references, hierarchy, density, typography, layout originality, states, responsiveness, and visual verification.
---

# Anti-Slop Design Review

Use this as a final quality gate after substantial design or frontend work. The goal is not to make the interface louder. The goal is to make it specific, useful, grounded, and visually intentional.

## Inputs

Gather these before reviewing:

- The user request and the intended audience.
- The changed UI files.
- Any reference products, Refero screens, Figma nodes, screenshots, or URLs used.
- The current screenshot or live preview if available.
- The verification path: browser, simulator, Storybook, screenshot, or static render.

If no references were used for a substantial design task, mark that as a defect unless the user explicitly requested original exploration without references.

## Review Checklist

### Product Specificity

- The first screen clearly matches the product, audience, and job to be done.
- Copy names real objects, workflows, outcomes, or domain terms. It does not rely on vague phrases like "unlock your potential", "streamline your workflow", or "supercharge everything".
- The interface has a memorable point of view that belongs to this product, not a generic SaaS template.

### Layout

- No default AI layout unless justified: huge centered hero, oversized headline, three feature cards, purple gradient, floating orbs, fake dashboard mockup.
- Apps, dashboards, editors, CRMs, finance tools, internal tools, and operational products start with the actual usable workflow, not a marketing hero.
- Page sections are not stacked cards inside cards. Repeated cards are used only for repeated items.
- The layout supports scanning, comparison, and repeated use where relevant.

### Typography

- Type scale matches the surface. Hero-sized type is reserved for true heroes.
- Text fits its containers on mobile and desktop.
- Letter spacing is not negative.
- Fonts and weights are intentional, not just default Inter/system everywhere unless the project design system requires it.

### Color And Texture

- Palette is not a one-note purple/blue gradient, beige/tan wash, slate-only dashboard, or generic dark-mode glassmorphism.
- Accent colors have jobs: selection, warning, progress, brand emphasis, categorization, or action.
- Decorative effects do not obscure content or substitute for product specificity.

### Workflow And States

- Primary actions are visible and natural.
- Expected controls exist for the domain: filters, tabs, segmented controls, menus, toggles, sliders, steppers, swatches, icon buttons, undo/redo, save/export, or timeline controls when appropriate.
- Loading, empty, error, disabled, selected, hover, and active states are handled where user-visible.
- Interactions do not cause layout jumps.

### Responsive And Visual Verification

- Check at least one desktop and one mobile viewport when feasible.
- Look for overlap, clipping, inaccessible tap targets, horizontal scroll, and awkward line breaks.
- Check browser console or runtime logs when available.
- For canvas, video, simulator, or 3D work, verify pixels are nonblank and framed correctly.

## Output Format

Return one of:

- `Pass`: No meaningful design defects found.
- `Pass With Notes`: Minor issues remain, but the work is acceptable.
- `Needs Revision`: Specific issues should be fixed before handoff.

Include:

- `References used`: concrete screens, products, URLs, Figma nodes, or local files.
- `Main risks`: concise bullets with file paths or screenshot references when possible.
- `Required fixes`: only the changes that materially improve the result.
- `Verification`: commands, screenshots, or checks run.

Do not bury defects under praise. Lead with the highest-impact problems.
