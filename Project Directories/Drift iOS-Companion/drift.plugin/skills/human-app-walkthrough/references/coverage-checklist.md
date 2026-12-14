# Coverage Checklist

Use this checklist for broad app walkthroughs. Keep the active report focused on the app's real features; do not mechanically include irrelevant rows.

## App Entry

- App loads without fatal runtime errors.
- Initial route or first screen is clear.
- Global navigation is visible or intentionally hidden.
- Authentication state is clear.
- Empty, loading, and error states are reachable or intentionally unavailable.

## Navigation

- Header/nav/sidebar links route correctly.
- Back/forward browser behavior or native back behavior is sane.
- Tabs and segmented controls preserve or reset state intentionally.
- Deep links load the correct state when applicable.
- Current location or selected section is visually clear.

## Buttons And Controls

- Primary, secondary, icon, and destructive buttons respond.
- Disabled buttons are visibly disabled and do not submit.
- Menus, popovers, drawers, accordions, and modals open and close.
- Escape, outside click, close button, and back behavior are checked for overlays.
- Tooltips or labels exist for icon-only controls when needed.

## Forms

- Required field validation appears at the right time.
- Invalid formats produce useful errors.
- Valid submissions show success, navigation, or persisted state.
- Inputs preserve values during expected navigation.
- Selects, checkboxes, radio groups, toggles, sliders, date pickers, and file inputs work.
- Keyboard focus order is usable for important forms.

## Data Workflows

- Create, edit, save, cancel, delete, duplicate, import, export, upload, and download paths are tested when present.
- Search, filter, sort, pagination, and refresh produce expected data changes.
- Optimistic updates reconcile with final server state.
- Error responses do not leave stale success UI.

## Visual And Responsive

- Text does not overlap or clip in common desktop and mobile widths.
- Sticky headers/footers do not block controls.
- Modals fit within viewport and scroll internally when needed.
- Active, hover, selected, loading, empty, and error states are visually distinct.
- Important controls are reachable without precision clicking.

## Safety

- Do not perform irreversible production actions without explicit approval.
- Use test fixtures and safe input data.
- Record blocked paths instead of bypassing permissions or payment walls.
