# SonyAirPodsMac

A menu-bar-only macOS 13+ companion for Sony headphones (WH-1000XM3–XM6, WF-1000XM4/XM5, WF-C510/C700N, LinkBuds, WH-CH720N) with an AirPods-style experience:

- Menu bar popover with Noise Cancelling / Ambient / Off pills, ambient level and Focus on Voice, EQ preset, DSEE Extreme and Speak-to-Chat
- Button controls: what each earbud's button does, which modes the sound-mode button cycles through, touch panel on/off (shown only on models that report them)
- Multipoint: lists the phones and computers the headset is paired with, and lets you connect, disconnect or switch which one plays audio (models with multipoint)
- Floating HUD banner when the headset connects (battery ring, %, sound mode) that dismisses itself after 3 s
- **⌥⌘A** cycles Noise Cancelling → Ambient → Off and shows the HUD
- Fully local: Bluetooth Classic RFCOMM only, no network, no accounts

## Install & updates

**Homebrew:**

```bash
brew install --cask madhur817/tap/opensoundlink
```

**By hand:** download `OpenSoundLink-<version>.zip` from [Releases](https://github.com/Madhur817/OpenSoundLink/releases), unzip it and move `OpenSoundLink.app` to `/Applications`. Releases are ad-hoc signed, not notarized, so macOS blocks the first launch: click *Open Anyway* in *System Settings → Privacy & Security*, or run `xattr -dr com.apple.quarantine /Applications/OpenSoundLink.app`. The Homebrew cask does this for you.

**Updates:** about once a day the app asks GitHub for the latest release. It's an anonymous request to `api.github.com` whose User-Agent is just the app's name and version, and apart from downloading an update it's the app's only network traffic. When a newer version is out, the Updates section in Settings shows its notes and *Install & Relaunch*: the app downloads the zip, checks it against the release's `.sha256`, makes sure it's the same app (bundle identifier), newer and intact (code signature), replaces itself and relaunches. Turn off *Check for updates automatically* to stop the daily check; *Check Now* still works. If the app can't replace itself (it was opened from Downloads without being moved, or its folder isn't writable), it selects the new version in Finder for you to move into place. Because releases are ad-hoc signed, macOS may ask for Bluetooth access again after an update. Nothing shows up until at least one release has been published.

**Releasing:** push a version tag (`git tag v1.2.0 && git push origin v1.2.0`) or run the *Release* workflow with a version. It runs the tests, builds a universal app with that version and publishes `OpenSoundLink-<version>.zip` and its `.sha256` with generated release notes. A version with a suffix (`1.3.0-beta.1`) becomes a pre-release, which the updater skips. To keep the Homebrew cask current, create a `homebrew-tap` repository under the same owner and add a `HOMEBREW_TAP_TOKEN` secret (a fine-grained token with *Contents: read and write* on that repository); without the secret, that step is skipped. Keep the bundle identifier the same from release to release: the updater won't install an app with a different one.

## Build & run

```bash
brew install xcodegen
xcodegen generate          # creates SonyAirPodsMac.xcodeproj from project.yml
open SonyAirPodsMac.xcodeproj
```

Choose your signing team under *Signing & Capabilities*, then Run. The app is not sandboxed (IOBluetooth RFCOMM requires that), so it's distributed outside the Mac App Store, e.g. Developer ID + notarization.

On first launch, macOS asks for Bluetooth permission (`NSBluetoothAlwaysUsageDescription`).

## Tests

The protocol core has no Bluetooth dependency and builds as a standalone Swift package. It covers framing, byte-stuffing, checksum, the stream parser, the ACK state machine, command payloads, reply decoding, and `SonyDeviceSession` (handshake, queued commands, ANC layout learning, batteries). Session tests run against `FakeSonyHeadset`, a simulated headset that speaks the protocol:

```bash
swift test                 # macOS or Linux, no Xcode needed
```

In Xcode, the same tests run as the `SonyAirPodsMacTests` target (⌘U).

## Layout

```
SonyAirPodsMac/
├── App/          SonyAirPodsMacApp.swift (@main), AppDelegate.swift (status item, popover, HUD panel)
├── Bluetooth/    SonyBluetoothManager.swift (IOBluetooth adapter), SonyDeviceSession.swift (protocol logic),
│                 SonyProtocolEngine.swift, SonyCommandDefinitions.swift
├── Models/       SonyHeadphoneState.swift
├── UI/           MenuBarPopoverView.swift, ConnectionHUDView.swift, VisualEffectBlur.swift
└── Utilities/    AudioRoutingMonitor.swift (CoreAudio), HotkeyManager.swift (Carbon)
Tests/SonyAirPodsMacTests/   protocol + session tests, FakeSonyHeadset (TestSupport.swift)
```

