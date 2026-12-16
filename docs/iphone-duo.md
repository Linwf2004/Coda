# iPhone Duo adaptation

Based on the public Coda 0.1.7 source. The 0.1.8-beta1 IPA was built with
the iOS 26.2 SDK, so on iPhone Duo its inner display only gets the
compatibility window. This fork builds with Xcode 27.1 / iOS 27.1 SDK
(`.github/workflows/duo-build.yml`, `xcode-27` runner), which is what
unlocks edge-to-edge layout on the inner display.

Layout rules:

- Wide window = iPad, or a regular-width + regular-height window. That
  covers the Duo inner display (669x951 portrait, 951x669 landscape)
  without catching a regular iPhone in landscape (compact height).
- Wide windows use the existing iPad presentation (`MainWindow` wide
  chrome, wide page layout, split Now Playing). The Duo outer display
  (466x678) and inner Split View panes are compact width and keep the
  phone tab presentation, so opening and closing the device swaps
  presentations while playback and account state carry over.
- The compact-window width threshold (760pt) no longer applies to
  regular/regular windows, so the inner display in portrait (669pt)
  still gets wide chrome instead of the compact bottom bar.
- Now Playing on the inner display in landscape uses the split
  cover/controls + lyrics layout. Lyrics get a leading gutter that
  clears the center fold, widened by the active division reserved
  region (`GeometryProxy.reservedRegions(kind: .division)`, iOS 27.1+)
  when the device is partly folded.

Not yet verified on a real iPhone Duo: vertical system bars on the
outer display and inner landscape, tabletop/book poses, and the
open/close presentation swap.
