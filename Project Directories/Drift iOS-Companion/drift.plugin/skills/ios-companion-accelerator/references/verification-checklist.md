# Verification Checklist

## Build And Runtime

- Project/workspace and scheme confirmed.
- Simulator/device target recorded.
- App builds without new relevant warnings.
- App launches to expected screen.
- First runtime logs checked.

## Feature Workflow

- Happy path tested.
- Empty state tested.
- Loading state observed.
- Error state tested or simulated.
- Retry/cancel/back behavior tested.
- Persistence or server round-trip verified.

## AI Features

- Safe prompt matrix used.
- Streaming/loading state tested.
- Cancel/retry/regenerate tested.
- API/model errors recorded.
- Output quality assessed against product job.
- No secrets or private data exposed on-device.

## Design

- Navigation/back behavior is clear.
- Text fits across target iPhone sizes.
- Tap targets are comfortable.
- Visual hierarchy supports the primary action.
- Disabled/loading/selected states are visible.
- Accessibility labels and Dynamic Type considered.
- Dark mode checked when relevant.

## Backend

- App uses existing service/gateway boundary.
- No direct client secrets.
- Network failures produce useful UI.
- Auth/entitlement boundary checked when relevant.

## Handoff

- Changed files listed.
- Commands/tools run listed.
- Walkthrough session path included.
- Open risks and next slice named.