## How the connection works

1. `IOBluetoothDevice.register(forConnectNotifications:)` reports a connected device. It counts as a Sony headset if its SDP records include an MDR service UUID (v2 `956C7B26-…` is tried before v1 `96CC203E-…`). Model names are a fallback for devices with no cached SDP records.
2. The RFCOMM channel for that service is opened asynchronously. If it fails, the other MDR service is tried, with up to 3 rounds of attempts.
3. **Handshake:** the app sends Init (`00 00`). The reply's payload length gives the protocol version (4 bytes = v1, 8 bytes = v2). If no reply arrives within 2.5 s, the version is taken from the SDP UUID.
4. Status queries follow: battery, ANC state, DSEE, Speak-to-Chat, EQ. For ANC on v2, the app asks with both sub-commands (`0x15` and `0x17`) and learns the headset's payload layout from its reply.
5. **Idle close:** Sony closes the control channel when no audio is playing. `rfcommChannelClosed` marks the channel closed but keeps the device connected. Opening the popover, pressing the hotkey or changing a control reopens the channel. The command waits in a queue (one per kind, newest wins) and is sent after the new handshake.

## Model differences

- **Noise cancelling:** looked up by model name (`SoundControlSupport.forModel`). The WF-C510 has Ambient Sound only: the popover hides the Noise Cancelling pill and ⌥⌘A toggles Ambient ↔ Off. The WF-C500 and WH-CH520 have neither, so the sound-mode section is hidden. Ambient-only models use their own ANC sub-commands (`0x22` with level, `0x21` on/off), and an unlisted model that answers on one of them is switched to ambient-only automatically.
- **Button controls and multipoint:** probed, not looked up. A control or the device list appears only if the headset answers the query.
- **Earbud batteries:** flagship earbuds answer the L/R query `22 09`, budget ones (WF-C500/C510/C700N) only `22 01`. v2 earbuds are asked with both. Over-ear vs earbuds is guessed from the name, then settled by which battery replies arrive.
- **DSEE, Speak-to-Chat, EQ:** a control is hidden if the headset doesn't answer its query within 4 s.
- To report a misbehaving model: **⋯ → Copy Diagnostics** in the popover copies a packet trace.

## Protocol corrections vs. the original spec

The byte layouts were checked against two open-source implementations of Sony's protocol: Gadgetbridge's Sony headphones support and Plutoberth/SonyHeadphonesClient. These parts of the original CLAUDE.md spec were wrong and are implemented differently here:

| Item | Original spec | Implemented (verified) |
|---|---|---|
| Escape bytes | `3D 1C / 3D 1D / 3D 1E` | `3D 2C / 3D 2D / 3D 2E` (escaped byte = byte & `0xEF`) |
| Command data type | `0x00` (v1), `0x0C` (v2) | `0x0C` for both. The device may also send `0x0E` |
| ACK sequence | echo device's sequence | `1 − receivedSequence`. When the device ACKs, its sequence becomes our next one |
| ANC v1 | 7 bytes `68 02 01 02 01 00 00` | 8 bytes `68 02 <00\|11> <wind> <mode> 01 <voice> <level>` |
| ANC v2 | same as v1 | `68 <15\|17> 01 <on> <ambient> [<wind>] <voice> <level>`, layout learned from the reply |
| Battery v2 | `10 00` / `10 01` | `22 00` (single), `22 09` (L/R), `22 0A` (case). v1 keeps `10 xx` |
| DSEE | `E8 01 <on>` | v1 `E8 02 00 <on>`, v2 `E8 01 <on>` |
| Speak-to-Chat | `F8 04 <on> 00` (on v1, `F8 04` is **auto power-off**) | v1 `F8 05 01 <on>`, v2 `F8 0C <on ? 00 : 01> 01` |

These commands weren't in the spec. They were added from the same sources, plus mos9527/SonyHeadphonesClient (libmdr) for ambient-only sound control and multipoint:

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

Not yet confirmed on real hardware: these layouts are reverse-engineered by those projects, and this app hasn't been run against each model. The v2 Speak-to-Chat flag inversion is flagged as uncertain upstream. Check `SonyCommandDefinitions.swift` first if a model misbehaves.
