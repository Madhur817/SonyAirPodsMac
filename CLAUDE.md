# CLAUDE.md — Native macOS Sony Headphones Companion (`SonyAirPodsMac`)

## Role & Objective
Act as a Senior macOS Systems & SwiftUI Engineer. Build and maintain a lightweight, zero-Dock, native macOS menu-bar companion app for Sony wireless headphones and earbuds (WH-1000XM3/XM4/XM5/XM6, WF-1000XM4/XM5, LinkBuds, WH-CH720N) that replicates the seamless UX of Apple's AirPods on macOS.

## 1. Product & UX Requirements
- **Menu bar only** (`LSUIElement = true`): `NSStatusBar` + `NSPopover`, no Dock icon, no app window.
- **Control Center look:** `NSVisualEffectView` (`.popover` / `.hudWindow`), rounded pill controls, SF Symbols (`headphones` / `earbuds`).
- **Floating connection HUD:** a borderless, non-activating `NSPanel` at the top-right of the active screen, showing the device name and glyph, a battery ring with %, and the sound mode. It dismisses itself after 3.0 s.
- **Global shortcut ⌥⌘A** cycles Noise Cancelling → Ambient Sound → Off and briefly shows the HUD.
- **Offline only:** no accounts, no analytics, local Bluetooth Classic RFCOMM only.

## 2. Tech Stack
- macOS 13.0+, SwiftUI, AppKit, IOBluetooth, CoreAudio, Carbon (hotkeys). Swift 5 language mode.
- The Xcode project is generated from `project.yml` (XcodeGen). Never commit the `.xcodeproj`.
- `Info.plist`: `LSUIElement = YES`, `NSBluetoothAlwaysUsageDescription`.
- Entitlements: `com.apple.security.app-sandbox = false` (IOBluetooth RFCOMM needs it). Links IOBluetooth, CoreAudio, Carbon.
- `Package.swift` builds only the Foundation-only protocol core (`SonyCommandDefinitions.swift`, `SonyProtocolEngine.swift`, `SonyDeviceSession.swift`) so `swift test` works without Xcode. Keep those files free of AppKit/IOBluetooth/Combine imports. Put new protocol behaviour in the session and test it with `FakeSonyHeadset`.

## 3. Architecture
```text
SonyAirPodsMac/
├── App/          SonyAirPodsMacApp.swift, AppDelegate.swift (status item, popover, ConnectionHUDController)
├── Bluetooth/    SonyBluetoothManager.swift (IOBluetooth adapter only), SonyDeviceSession.swift (all
│                 protocol logic, Foundation-only), SonyProtocolEngine.swift, SonyCommandDefinitions.swift
├── Models/       SonyHeadphoneState.swift (ObservableObject; main thread only)
├── UI/           MenuBarPopoverView.swift, ConnectionHUDView.swift, VisualEffectBlur.swift
└── Utilities/    AudioRoutingMonitor.swift, HotkeyManager.swift
Tests/SonyAirPodsMacTests/   protocol + session tests against FakeSonyHeadset (shared by Xcode target and SwiftPM)
```

## 4. Sony MDR Protocol (RFCOMM) — corrected and verified
> Section 4 of the original spec had wrong escape bytes, data types, ACK sequence rule and several payloads. What follows was verified against Gadgetbridge's Sony support and Plutoberth/SonyHeadphonesClient. Don't "fix" the code back to the old values. README.md lists each correction.

### 4.1 Service discovery
- SDP UUIDs: v2 `956C7B26-D49A-4BA8-B03F-B17D393CB6E2`, v1 `96CC203E-5068-46AD-B32D-E316F5E069BA`. Try v2 first, then v1.
- The real protocol version comes from the **Init reply length**: 4-byte payload = v1, 8-byte payload = v2.

### 4.2 Framing
`3E | type | seq | len (UInt32 BE) | payload | checksum | 3C`
- checksum = sum of type..payload (unescaped) `& 0xFF`.
- type: `0x01` ACK, `0x0C` command (all commands, v1 and v2), `0x0E` secondary command channel (incoming).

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

Ambient level is 1…20. EQ preset codes are in `SonyEQPreset`. Models without noise cancelling (WF-C510 ambient-only; WF-C500, WH-CH520 neither) are listed in `SoundControlSupport.forModel`.

### 4.6 Idle disconnect and silent reconnect
Sony closes idle RFCOMM channels while A2DP stays up. `rfcommChannelClosed` sets `isRFCOMMChannelOpen = false` but keeps `isDeviceConnected` while `device.isConnected()`. The channel reopens on popover open, hotkey or any control change. Queued intents (one per kind, newest wins) are sent after the new handshake. A sound-mode change waits for the first ANC reply when the layout isn't known yet, with a 1.5 s fallback to the default layout.

## 5. Conventions
- All Bluetooth/CoreAudio/Carbon callbacks and state mutations run on the main thread.
- Command bytes live only in `SonyCommandDefinitions.swift`, with a unit test for each payload.
- Run `swift test` after any protocol change.
