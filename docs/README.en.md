<p align="center"><img src="icon.png" width="112" alt="Classic iLand icon with a cat napping under a palm tree"></p>

# iLand

[简体中文](../README.md) · [Contributing](../CONTRIBUTING.md) · [MITNC-1.1](../LICENSE)

A Swift and AppKit companion for the top edge of your Mac display. It wraps around the notch and also works on external displays and Macs without a notch.

- Hold **⌘** and drag a third-party menu bar icon into the panel. Click it to open its menu or popover. Hold **⌘** and drag it back to remove it.
- Hover over the artwork to control playback, browse lyrics or switch audio outputs. Available controls depend on the media app.
- Pick a pixel cat, move it to either side or hide it. The cat nods to music and follows Douyin playback.

<p align="center"><img src="pets.png" width="282" alt="Almond Toffee smiling, Strawberry Mochi wearing headphones, and Blueberry Pudding holding a phone"></p>

## Build

Run on Apple silicon with macOS 14 or later. Building requires the full Xcode installation, Swift 6 and a recent macOS SDK. Tested with Xcode 27.3. The first build downloads and verifies a pinned copy of the media adapter.

```sh
git clone https://github.com/adslrfsw/iLand.git
cd iLand
./scripts/package.command
open "dist/iLand Community.app"
```

The app uses an ad hoc signature. No developer account is required. You can move the app to Applications before first launch. After rebuilding, macOS may ask you to grant permissions again.

The images above show the classic iLand artwork. Community builds have their own app icon, cat colors, bundle ID, preferences and menu bar records. Pull and rebuild to update. Quit any other version before launching because both manage the same menu bar.

iLand follows your Mac’s preferred languages by default. Choose Simplified Chinese or English in **Settings → General → Language** to override it.

## Permissions and limitations

Accessibility enables dragging and menu interaction. Most playback features and the cat work without it. Screen Recording is optional on macOS 27 and provides local menu icon snapshots. The app does not record audio.

The experimental spacer on macOS 14, 15 and 26 can change icon order. On macOS 27 the app uses a private system interface that can change between OS releases. Some items can only be added as shortcuts. On multiple displays, start the drag on the display that hosts the panel.

## Tests

Run `./Tests/run.command --quick` for local checks or `./Tests/run.command --compat` for additional deployment target checks on macOS 14, 15, 26 and 27. Runtime tests execute on the host. [Menu Lab](../Tests/MenuLab/README.md) provides opt-in interaction tests.

## License

The code and community artwork in this repository are available under the [MIT + No Capture License (MITNC-1.1)](../LICENSE). The license permits use, modification, commercial use and redistribution, subject to the exclusions in Section 2. When redistributing, keep the copyright notice, full license, SPDX identifier and attribution information required by Section 1.

The build fetches [MediaRemoteAdapter 0.9.1](https://github.com/ungive/mediaremote-adapter/tree/v0.9.1). Its BSD-3-Clause notice ships with the app.
