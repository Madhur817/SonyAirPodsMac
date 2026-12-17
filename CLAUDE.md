# CLAUDE.md — OpenSoundLink (open-source headphone companion; Sony MDR protocol today)

## Role & Objective
Act as a Senior macOS Systems & SwiftUI Engineer. Build and maintain OpenSoundLink: a free (GPL-3.0), lightweight, native macOS menu-bar companion for wireless headphones that replicates the seamless UX of Apple's AirPods on macOS. It supports Sony headphones and earbuds today (WH-1000XM3/XM4/XM5/XM6, WF-1000XM4/XM5, WF-C500/C510/C700N, LinkBuds, WH-CH520/CH720N). The name is deliberately neither Sony- nor Mac-specific: other brands and platforms may follow.

**Other brands: wired in, untested on hardware.** `docs/multi-brand.md` has the research, the brand-neutral design and how phase 2 was done. `OpenSoundLink/Brands/` holds `Common/` (the brand-neutral model, `HeadsetDriver`, `HeadsetBrandDetector`), `Sony/` (the MDR core; `SonyDeviceSession` is a `HeadsetDriver`), `OPPO/` (OPPO / OnePlus / realme), `Nothing/` (Nothing / CMF), `Soundcore/` (Anker Soundcore, ported from OpenSCQ30), `Bose/` (BMAP over SPP), `Samsung/` (Galaxy Buds, ported from GalaxyBudsClient), `Xiaomi/` (Xiaomi / Redmi, the MIWEAR protocol on RFCOMM `FD2D`) and `Huawei/` (Huawei / Honor, ported from OpenFreebuds; SPP, detected by name). The app starts a driver only for a device the detector names (Sony first; other brands need an audio device class; plain SPP is never evidence). Sony must not regress: its bytes, timing, views and stored scenes stay as they are. Keep `Brands/` Foundation-only, keep its type names prefixed (`Headset…`, `Sony…`, `OPPO…`, `Nothing…`, `Soundcore…`, `Bose…`, `Samsung…`, `Xiaomi…`, `Huawei…`; the app target compiles it into the same module), and never guess a model's noise-control bits.

