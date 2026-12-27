## What does this change?

<!-- One or two sentences. Link the issue it addresses, if any. -->

## How was it checked?

- [ ] `--checkall`, `--navigation-check` and `--render-check` pass locally
- [ ] UI changes: before/after render images attached (light and dark)
- [ ] New behaviour has a check in the matching `*SelfCheck.swift`

## House rules

- [ ] Any removal goes through `Cleaner` or `AppStore.askToDelete`, and a new `Cleaner` rule has checks for when it must refuse
- [ ] No new network requests, telemetry or third-party dependencies
- [ ] Copy says only what the measurements support
