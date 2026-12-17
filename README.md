# OpenSoundLink

<img src="OpenSoundLink/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="128" height="128" alt="">

[![Build macOS app](https://github.com/MadhurKalia/OpenSoundLink/actions/workflows/build.yml/badge.svg)](https://github.com/MadhurKalia/OpenSoundLink/actions/workflows/build.yml)

A free, open-source companion for wireless headphones on macOS 13 or later. No account and no cloud: it talks to your headphones over Bluetooth, and to GitHub only to check for updates.

It supports Sony headphones and earbuds today: WH-1000XM3–XM6, WF-1000XM4/XM5, WF-C500/C510/C700N, LinkBuds, WH-CH520/CH720N and similar models.

**Other brands: early support, untested on real earbuds.** OnePlus, OPPO and realme earbuds (OnePlus Buds 4, Nord Buds 3 Pro, Buds Z2, Enco X, realme Buds Air8 / Air8 Pro, Air7 / Air7 Pro, Air6 / Air6 Pro, Air 5 / Air 5 Pro, N1 / N1 Pro, T500 / T500 Pro, T310, T300, T200 / T200x / T200 Lite, T110, T100, Wireless 3 / 5 ANC / 6 / 6 ANC, Clip and others in the same table, with low latency mode where owners confirmed it and touch controls where QuickBuds' model list has them), Nothing and CMF earbuds (Ear (1), Ear (2), Ear (stick), Ear (a), Ear (open), Ear (3), CMF Buds Pro 2), Anker Soundcore (Life Q30, Life Tune, Space Q45, Space A40, Liberty 4 NC, Life P3, Life Note 3), Samsung Galaxy Buds (Buds+, Buds Live, Buds Pro, Buds2, Buds2 Pro, Buds FE, Buds4 Pro), Bose (QuietComfort 35 and 35 II, Noise Cancelling Headphones 700, QuietComfort 45, QuietComfort Headphones, QC Ultra Headphones, QC Ultra Earbuds (2nd Gen), QC Earbuds and Earbuds II), Xiaomi / Redmi earbuds (Redmi Buds 5 Pro, Buds 8 Pro, Buds 6 Play, Buds 6 Active) and Huawei / Honor (FreeBuds 3, 4i, 5i, 6i, 7, Pro, Pro 2, Pro 3, Pro 4, Pro 5, SE, SE 2, SE 4 ANC, Studio, FreeClip, FreeClip 2, FreeLace Pro and Pro 2, Honor Earbuds 2 / 2 SE / 2 Lite and S2, with their touch gestures, low latency and auto-pause where OpenFreebuds has them) are recognised and get battery, noise control, EQ presets and wearing status where their model is known; other models of those brands get battery only. Nobody has tried them on real earbuds yet, so reports are welcome. [docs/multi-brand.md](docs/multi-brand.md) has the research and the design.

## Features

- **Menu bar:** a popover like the AirPods controls in Control Center: the battery of each earbud and the case, sound mode (Noise Cancelling, Ambient Sound, Off), ambient level, EQ preset, DSEE, Speak-to-Chat, a Now Playing row (previous, play/pause, next and the headphone volume, for headsets that report playback), button controls and the paired devices. The icon hides while no headphones are connected (you can turn that off in Settings).
- **Main window:** laid out like System Settings, with your headphones at the top of the sidebar, their batteries, and every setting your headset reports:
  - **My Device:** batteries, sound mode (with an Adaptive pill on headsets that have automatic ambient sound), play/pause, track and volume controls, how the headphones are worn
  - **Sound:** listening mode (Background Music, Cinema), EQ presets, a band editor with Clear Bass, DSEE, connection priority (sound quality or stable connection), NC Optimizer, sound pressure
  - **Voice:** Speak-to-Chat and voice guidance
  - **Controls:** what each earbud's button does, which modes the sound-mode button steps through, wearing detection, automatic power off
  - **Connections:** the devices the headset is paired with (connect, disconnect, choose which one plays audio), keep audio on this Mac, pairing mode
  - **Activity:** a live log of the Bluetooth traffic, to attach to bug reports
- **Scenes:** save the current sound settings under a name (sound mode and ambient level, EQ preset or your own band levels, DSEE, Speak-to-Chat) and switch between scenes in one click, on the Scenes page or from the menu bar popover. A scene keeps only what your headset reports, and applying it to other headphones skips what they lack. A scene's summary names the EQ preset as the headphones it was saved from call it.
- **Scene rules:** apply a scene automatically when headphones connect (any, or a particular pair), when an app comes to the front (say, a voice scene for Zoom; when you switch away it goes back to the settings from before, keeps them, or applies another scene, as you choose), or at a time of day on chosen weekdays. A change you make yourself wins until the next rule fires. Rules show no banner.
- **Connected banner:** when the headset connects, a banner shows its battery and sound mode, then fades out after 3 s.
- **⌥⌘A** cycles the sound modes from any app, **⌃⌥⌘S** the saved scenes.
- **URL scheme** for Raycast, Alfred or Shortcuts' Open URL: `opensoundlink://scene/<name>` (or `scene/next`), `opensoundlink://mode/noise-cancelling` (`ambient`, `off`, `next`), `opensoundlink://ambient/<1-20>`. Anything else is ignored.
- **Shortcuts actions:** Apply Scene, Set Sound Mode and Get Battery Levels. They run in the background; Shortcuts starts the app if it isn't running.
- **Updates:** checks GitHub for a new release about once a day and installs it in place (you can turn that off).
- Controls appear only when the headset reports them, so you don't see options your model lacks.

## Install

1. Download `OpenSoundLink-<version>.dmg` from the [latest release](https://github.com/MadhurKalia/OpenSoundLink/releases/latest) and open it.
2. Drag **OpenSoundLink** onto the **Applications** shortcut next to it, then eject the disk image.
3. Open OpenSoundLink from Applications. The app is ad-hoc signed, not notarized, so macOS blocks the first launch: allow it under **System Settings → Privacy & Security → Open Anyway**. macOS then asks for Bluetooth access.

If you open the app from the disk image or Downloads instead, it offers to move itself to Applications (and relaunch from there), since only from there can it update itself. Tick **Don't ask again** to keep it where it is.

Each release also has `OpenSoundLink-<version>.zip`: the same app. Copies from 1.0.0 to 1.2.x update only from it, and newer copies fall back to it, so it keeps being published until a later release retires it. Unzip it and move the app to Applications if you prefer that. Every download has a `.sha256` next to it.

There's no Homebrew cask yet. For the newest unreleased build, open the latest successful run of [Build macOS app](https://github.com/MadhurKalia/OpenSoundLink/actions/workflows/build.yml) and download `OpenSoundLink-app` (you need to be signed in to GitHub): it holds the app as a zip and as the same disk image a release publishes. Or build it yourself (below).

## Updates

About once a day the app asks GitHub for the latest release: an anonymous request to `api.github.com` whose User-Agent is just the app's name and version. Apart from downloading an update, that's its only network traffic. When a newer version is out, **Settings → Updates** (and the menu bar popover) offer it: the app downloads the disk image, checks it against the release's SHA-256, mounts it read-only out of sight, copies the app out and detaches it, makes sure it's the same app (bundle identifier), newer and intact (code signature), replaces itself and relaunches. If anything about the disk image fails, it does the same with the release's zip instead (since 1.3.0; older copies use only the zip). A release with neither offers **Download…**, which opens its page in your browser. Turn off **Check for updates automatically** to stop the daily check; **Check Now** still works. If the app can't replace itself (it was opened from Downloads, or its folder isn't writable), it selects the new version in Finder for you to move into place. Because releases are ad-hoc signed, macOS may ask for Bluetooth access again after an update.

## Build from source

```bash
brew install xcodegen
xcodegen generate          # creates OpenSoundLink.xcodeproj from project.yml
open OpenSoundLink.xcodeproj
```

Choose your signing team under *Signing & Capabilities*, then Run. The app isn't sandboxed (IOBluetooth RFCOMM requires that), so it's distributed outside the Mac App Store.

## Tests

The protocol cores have no Bluetooth dependency and build as a standalone Swift package (`HeadsetCore`). For Sony it covers framing, byte-stuffing, checksum, the stream parser, the ACK state machine, command payloads, reply decoding, `SonyDeviceSession` (handshake, queued commands, ANC layout learning, batteries, reconnects), scenes (what a scene saves and sends, and how scenes are stored), and scene automation (rule storage, matching, schedules, what each trigger applies and when a manual change wins, the URL scheme). Session tests run against `FakeSonyHeadset`, a simulated headset that speaks the protocol. `Tests/HeadsetCoreTests` does the same for the OPPO, Nothing, Soundcore, Bose, Samsung, Xiaomi and Huawei drivers (`FakeOPPOBuds`, `FakeNothingBuds`, `FakeSoundcoreBuds`, `FakeBoseHeadset`, `FakeGalaxyBuds`, `FakeXiaomiBuds`, `FakeHuaweiBuds`), brand detection and scenes on other brands:

```bash
swift test                 # macOS or Linux, no Xcode needed
```

The updater's logic (version ordering, release JSON, asset and checksum selection, disk image before zip, scheduling) is tested the same way, in `Tests/UpdateCoreTests`. Its disk image code (`UpdatePackage.swift`: mount, copy, check the signature, detach) runs against a real image when `OSL_TEST_DMG` names one, as CI does with the image each build makes: `OSL_TEST_DMG=OpenSoundLink.dmg OSL_TEST_BUNDLE_ID=<bundle id> OSL_TEST_VERSION=<version> swift test --filter DiskImageInstallTests`; otherwise it's skipped. In Xcode, all of these run as the `OpenSoundLinkTests` target (⌘U).

## Releasing

First add `packaging/release-notes/<version>.md` saying what's new: the in-app updater shows its first 400 characters. Then push a version tag (`git tag v1.2.0 && git push origin v1.2.0`) or run the **Release** workflow with a version (tick **dry_run** to only build and package). It runs the tests, builds a universal app with that version and publishes `OpenSoundLink-<version>.dmg` (what people and, since 1.3.0, the in-app updater download; its window, background and checks come from `packaging/dmg/make_dmg.sh`, which every build also runs, then installs from with the updater's code) and `OpenSoundLink-<version>.zip` (what copies before 1.3.0 update from, and the updater's fallback; keep publishing it until a release retires it), each with a `.sha256`, with those notes, GitHub's generated list of changes and install steps. A version with a suffix (`1.3.0-beta.1`) becomes a pre-release, which the updater skips. To keep the Homebrew cask current, create a `homebrew-tap` repository under the same owner and add a `HOMEBREW_TAP_TOKEN` secret (a fine-grained token with *Contents: read and write* on that repository); without it, that step is skipped. Keep the bundle identifier the same from release to release: the updater won't install an app with a different one.

## Layout

```
OpenSoundLink/
├── App/          OpenSoundLinkApp.swift (@main), AppDelegate.swift (status item, popover, HUD panel),
│                 MainWindowController.swift
├── Automation/   SceneAutomation.swift (scene rules and their decisions; Foundation-only), AutomationURL.swift
│                 (URL scheme; Foundation-only), AutomationController.swift (runs them), SceneRulesSection.swift,
│                 ShortcutsActions.swift (App Intents)
├── Bluetooth/    HeadsetController.swift (the app's API to the headset), HeadsetDiscovery.swift (which device,
│                 which brand), RFCOMMTransport.swift (IOBluetooth channel and reconnects)
├── Brands/       protocol drivers, Foundation-only: Common/ (brand-neutral model, HeadsetDriver, detection),
│                 Sony/ (SonyDeviceSession.swift, SonyProtocolEngine.swift, SonyCommandDefinitions.swift…),
│                 OPPO/ (OPPO / OnePlus / realme), Nothing/ (Nothing / CMF), Soundcore/ (Anker Soundcore),
│                 Bose/ (BMAP), Samsung/ (Galaxy Buds), Xiaomi/ (Xiaomi / Redmi), Huawei/ (Huawei / Honor)
├── Models/       HeadsetState.swift
├── Scenes/       SoundScene.swift (what a scene saves and sends, storage; Foundation-only), SceneStore.swift
├── UI/           MenuBarPopoverView.swift, ConnectionHUDView.swift, Components.swift (shared views),
│                 HeadsetControls.swift (controls for other brands), VisualEffectBlur.swift, MainWindow/
├── Updates/      UpdateController.swift (check, download, verify, install), UpdatesSettingsSection.swift,
│                 UpdateVersion.swift (versions, release JSON, checksums, dmg-then-zip; Foundation-only),
│                 UpdatePackage.swift (mount the dmg or unzip, copy, check the signature; Foundation + Security),
│                 ApplicationMover.swift ("Move to Applications"), InstallLocation.swift (its decisions)
└── Utilities/    AudioRoutingMonitor.swift (CoreAudio), HotkeyManager.swift (Carbon), DiagnosticLog.swift,
                  AppInfo.swift
Tests/OpenSoundLinkTests/   Sony protocol, session, scene and automation tests, FakeSonyHeadset (TestSupport.swift)
Tests/HeadsetCoreTests/     OPPO, Nothing, Soundcore, Bose, Samsung, Xiaomi and Huawei drivers, brand detection, scenes on other brands
Tests/UpdateCoreTests/      updater logic tests; DiskImageInstallTests runs on a real dmg and zip (OSL_TEST_DMG, OSL_TEST_ZIP)
packaging/dmg/              make_dmg.sh builds and checks the disk image (dmgbuild); make_background.py draws its window's background
packaging/homebrew/         cask template; render_cask.sh fills it in (Release workflow; every build lints it)
packaging/icon/             make_icon.py draws the app icon (Pillow) into Assets.xcassets
packaging/release-notes/    <version>.md: the hand-written start of each release's notes
Tools/PopoverPreview/       render.sh draws the menu bar popover for made-up headsets into PNGs (every build uploads them)
```

## How the connection works

1. `IOBluetoothDevice.register(forConnectNotifications:)` reports a connected device. It counts as a Sony headset if its SDP records include an MDR service UUID (v2 `956C7B26-…` is tried before v1 `96CC203E-…`). Model names are a fallback for devices with no cached SDP records. Another brand's driver starts only when its own control service or its brand name identifies the device and the device is an audio device; a Sony headset always comes first.
2. The app opens the RFCOMM channel for that service (one open at a time, 12 s timeout), waits 350 ms for the headset to settle, then sends Init (`00 00`). The reply's payload length gives the protocol version (4 bytes = v1, 8 bytes = v2). If no reply arrives within 2.5 s, the version is taken from the SDP UUID.
3. Status queries follow: battery, sound mode, DSEE, Speak-to-Chat, EQ, and the lists of settings the headset supports. For ANC on v2, the app asks with both sub-commands (`0x15` and `0x17`) and learns the headset's payload layout from its reply.
4. **The channel stays open** while the headset is connected, and the battery is re-read every 60 s. If the channel drops while the headset is still connected, the app reconnects on its own after 1, 2, 4, 8, 15 and 30 s; opening the menu or the window retries at once. A change made meanwhile waits in a queue (one per kind, newest wins) and is sent after the new handshake.
5. The "Connected" banner appears once per connection, after the handshake, when the battery and sound mode are known.

## Model differences

- **Noise cancelling:** looked up by model name (`SoundControlSupport.forModel`). The WF-C510 has Ambient Sound only: the Noise Cancelling option is hidden and ⌥⌘A toggles Ambient ↔ Off. The WF-C500 and WH-CH520 have neither, so the sound-mode controls are hidden. Ambient-only models use their own ANC sub-commands (`0x22` with level, `0x21` on/off), and an unlisted model that answers on one of them is switched to ambient-only automatically.
- **Button controls and multipoint:** probed, not looked up. A control or the device list appears only if the headset answers the query.
- **Adaptive ambient sound, NC Optimizer, listening modes, playback and volume, sound pressure, wearing status:** asked for only when the headset lists the function, and shown once it answers. Headsets with noise adaptation (WH-1000XM6 class) get an **Adaptive** sound-mode pill; Background Music and Cinema are switched on only after the headset says they're available (switching on a disabled mode can restart a WH-1000XM6).
- **Earbud batteries:** flagship earbuds answer the L/R query `22 09`, budget ones (WF-C500/C510/C700N) only `22 01`. v2 earbuds are asked with both. Over-ear vs earbuds is guessed from the name, then settled by which battery replies arrive.
- **DSEE, Speak-to-Chat, EQ:** a control is hidden if the headset doesn't answer its query within 4 s.
- To report a misbehaving model: **Settings → Diagnostics → Copy**, or **Activity → Copy Report**, copies the connection details and a packet trace.

## Protocol notes

The byte layouts were checked against two open-source implementations of Sony's protocol: Gadgetbridge's Sony headphones support and Plutoberth/SonyHeadphonesClient. The project's first spec had these parts wrong; the code implements the verified layouts:

| Item | First spec | Implemented (verified) |
|---|---|---|
| Escape bytes | `3D 1C / 3D 1D / 3D 1E` | `3D 2C / 3D 2D / 3D 2E` (escaped byte = byte & `0xEF`) |
| Command data type | `0x00` (v1), `0x0C` (v2) | `0x0C` for both. The device may also send `0x0E` |
| ACK sequence | echo device's sequence | `1 − receivedSequence`. When the device ACKs, its sequence becomes our next one |
| ANC v1 | 7 bytes `68 02 01 02 01 00 00` | 8 bytes `68 02 <00\|11> <wind> <mode> 01 <voice> <level>` |
| ANC v2 | same as v1 | `68 <15\|17> 01 <on> <ambient> [<wind>] <voice> <level>`, layout learned from the reply |
| Battery v2 | `10 00` / `10 01` | `22 00` (single), `22 09` (L/R), `22 0A` (case). v1 keeps `10 xx` |
| DSEE | `E8 01 <on>` | v1 `E8 02 00 <on>`, v2 `E8 01 <on>` |
| Speak-to-Chat | `F8 04 <on> 00` (on v1, `F8 04` is **auto power-off**) | v1 `F8 05 01 <on>`, v2 `F8 0C <on ? 00 : 01> 01` |

These commands came from the same sources, plus mos9527/SonyHeadphonesClient (libmdr) for ambient-only sound control, multipoint, adaptive ambient sound, listening modes, playback, sound pressure and wearing status (its protocol definitions and packet captures):

| Function | Bytes |
|---|---|
| EQ preset | `58 <01 v1 / 00 v2> <preset> 00` |
| Ambient-only sound control (v2) | get `66 22`/`66 21`; set `68 <22\|21> 01 <on> <voice> <level \| on>` |
| Earbud button functions | v1 `F8 06 02 <L> <R>`, v2 `F8 03 02 <L> <R>`; get `F6 06`/`F6 03`. Off `FF`, sound mode `00` (`35` on wind-noise models), playback `20`, volume `10` |
| Sound-mode button cycle (v2) | `FC 03 01 <00\|35> 01 00 <1 NC/Amb/Off, 2 NC/Amb, 3 NC/Off, 4 Amb/Off>`; get `FA 03` |
| Touch panel (v1) | `D8 D2 01 <on>`; get `D6 D2` |
| Paired devices (frame type `0E`) | get `36 <00\|02>`; reply `37`/notify `39`: `kind, count, {MAC×17 ASCII, connected, [CoD×3 if kind 02], nameLen, name}…, playbackDevice` |
| Connect / disconnect / forget | `3C <kind> <01\|00\|02> <MAC×17>`; result notify `3D <kind> <action> <result> <MAC>` |
| Play audio from device | `3C 01 <MAC×17>`; result notify `3D 01 <result> <MAC>` |
| Adaptive ambient sound (v2, function `6D`) | get `66 19`; set `68 19 01 <on> <ambient> <voice> <level> <auto 00\|01> <sensitivity 0 std, 1 high, 2 low>` (9 bytes) |
| NC Optimizer (v1, function `81`) | start / cancel `84 01 00 <01\|00>`; phase `82 01` → `83`/notify `85 01 <x> <phase>`; result `86 01` → `87`/`89 01 <01> <fit> <01> <atm × 10>` |
| Playback (function `A1`) | status `A2 01` → `A3`/`A5 01 <x> <1 play, 2 pause>`; keys `A4 01 00 <07 play, 01 pause, 02 next, 03 previous>` |
| Volume 0–30 (function `A1`) | v1 get `A6 01 20`, set `A8 01 20 <vol>`; v2 get `A6 20`, set `A8 20 <vol>` |
| Listening mode (v2, functions `E6` + `E4`/`EB`, `E5`) | Background Music `E8 <03\|09> <00 on\|01 off> <room 0–2>`, Cinema `E8 04 <00\|01>`; get `E6 <type>`; can it be on now: `E2 <type>` → `E3 <type> <00 yes\|01 no>` |
| Sound pressure (v2, frame type `0E`, functions `50`–`53`) | `5A <0–3>` → `5B <type> <dB, FF none> <reason>` |
| Wearing status (v2, frame type `0E`) | `F2 00` → `F3`/notify `F5 00 <0 worn, 2 left out, 3 right out, 4 off>` |

These layouts are reverse-engineered by those projects. The app is tested on a WF-C510; other models follow the same sources but haven't all been tried, and the v2 Speak-to-Chat flag inversion is marked uncertain upstream. If a model misbehaves, check `SonyCommandDefinitions.swift` first.

## Credits

- [Open Sound Connect](https://github.com/clever-mechanisms/open-sound-connect): the feature set, and how to keep the connection reliable on macOS
- [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge): Sony protocol research
- [SonyHeadphonesClient](https://github.com/Plutoberth/SonyHeadphonesClient) (Plutoberth): protocol reference
- [OpenSCQ30](https://github.com/Oppzippy/OpenSCQ30) (Oppzippy, GPL-3.0): the Soundcore protocol core is ported from it, and its recorded state packets are the core's test data
- [SonyHeadphonesClient / libmdr](https://github.com/mos9527/SonyHeadphonesClient) (mos9527): ambient-only sound control, multipoint, adaptive ambient sound, listening modes, playback, sound pressure, wearing status, and packet captures used in the tests
- [QuickBuds](https://github.com/spizganed/QuickBuds) (GPL-3.0): the OPPO / OnePlus / realme protocol, its captured frames and the model list (the realme noise-control, EQ and low latency entries and every model's touch controls come from its `models.json`; the gesture bytes from its `GestureConfig.kt`)
- [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge): OPPO and Nothing protocol research
- Nothing / CMF: EarA, something-x, nada, BudsLink and ear (web); [docs/multi-brand.md](docs/multi-brand.md) section 1b lists what each gave
- Bose: [based-connect](https://github.com/Denton-L/based-connect) (Denton-L, GPL-3.0), [bose-rfcomm](https://github.com/kaledcorona/bose-rfcomm) (Kaled Corona-Romero, MIT / CC BY 4.0), [bosectl](https://github.com/aaronsb/bosectl) (Aaron Bockelie, MIT) and [BoseBar](https://github.com/mschoenbein/bosebar) (Markus Schönbein, MIT): the BMAP protocol, its model table and how macOS reaches it; [docs/multi-brand.md](docs/multi-brand.md) section 1e lists what each gave
- [GalaxyBudsClient](https://github.com/timschneeb/GalaxyBudsClient) (Tim Schneeberger, GPL-3.0): the Samsung Galaxy Buds core is ported from it, and its captured status frames are the core's test data; BudsLink, QuickBuds' notes and Gadgetbridge cross-checked it ([docs/multi-brand.md](docs/multi-brand.md) section 1d)
- Xiaomi / Redmi: [redmi-buds-linux](https://github.com/creeperkafasi/redmi-buds-linux) (Deniz Tunç, MIT): the protocol and the authentication recovered from the vendor app, its recorded challenge/response pairs and test vectors; [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge)'s Redmi Buds 5 Pro support; [redmibuds-app](https://github.com/clsasa1/redmibuds-app)'s Redmi Buds 8 Pro captures ([docs/multi-brand.md](docs/multi-brand.md) section 1f)
- [OpenFreebuds](https://github.com/melianmiko/OpenFreebuds) (MelianMiko and contributors, GPL-3.0): the Huawei / Honor driver is ported from it (framing, CRC, each feature's handler and each model's handler list), and the device dumps in its tests are the driver's test data ([docs/multi-brand.md](docs/multi-brand.md) section 1g)

Apart from the Soundcore core (ported from OpenSCQ30), the Samsung core (ported from GalaxyBudsClient) and the Huawei driver (ported from OpenFreebuds), all GPL-3.0 like this app, no code was copied; the byte layouts were re-implemented from these projects' documentation and captures.

## License

[GPL-3.0](LICENSE).
