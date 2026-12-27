# Contributing to FastMac

Thanks for helping. Bug reports, ideas, docs fixes and pull requests are all welcome.

Anyone can contribute: fork the repository, make your change on a branch, and open a pull
request. Automated checks run on every pull request, and a maintainer reviews it before
merging. For larger changes, open an issue first so we can agree on the approach.

Be kind and constructive in issues and reviews. Harassment or personal attacks aren't welcome.

## Build and run

You need macOS 14 or later and Xcode 16 (or a Swift 6 toolchain). There are no other
dependencies.

```bash
git clone https://github.com/<you>/fastmac.git
cd fastmac
swift build -c release            # compile
scripts/bundle.sh                 # build/FastMac.app, signed ad hoc
open build/FastMac.app
```

The bundled app is what you want for anything involving the menu bar, permissions or
windows. For quick iteration, the bare binary runs the same checks headlessly:

```bash
BIN="$(swift build -c release --show-bin-path)/FastMac"
"$BIN" --checkall
```

> **Testing tip:** always test the real `FastMac.app`. Don't make renamed copies with a
> different bundle identifier — each one becomes a separate entry in macOS privacy settings.
> Ad-hoc builds can lose a Full Disk Access grant after a rebuild; re-enable it in
> System Settings if a check needs it.

## Run the checks

Every pull request must keep these green. CI runs them on macOS.

```bash
"$BIN" --checkall                         # every feature
"$BIN" --navigation-check                 # every page, in a real window
"$BIN" --render-check /tmp/fastmac-pages
"$BIN" --quick-actions-render-check /tmp/fastmac-popup
"$BIN" --menu-check /tmp/fastmac-menu
```

Render checks write PNGs you can open to review a UI change in light and dark mode. They
use fixture data only — no real apps, files or processes. `ImageRenderer` can't draw native
AppKit-backed controls (bordered buttons, pickers); those appear as yellow placeholders, so
prefer the design-system button styles in new UI.

Feature areas also have their own flags, such as `--clean-check`, `--ledger-check` and `--perf-check`; see `Sources/FastMac/main.swift`.

## Project layout

```
Sources/FastMac/       the app (SwiftUI + AppKit) and the fastmac command
  *SelfCheck.swift     headless checks for each feature
  Places.swift         the six places in the sidebar, and their tabs
  Cleaner.swift        what may be deleted for good, and the proof it needs
  Analysis.swift       Safety.canDelete, the gate for what a person picks
  Precious.swift       what may only go to the Trash, never be deleted right away
  Remover.swift        the one place that removes things
  Ledger.swift         memory by project, and idle servers
  Command.swift        fastmac status, clean and servers
  DesignSystem.swift   spacing, type, colour, motion and shared components
Fixtures/              helper programs used by native checks
scripts/bundle.sh      builds, icons, signs and packages FastMac.app
cli/                   how to link the fastmac command, and mactidy
docs/                  app guide, releasing and README screenshots
```

## House rules

These keep FastMac trustworthy. Pull requests that break them won't be merged.

1. **Every removal goes through one of two gates.** What FastMac offers by itself goes through
   `Cleaner`, which accepts only what a rule recognises. What a person picks goes through
   `AppStore.askToDelete`, which asks `Safety.canDelete` whether it may go at all and
   `Remover.whyOnlyTrash` whether only to the Trash. Never remove files directly.
2. **Deleting for good needs proof.** A new `Cleaner` rule says why nothing needs the file, looks
   again right before deleting, and comes with checks for the cases where it must refuse. When in
   doubt, list it under *Worth checking* instead.
3. **Act on exactly what the user confirmed.** Files are checked by identity (disk, inode, real
   path), processes by PID, start time and path. Admin commands show the exact command first.
4. **No telemetry and no internet.** The only network requests are to `127.0.0.1`.
5. **No third-party runtime dependencies.** Apple frameworks only.
6. **Say only what the measurements support.** Copy shouldn't promise speed-ups, freed memory
   or reclaimed space the app can't guarantee. Unknown readings stay "unavailable", not zero.
7. **Ask for permissions only when a feature needs them**, and keep features working without.

## Code style

- Match the surrounding code: naming, comment density and idiom. Comments explain *why*.
- UI uses the design system: `DS.Space`, `DS.Radius`, `DS.Palette`, the `Font.ds*` styles,
  `DSButtonStyle` and `DSCardButtonStyle`. Don't add literal sizes or colours.
- New behaviour gets a check in the matching `*SelfCheck.swift`, registered in `main.swift`
  and included in `--checkall`.
- Keep pull requests focused on one change. Include before/after render images for UI changes.

## Updating README screenshots

```bash
"$BIN" --readme-screenshots /tmp/fastmac-shots
```

This renders Retina images from fixture data. Crop the empty space below the content and copy the
ones you need into `docs/screenshots/`.

## Releases (maintainers)

1. Update `CHANGELOG.md` and the default `FASTMAC_VERSION` in `scripts/bundle.sh`.
2. Tag the commit: `git tag v3.0.0 && git push origin v3.0.0`.
3. The release workflow builds `FastMac-3.0.0.zip`, publishes its SHA-256 and creates the
   GitHub release. With the signing secrets configured it also signs with Developer ID and
   notarizes the app; see [docs/releasing.md](docs/releasing.md).

## License

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE).
