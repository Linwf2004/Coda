# iOS 15 / TrollStore build

The `ios15` branch lowers the deployment target to iOS 15.0 so Coda can be
installed with TrollStore on iOS 15.x (developed against 15.2.1). CI
(`.github/workflows/ios15-build.yml`) builds an unsigned package with the
iOS 27.1 SDK, verifies `MinimumOSVersion` is 15.0, and publishes
`Coda-iOS-0.1.7-ios15.tipa` to the `ios15-latest` release. Install it with
TrollStore; it is not signed for normal sideloading tools.

Based on the public 0.1.7 source plus the iPhone Duo layout work; it does
not include the unpublished 0.1.8-beta1 changes.

## What changes on iOS 15

Behavior on iOS 16+ is unchanged. On iOS 15:

- Navigation uses `NavigationView` with a programmatic link chain instead
  of `NavigationStack`; push/pop and open-destination routing behave the
  same, transitions are the iOS 15 style.
- No Liquid Glass (that needs iOS 26 anyway); floating chrome uses the
  legacy glass fallback already used on iOS 16-25.
- Sheets are full height (no presentation detents or drag indicator).
- Scroll views do not dismiss the keyboard interactively, and list/form
  backgrounds keep the system look (no `scrollContentBackground`).
- Toolbar background/color-scheme customization is skipped; bars keep the
  system appearance.
- `ViewThatFits` rows stack vertically instead of picking the horizontal
  arrangement when it fits.
- Share uses the system activity sheet instead of `ShareLink`.
- Playlist action bars use a plain `HStack` instead of the custom
  `Layout`; ruby lyric text is measured with a geometry reader instead of
  a `Layout`.
- `Duration`/`ContinuousClock` timing uses module-local equivalents with
  the same semantics for the operations the app uses.
- The listening-report trend chart draws plain bars instead of Swift
  Charts; the comment field is single-line instead of growing to 4 lines.
- Rendered artwork (card shadows, mix clouds, share card, cover-flow
  snapshots) is drawn through a hosting controller instead of
  `ImageRenderer`; the library stack icon's note is not cut out.
- Geometry tracking uses a background geometry reader instead of
  `onGeometryChange`; grouped form style, toolbar role/visibility, menu
  order and split-view style customization are skipped.

## Verification

Xcode 27 has no iOS 15 simulator, so CI only proves it compiles and the
package declares iOS 15.0. Runtime behavior on 15.2.1 needs on-device testing via TrollStore.

<!-- retrigger: run #11 xcode-27 runner not acquired -->
<!-- retrigger 2: runner not acquired -->
<!-- retrigger 3: runner not acquired -->
<!-- retrigger 4: runner not acquired -->
<!-- retrigger 5: runner not acquired -->
<!-- retrigger 6: runner not acquired -->
