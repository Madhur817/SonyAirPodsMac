# SonyAirPodsMac

A menu-bar-only macOS 13+ companion for Sony headphones (WH-1000XM3–XM6, WF-1000XM4/XM5, WF-C510/C700N, LinkBuds, WH-CH720N) with an AirPods-style experience:

- Menu bar popover with Noise Cancelling / Ambient / Off pills, ambient level and Focus on Voice, EQ preset, DSEE Extreme and Speak-to-Chat
- Floating HUD banner when the headset connects (battery ring, %, sound mode) that dismisses itself after 3 s
- **⌥⌘A** cycles Noise Cancelling → Ambient → Off and shows the HUD
- Fully local: Bluetooth Classic RFCOMM only, no network, no accounts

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

- **Noise cancelling:** looked up by model name (`SoundControlSupport.forModel`). The WF-C510 has Ambient Sound only: the popover hides the Noise Cancelling pill and ⌥⌘A toggles Ambient ↔ Off. The WF-C500 and WH-CH520 have neither, so the sound-mode section is hidden.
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

The EQ preset command (`58 <01 v1 / 00 v2> <preset> 00`) wasn't in the spec. It was added from the same sources.

Not yet confirmed on real hardware: these layouts are reverse-engineered by those projects, and this app hasn't been run against each model. The v2 Speak-to-Chat flag inversion is flagged as uncertain upstream. Check `SonyCommandDefinitions.swift` first if a model misbehaves.
