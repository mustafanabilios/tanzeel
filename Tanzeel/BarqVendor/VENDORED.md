# Barq inside Tanzeel

These files come from https://github.com/mustafanabilios/Barq and are written by `scripts/sync_barq.sh`.
Don't edit them here: the next sync replaces the whole folder. Tanzeel's own Barq code (My Files card,
tour, Pro gate, the bridge) is in `Tanzeel/BarqIntegration` and is never touched by a sync.

- Commit: `76ba902cc92de86a8cf01104ed79a9d11456a11a`
- Commit date: 2026-12-25

To bring in a newer Barq: `scripts/sync_barq.sh` (or `scripts/sync_barq.sh <branch, tag or commit>`),
then build and run the `Barq interop` workflow.

## What the sync changes in Barq's files (all in `scripts/barq/port.py`)

- `App/BarqApp.swift`: `@main BarqApp` and `AppDelegate` removed; the root screen takes its `Flow` from
  Tanzeel; files opened from other apps go to Tanzeel; help and privacy links are Tanzeel's.
- Barq's own first pages (`UI/OnboardingView.swift`) stay out: Tanzeel has its three-page tour. The lightning
  plays the first time Barq is opened after Tanzeel starts, never on the way to sending a picked file.
- The tip that names another way of sending is left out.
- The connection log isn't behind a long press: it is part of Tanzeel's Settings › Share diagnostics.
- After picking, Barq waits for the picker to go, not for everything that covers Tanzeel (Barq itself does).
- Renamed because Tanzeel has the same names: `RootView` → `BarqRootView`, `SettingsView` → `BarqSettingsView`, `AppSettings` → `BarqSettings`, `SpeedMeter` → `BarqSpeedMeter`, `ProgressRing` → `BarqProgressRing`. A file whose name Tanzeel also uses gets the
  prefix `Barq` (`BarqAppSettings.swift`).
- Settings keys start with `barq.`; the history file is `barq-history.json`.
- Received photos and videos go to files (My Files › Received) unless the person turns on saving to Photos.
- "See the files" and "Open received files" open My Files at the Received folder.
- The cleanup never touches `Documents/Inbox`, and no empty Received folder is made at the start.
- The Wi-Fi monitor can be stopped, so nothing runs while Barq is closed.
- The home header has two more buttons: close, and the tour again.
- On the iPad the two big buttons stand side by side (`BarqTiles`) and the camera's picture turns with the screen.
- `String(localized:)` became `BarqL10n.text`, which follows the language chosen inside Tanzeel.
- Four compiler warnings fixed (`@unchecked Sendable` on two lock-guarded classes, the picked photo's
  name, the screen height). Nothing changes in what they do.
- `Resources/index.html`: the link to Barq for Android is removed; Indonesian added.
- Barq's strings are written to `Tanzeel/<language>.lproj/Localizable.strings` (Indonesian comes from
  `scripts/barq/id.strings`).
- Not copied: the asset catalog, the privacy manifest, `Config`, `android`, `docs`, `store`, `interop`.

Unchanged on purpose, so Tanzeel talks to Barq on iPhone and Android: `_barq._tcp`, protocol version 2,
port 47810, `WireProtocol.swift` and the `barq://l?…` code.