## 1. Product & UX Requirements
- **Menu bar app** (`LSUIElement = true`): `NSStatusBar` + an `NSPopover` in the style of the AirPods controls in Control Center: device header with battery rings (L/R/Case), sound-mode pills, ambient level, EQ, DSEE, Speak-to-Chat (other brands: their noise control, EQ and sound settings), a Now Playing card (previous / play-pause / next, volume if reported; only while the headset reports playback state, shared views `PlaybackTransportButtons` and `HeadsetVolumeSlider` with My Device), a Scenes card once scenes exist, button controls, paired devices, then Settings… and Quit. The icon hides while no headphones are connected (setting, on by default).
- **Main window** (`MainWindowController`, opened from the popover's Settings…, ⌘, or by reopening the app), laid out like System Settings: the device at the top of the sidebar (like the Apple Account row; selecting it shows My Device), then Scenes, Sound, Voice, Controls, Connections, Settings, Activity, About with coloured icon tiles. Pages are grouped `Form`s with standard controls; the page title sits in the title bar. My Device shows a small, static device glyph (SF Symbol, no Sony artwork) with the batteries. The app becomes `.regular` (Dock, ⌘-Tab) only while the window is open. Show a control only when the headset reported that setting.
- **Scenes:** named sets of sound settings (sound mode with ambient level and Focus on Voice, EQ preset with the band levels of an editable preset, DSEE, Speak-to-Chat; on other brands the noise mode and level, the EQ preset and the driver's sound and voice extras), kept as a JSON array in UserDefaults (`savedScenes`). A Sony scene's JSON keeps its original keys exactly (older versions read it); other brands add `noiseMode`, `noiseLevel`, `extras` and `equalizerPresetName` (the preset's name on that brand, so the summary doesn't use Sony's names; scenes saved before it take the connected headset's name, or "Equalizer"). A scene saves only what the headset reports. Applying one sends what the current headset has (support not reported yet counts as present, as elsewhere in the UI) through the session, so it queues while the channel reconnects, and skips the rest. Edited on the Scenes page; the popover only shows buttons that apply them, and only while a headset is connected.
- **Scene rules** (Scenes page, Automation section; JSON array in UserDefaults under `sceneRules`): apply a scene when headphones connect (any, or one by address; a specific rule wins over "any"), when an app is frontmost (by bundle ID; when it leaves: restore the settings captured before it (default), keep them, or apply another scene; moving between two rule apps restores what was there before the first), or at a time on chosen weekdays (a time missed by more than 10 min, e.g. asleep, is skipped). A manual change (the headset leaving the last automatic settings, or a shortcut/URL/Shortcuts command) and any other rule firing cancel the pending restore: the newer settings win until the next trigger. Our own app coming to the front (popover, window) is ignored. Automatic changes show no HUD. Decisions live in `SceneAutomationEngine` (Foundation-only, tested); `AutomationController` feeds it and applies through `HeadsetController.applyScene`.
- **Driving the app from outside:** ⌃⌥⌘S cycles the saved scenes (HUD with the scene name, not over the open popover). URL scheme = lowercased product name (`$(PRODUCT_NAME:lower)` in Info.plist): `scene/<name|id|next>`, `mode/<noise-cancelling|ambient|off|next>`, `ambient/<1-20>` (switches to Ambient Sound at that level); parsed by `AutomationCommand` (Foundation-only), anything else ignored. App Intents (`ShortcutsActions.swift`): Apply Scene (`SceneEntity`), Set Sound Mode, Get Battery Levels; they run in the app via `AutomationController.shared` and wait up to 6 s for a headset.
- **Native look:** system accent colour and standard controls, no custom colour theme or 3D model. `NSVisualEffectView` (`.popover` / `.hudWindow`), SF Symbols (`headphones` / `earbuds`).
- **Floating connection HUD:** a borderless, non-activating `NSPanel` at the top-right of the active screen, showing the device name and glyph, a battery ring with %, and the sound mode. It dismisses itself after 3.0 s.
- **Global shortcuts:** ⌥⌘A cycles Noise Cancelling → Ambient Sound → Off and briefly shows the HUD; ⌃⌥⌘S cycles the saved scenes.
- **Local first:** no accounts, no analytics; the headset is reached over Bluetooth Classic RFCOMM only. The one network use is the updater: an anonymous GET of the latest GitHub release about once a day (can be turned off), plus downloading an update. Never add other network calls.

## 2. Tech Stack
- macOS 13.0+, SwiftUI, AppKit, IOBluetooth, CoreAudio, Carbon (hotkeys), App Intents (Shortcuts). Swift 5 language mode.
- The Xcode project is generated from `project.yml` (XcodeGen). Never commit the `.xcodeproj`.
- `Info.plist`: `LSUIElement = YES`, `NSBluetoothAlwaysUsageDescription`, `CFBundleURLTypes` (the URL scheme).
- Entitlements: `com.apple.security.app-sandbox = false` (IOBluetooth RFCOMM needs it). Links IOBluetooth, CoreAudio, Carbon, AppIntents.
- `Package.swift` builds only the Foundation-only parts so `swift test` works without Xcode (and on Linux): `HeadsetCore` (all of `Brands/`, plus the scene logic `Scenes/SoundScene.swift` and `Automation/SceneAutomation.swift`, `Automation/AutomationURL.swift`; tests in `Tests/OpenSoundLinkTests` (Sony, scenes, automation) and `Tests/HeadsetCoreTests` (other brands, detection, brand-neutral scenes)) and the updater logic `UpdateCore` (`UpdateVersion.swift`, `InstallLocation.swift`, and `UpdatePackage.swift`, which may also import Security). Keep those files free of AppKit/IOBluetooth/Combine imports. `HeadsetCore`'s path is the whole `OpenSoundLink/` folder: add new top-level items there to its `exclude` list, or SwiftPM warns about unhandled files. Put new protocol behaviour in the driver and test it with its fake (`FakeSonyHeadset`, `FakeOPPOBuds`, `FakeHuaweiBuds`, …).

## 3. Architecture
```text
OpenSoundLink/
├── App/          OpenSoundLinkApp.swift, AppDelegate.swift (status item, popover, ConnectionHUDController),
│                 MainWindowController.swift
├── Automation/   SceneAutomation.swift (rules, storage, SceneAutomationEngine; Foundation-only), AutomationURL.swift
│                 (URL scheme parsing; Foundation-only), AutomationController.swift (@MainActor: watches apps,
│                 clock, headset; shortcut/URL/intent commands), SceneRulesSection.swift, ShortcutsActions.swift
├── Bluetooth/    HeadsetController.swift (the app's API to the headset; starts the brand's driver, mirrors it into
│                 HeadsetState), HeadsetDiscovery.swift (connect notifications, brand detection),
│                 RFCOMMTransport.swift (IOBluetooth channel, reconnect series; section 4.6)
├── Brands/       Foundation-only drivers: Common/ (HeadsetDriver.swift: snapshot, extras, driver/transport protocols,
│                 HeadsetBrandDetector), Sony/ (SonyDeviceSession.swift: all MDR protocol logic, +HeadsetDriver,
│                 SonyHeadsetSnapshot.swift, SonyProtocolEngine.swift, SonyCommandDefinitions.swift), OPPO/, Nothing/,
│                 Soundcore/, Bose/, Samsung/, Xiaomi/, Huawei/
├── Models/       HeadsetState.swift (ObservableObject; main thread only; Sony fields plus the brand-neutral snapshot)
├── Scenes/       SoundScene.swift (model, what a scene saves and sends, JSON storage; Foundation-only),
│                 SceneStore.swift (ObservableObject; main thread only)
├── UI/           MenuBarPopoverView.swift, ConnectionHUDView.swift, Components.swift (shared views),
│                 HeadsetControls.swift (brand-neutral controls for other brands), VisualEffectBlur.swift,
│                 MainWindow/ (MainWindowView, MyDevicePage, ScenesPage, SettingsPages)
├── Updates/      UpdateController.swift (@MainActor: check, download, verify, install, relaunch),
│                 UpdateVersion.swift (Foundation-only logic), UpdatePackage.swift (mount/unzip, ditto, signature
│                 check; Foundation + Security), UpdatesSettingsSection.swift,
│                 ApplicationMover.swift ("Move to Applications"), InstallLocation.swift (its Foundation-only decisions)
└── Utilities/    AudioRoutingMonitor.swift, HotkeyManager.swift, DiagnosticLog.swift, AppInfo.swift
Tests/OpenSoundLinkTests/   Sony protocol, session, snapshot, scene and automation tests against FakeSonyHeadset (shared by Xcode target and SwiftPM)
Tests/HeadsetCoreTests/     OPPO, Nothing, Soundcore, Bose, Samsung, Xiaomi and Huawei drivers, brand detection, scenes on other brands
Tests/UpdateCoreTests/      updater logic tests; DiskImageInstallTests runs UpdatePackage on a real dmg and zip when OSL_TEST_DMG / OSL_TEST_ZIP are set
packaging/dmg/              make_dmg.sh (builds and checks the disk image with dmgbuild), dmg_settings.py (window layout),
                            check_dmg_layout.py, make_background.py (draws background.png and @2x)
packaging/homebrew/         cask template; render_cask.sh fills it in (Release workflow; build.yml lints it)
packaging/release-notes/    <version>.md: the hand-written start of each release's notes (section 6)
Tools/PopoverPreview/       render.sh compiles RenderPopover.swift with the app's sources and draws the popover for made-up headsets (build.yml uploads `popover-preview`)
packaging/icon/make_icon.py draws the app icon (plain shapes; no SF Symbols, which their licence bars from app icons) into OpenSoundLink/Assets.xcassets
```

## 4. Sony MDR Protocol (RFCOMM) — corrected and verified
> Section 4 of the original spec had wrong escape bytes, data types, ACK sequence rule and several payloads. What follows was verified against Gadgetbridge's Sony support and Plutoberth/SonyHeadphonesClient. Don't "fix" the code back to the old values. README.md lists each correction.

### 4.1 Service discovery
- SDP UUIDs: v2 `956C7B26-D49A-4BA8-B03F-B17D393CB6E2`, v1 `96CC203E-5068-46AD-B32D-E316F5E069BA`. Try v2 first, then v1.
- The real protocol version comes from the **Init reply length**: 4-byte payload = v1, 8-byte payload = v2.

### 4.2 Framing
`3E | type | seq | len (UInt32 BE) | payload | checksum | 3C`
- checksum = sum of type..payload (unescaped) `& 0xFF`.
- type: `0x01` ACK, `0x0C` command table 1 (most commands, v1 and v2), `0x0E` command table 2 (multipoint). The two tables reuse codes, so the decoder takes the frame type.

### 4.3 Escaping (everything between the markers, checksum included)
`3C → 3D 2C`, `3D → 3D 2D`, `3E → 3D 2E` (escaped = byte & `0xEF`; unescape = byte | `0x10`).

### 4.4 Transport
- Stop-and-wait: one command in flight. The device's ACK carries the sequence number for our next command. An ACK repeating our current sequence is stale; ignore it.
- ACK every incoming command frame right away with an empty `0x01` frame, sequence = `1 − received`.
- Retransmit after 1 s, at most 2 times, then drop the command.

### 4.5 Payloads
| Function | v1 | v2 |
|---|---|---|
| Init | `00 00` | `00 00` |
| Battery | `10 00` single / `10 01` L+R / `10 02` case; reply `11`, notify `13` | `22 00` / `22 09` L+R (flagship) / `22 01` L+R (WF-C500/C510/C700N) / `22 0A`; reply `23`, notify `25` |
| ANC get | `66 02` | `66 15` or `66 17` |
| ANC set | `68 02 <00 off \| 11 on> <00 \| 02 wind-variant> <mode: NC=01 (wind: 02), else 00> 01 <voice> <level or 00 for NC>` | `68 <15\|17> 01 <on> <ambient?01:00> [02 if wind byte] <voice> <level>` |
| ANC reply/notify | `67`/`69`, same layout, "on" reported as `01` | `67`/`69`, same layout |
| DSEE | `E8 02 00 <on>`; get `E6 02` | `E8 01 <on>`; get `E6 01` |
| Speak-to-Chat | `F8 05 01 <on>`; get `F6 05` | `F8 0C <on ? 00 : 01> 01`; get `F6 0C` |
| EQ preset | `58 01 <preset> 00`; get `56 01` | `58 00 <preset> 00`; get `56 00` |
| Ambient-only sound control | — | get `66 22` / `66 21`; set `68 <22\|21> 01 <on> <voice> <level \| on>` (6 bytes) |
| Earbud button functions | `F8 06 02 <L> <R>`; get `F6 06` | `F8 03 02 <L> <R>`; get `F6 03` |
| Sound-mode button cycle | — (FA–FD are Speak-to-Chat settings on v1) | `FC 03 01 <00\|35> 01 00 <cycle>`; get `FA 03` |
| Touch panel | `D8 D2 01 <on>`; get `D6 D2` | — |
| Adaptive ambient sound (function `6D`, not `6B`) | — | get `66 19`; set `68 19 01 <on> <ambient?01:00> <voice> <level> <auto 00\|01> <sensitivity 0 std/1 high/2 low>` (9 bytes) |
| NC Optimizer (function `81`) | start/cancel `84 01 00 <01\|00>`; get `82 01` → `83`/`85 01 <x> <phase 00/01/02/10/11>`; result `86 01` → `87`/`89 01 <01> <fit> <01> <atm×10>` | — (not in any client; left out) |
| Playback status / keys (function `A1`; v2 `A1`–`A4`) | `A2 01` → `A3`/`A5 01 <x> <1 play/2 pause>`; `A4 01 00 <07 play/01 pause/02 next/03 prev>` | same (reply has a 5th byte) |
| Volume 0–30 (same functions) | get `A6 01 20`, set `A8 01 20 <v>`; reply `A7`/`A9 01 20 <v>` | get `A6 20`, set `A8 20 <v>`; reply `A7`/`A9 20 <v>` |
| Listening mode (`E6` + `E4`→type `03` / `EB`→`09`, `E5`→`04`) | — | get `E6 <type>`; BGM `E8 <03\|09> <00 on\|01 off> <room 0-2>`, Cinema `E8 04 <00\|01>`; availability `E2 <type>` → `E3`/`E5 <type> <00 yes\|01 no> [09: errors]`. Check availability right before switching on (a disabled mode can reboot an XM6); others off first |
| Sound pressure (T2 functions `50`–`53`, type = code − `50`) | — | frame `0E`: `5A <type>` → `5B <type> <dB \| FF> <reason 0 not playing/1 call/2 not worn>` |
| Wearing status (T2 `F0`, or T1 `F6`/`F1`) | — | frame `0E`: `F2 00` → `F3`/`F5 00 <0 worn/2 L out/3 R out/4 off>` |

Button function codes: off `FF`, sound mode `00` (`35` on wind-noise models; reuse the code the headset reports), playback `20`, volume `10`.

### 4.5.1 Multipoint (command table 2, frame type `0x0E`, same on v1 and v2)
- Paired devices: get `36 <kind>` (kind `00` classic, `02` with Class of Device). Reply `37` / notify `39`: `[code, kind, count, {MAC 17 ASCII "AA:BB:…", connectedStatus, [CoD 3 bytes if kind 02], nameLen, name}×count, playbackDevice]`. Connected = status ≠ 0; playing = status == playbackDevice.
- Connect / disconnect / forget: `3C <kind> <01 | 00 | 02> <MAC>`; result `3D <kind> <action> <result> <MAC>` (result low nibble: 0 ok, 1 error, 2 in progress, 3 busy).
- Play audio from a device: `3C 01 <MAC>`; result `3D 01 <0 ok | 1 fail | 2 in call | 3 no A2DP | 4 voice assistant> <MAC>`.
- Button controls and multipoint are probed: nil in `SonyDeviceStatus` (hidden in the UI) until the headset answers.
- Adaptive ambient sound, NC Optimizer, listening modes, playback/volume, sound pressure and wearing status are asked for only when the function list has them (never probed), and stay nil until the headset answers. Sources: libmdr's protocol definitions and packet captures (all), Gadgetbridge (v1 optimizer, v1 volume).

Ambient level is 1…20. EQ preset codes are in `SonyEQPreset`. Models without noise cancelling (WF-C510 ambient-only; WF-C500, WH-CH520 neither) are listed in `SoundControlSupport.forModel`.

### 4.6 Connection policy (keep the channel open)
Modelled on Open Sound Connect, which works reliably on macOS:
- Keep the control channel open while the headset is baseband-connected. The session re-reads the battery every 60 s (`Timing.live.refreshInterval`), which also keeps the channel from idling.
- When the channel drops or fails to open while the headset is still connected, `RFCOMMTransport` reconnects on its own after 1, 2, 4, 8, 15, 30 s (every brand). A user action (`ensureControlChannel`: popover, window, hotkey) restarts the series immediately.
- Wait 350 ms after the channel opens before Init (`Timing.live.settleDelay`): some headsets ignore a frame sent at once, which costs a 1 s retransmit.
- One open at a time: IOBluetooth hands out one channel object per (device, channel ID). Open timeout 12 s; also poll `isOpen()` in case the completion callback is lost. A channel closed before it opened is a failed open.
- Write with `writeAsync` (buffers freed in `rfcommChannelWriteComplete` or on teardown), never `writeSync`, which can block the main thread.
- IOBluetooth may call delegates on its own queue: every callback hops to main (copy RFCOMM data bytes first).
- The "Connected" HUD fires once per baseband connection, only after the handshake with the battery and sound mode known (or `readyTimeout` after the handshake), never over the open popover.
- Only one copy of the app may run: a newly launched copy asks older ones to quit, so they don't fight over the channel.

`rfcommChannelClosed` keeps `isDeviceConnected` while `device.isConnected()`. Queued intents (one per kind, newest wins) are sent after the new handshake. A sound-mode change waits for the first ANC reply when the layout isn't known yet, with a 1.5 s fallback to the default layout.

## 5. Conventions
- The product name is set once, in `project.yml` (`PRODUCT_NAME`; also the target, scheme and bundle ID `io.github.madhurkalia.OpenSoundLink`). Swift code reads it via `AppInfo.name`, CI via `APP_NAME`; never hard-code it in UI strings. Types that implement Sony's protocol keep their `Sony` prefix. Earlier builds used `io.github.madhur817.OpenSoundLink` and `com.example.SonyAirPodsMac` (`AppInfo.legacyBundleIdentifiers`, newest first): their running copies are asked to quit and their settings are copied once, the newest winning.
- All state mutations run on the main thread; IOBluetooth callbacks hop there first.
- UI targets macOS 13: no `@Observable`, `onChange(of:initial:)`, `ContentUnavailableView` or `symbolEffect`.
- Command bytes live only in `SonyCommandDefinitions.swift`, with a unit test for each payload.
- Run `swift test` after any protocol change.

## 6. Releases & updates
- `.github/workflows/release.yml` runs on a pushed `v*` tag or "Run workflow" (`version`, `dry_run`). It builds with `MARKETING_VERSION` = the version and publishes `<APP_NAME>-<version>.dmg` (the app plus an `/Applications` shortcut, UDZO, HFS+) and `<APP_NAME>-<version>.zip`, each with a `.sha256` (names from `ReleaseAssetNaming`). The dmg is what people, the Homebrew cask and (since 1.3.0) the updater download; the zip is the updater's fallback. Keep publishing the zip until a later release retires it: copies before 1.3.0 update only from it. The release notes are `packaging/release-notes/<version>.md` (write one before each release), then GitHub's generated notes (only a "Full Changelog" link when no pull request was merged), then an `## Install` section, which the updater's summary skips; the workflow writes them to `dist/release-notes.md`, so a dry run shows them. The updater shows the first 400 characters of the notes as plain text, cut at a line break: put what updating users need first. Copies older than 1.1.0 don't skip the Install section, so keep the hand-written notes over 400 characters, ending with an item they can do without. A version with a suffix (`1.3.0-beta.1`) is a pre-release, which the updater skips. With a `HOMEBREW_TAP_TOKEN` secret it also writes `Casks/<app name, lowercased>.rb` to `<owner>/homebrew-tap` (rendered by `packaging/homebrew/render_cask.sh`; `build.yml` renders it from each build and runs `brew style` and `brew audit --strict` on it).
- The disk image comes from `packaging/dmg/make_dmg.sh`, which `release.yml` and `build.yml` both call, so every push builds and checks one (it's in the `<APP_NAME>-app` artifact). dmgbuild (pinned with hashes in `packaging/dmg/requirements.txt`) writes the window layout into the `.DS_Store` itself: a fixed window without toolbar or sidebar, the background picture, the two icons on its arrow. Never script Finder (AppleScript) for this: it's unreliable on CI runners. After building, the script mounts the image and checks the shortcut, signature, version and layout. The icon positions are in `dmg_settings.py`, which `make_background.py` reads: after changing them, rerun `make_background.py` (Pillow) and commit both PNGs. The background is a mid-tone because Finder draws the labels black in light mode and white in dark mode; the script checks that contrast.
- The updater reads the repository from the `UpdateGitHubRepository` Info.plist key. It tries `<APP_NAME>-<version>.dmg` first, then the zip (asset choice, `.sha256` lookup and order in `UpdateVersion.swift`): it verifies the SHA-256 before anything else, mounts the dmg read-only and hidden (`hdiutil attach -nobrowse -readonly -noautoopen -mountpoint`, 60 s timeout), copies the `.app` out with `ditto` and always detaches (`-force` as a fallback), or unzips; then it installs only an app with the same bundle ID, a newer version and an intact code signature. Any dmg failure is logged and the zip tried; only when both fail is the error shown. Asset URLs must be HTTPS. A newer release with neither offers Download…, which opens the release page. `UpdatePackage.swift` (Foundation + Security) does the mounting and checks; `build.yml` runs it on the dmg each build makes (`OSL_TEST_DMG`, `DiskImageInstallTests`), and that test must pass, not skip. Keep the bundle ID fixed from the first release on.
- Opened from outside `/Applications` (Downloads, the disk image, a translocated copy), the app offers once to move itself there (`ApplicationMover`, LetsMove-style; decisions in the Foundation-only `InstallLocation.swift`, tested in `UpdateCoreTests`). It runs first in `applicationDidFinishLaunching`, before other copies are asked to quit; it replaces an existing copy only if it has the same bundle ID and isn't newer, offers to open a newer one instead, strips quarantine from the moved copy, trashes the original (or ejects the disk image) and relaunches. "Don't ask again" is stored under `moveToApplicationsSuppressed`. No .pkg: unsigned, it would add an admin password prompt to the same Gatekeeper warning.
- Builds are ad-hoc signed (no Developer ID yet): macOS may ask for Bluetooth access again after an update.
- Never push a tag or publish a release without the user's go-ahead.
