//
//  OPPOGestures.swift
//  OpenSoundLink
//
//  Touch controls for OPPO / OnePlus / realme earbuds: which gestures a
//  model lets you change and which actions each may be bound to.
//
//  Ported from QuickBuds (github.com/spizganed/QuickBuds, GPL-3.0):
//  `GestureConfig.kt` (function bytes, the `options` support bits and their
//  display order, the gesture codes), the `gestures` / `bothHold` /
//  `oneButton` / `oldTrackBytes` keys of `models.json`, and docs/OPPO-PROTOCOL.md
//  §15 and §21.4 (the table read and write). Checked 2026-12-17.
//
//  Only single-choice gestures are here. The noise-control hold (gesture
//  codes 11, 20, 27) also needs the cycle mask (`0404 02 <kind> <mask>`) and
//  the model's noise slots, so it is left out, as are the on-call rows, the
//  phone-side "Open app" action and every option outside the support bits
//  below (AI functions, favourite music, zen mode).
//
//  Foundation-only.
//

import Foundation

/// An action a gesture can be bound to: the `fn` byte a `0x0401` write
/// stores, and its bit in a model's `options` mask. Measured on Buds 4
/// (`0x8108` diffs) and matching HeyMelody's own label → byte map. [§15]
enum OPPOGestureAction: CaseIterable, Equatable {
    case none
    case playPause
    case previousTrack
    case nextTrack
    case voiceAssistant
    case volumeUp
    case volumeDown
    case volume
    case switchTrack
    case switchDevices
    case gameMode

    /// Display order, as QuickBuds lists them (its `ORDER`).
    static let displayOrder: [OPPOGestureAction] = [.none, .playPause, .previousTrack, .nextTrack, .voiceAssistant,
                                                    .volumeUp, .volumeDown, .volume, .switchTrack, .switchDevices,
                                                    .gameMode]

    /// The bit in a model's `options` mask. [§21.4]
    var supportBit: Int {
        switch self {
        case .voiceAssistant: return 1
        case .playPause: return 4
        case .volumeUp: return 8
        case .volumeDown: return 16
        case .previousTrack: return 32
        case .nextTrack: return 64
        case .none: return 512
        case .volume: return 1024
        case .switchTrack: return 2048
        case .switchDevices: return 4096
        case .gameMode: return 8192
        }
    }

    /// The `fn` byte. On "OnePlus Buds" and "OnePlus Buds Z" previous and
    /// next are `04` / `05` (`oldTrackBytes`). [§15]
    func function(oldTrackBytes: Bool) -> UInt8 {
        switch self {
        case .none: return 0x00
        case .playPause: return 0x01
        case .voiceAssistant: return 0x03
        case .previousTrack: return oldTrackBytes ? 0x04 : 0x05
        case .nextTrack: return oldTrackBytes ? 0x05 : 0x06
        case .volume: return 0x07
        case .switchTrack: return 0x0A
        case .volumeUp: return 0x0B
        case .volumeDown: return 0x0C
        case .switchDevices: return 0x0D
        case .gameMode: return 0x11
        }
    }

    /// realme Link / HeyMelody's names (QuickBuds' strings).
    var title: String {
        switch self {
        case .none: return "No action"
        case .playPause: return "Play/Pause"
        case .previousTrack: return "Previous track"
        case .nextTrack: return "Next track"
        case .voiceAssistant: return "Voice assistant"
        case .volumeUp: return "Volume up"
        case .volumeDown: return "Volume down"
        case .volume: return "Volume control"
        case .switchTrack: return "Switch track"
        case .switchDevices: return "Switch devices"
        case .gameMode: return "Game mode"
        }
    }

    /// The actions an `options` mask allows, in display order.
    static func allowed(by options: Int) -> [OPPOGestureAction] {
        displayOrder.filter { options & $0.supportBit != 0 }
    }
}

/// One gesture a model lets you change, on each bud (or on the one button).
struct OPPOGestureRow: Equatable {
    /// The table's `act` byte.
    var action: UInt8
    var options: [OPPOGestureAction]

    /// QuickBuds' gesture codes → `act`: 1-6 are themselves, 16-18 are the
    /// stem-press forms of 1-3. Others (the noise-control hold 11/20/27, text
    /// rows 7, 8, 12-15) give nil. [§21.4]
    static func action(forGestureCode code: Int) -> UInt8? {
        switch code {
        case 1...6: return UInt8(code)
        case 16...18: return UInt8(code - 15)
        default: return nil
        }
    }

    var title: String {
        switch action {
        case 1: return "Single Tap"
        case 2: return "Double Tap"
        case 3: return "Triple Tap"
        case 4: return "Hold"
        case 5: return "Slide"
        case 6: return "Extra-Long Hold"
        default: return String(format: "Gesture %02X", action)
        }
    }
}

/// A model's touch controls.
struct OPPOGestureLayout: Equatable {
    var rows: [OPPOGestureRow]
    /// "Hold both earbuds": one entry `04 01 04 <fn>`, game mode or nothing
    /// (realme Link; QuickBuds' `bothHold`). [§21.4]
    var bothHold = false
    /// A neckband: one button, written as the left bud (`oneButton`). [§21.4]
    var oneButton = false
    /// Previous / next are `04` / `05` (`oldTrackBytes`). [§15]
    var oldTrackBytes = false

    /// From models.json `gestures` rows (`gesture`, `options`). A row with no
    /// allowed action, or a gesture code this layout doesn't handle, is
    /// left out.
    init(_ gestures: [(code: Int, options: Int)], bothHold: Bool = false, oneButton: Bool = false,
         oldTrackBytes: Bool = false) {
        rows = gestures.compactMap { entry in
            guard let action = OPPOGestureRow.action(forGestureCode: entry.code) else { return nil }
            let options = OPPOGestureAction.allowed(by: entry.options)
            return options.isEmpty ? nil : OPPOGestureRow(action: action, options: options)
        }
        self.bothHold = bothHold
        self.oneButton = oneButton
        self.oldTrackBytes = oldTrackBytes
    }

    /// The buds' sides this layout has rows for.
    var devices: [UInt8] { oneButton ? [OPPOGestureEntry.left] : [OPPOGestureEntry.left, OPPOGestureEntry.right] }

    var isEmpty: Bool { rows.isEmpty && !bothHold }

    static let bothHoldOptions: [OPPOGestureAction] = [.none, .gameMode]
    static let bothHoldAction: UInt8 = 0x04

    func row(action: UInt8) -> OPPOGestureRow? { rows.first { $0.action == action } }

    /// The options of a gesture on a device (`04` = holding both buds).
    func options(device: UInt8, action: UInt8) -> [OPPOGestureAction]? {
        if device == OPPOGestureEntry.bothBuds {
            return bothHold && action == Self.bothHoldAction ? Self.bothHoldOptions : nil
        }
        guard devices.contains(device) else { return nil }
        return row(action: action)?.options
    }

    /// The action an `fn` byte stands for among `options` (nil = none of them).
    func action(function: UInt8, in options: [OPPOGestureAction]) -> OPPOGestureAction? {
        options.first { $0.function(oldTrackBytes: oldTrackBytes) == function }
    }

    func function(_ action: OPPOGestureAction) -> UInt8 { action.function(oldTrackBytes: oldTrackBytes) }
}

/// Setting ids of the gesture rows: `oppo.gesture.<dd>.<aa>` (device, act).
enum OPPOGestureSetting {
    static let prefix = "oppo.gesture."

    static func id(device: UInt8, action: UInt8) -> String {
        prefix + String(format: "%02X.%02X", device, action)
    }

    static func parse(_ id: String) -> (device: UInt8, action: UInt8)? {
        guard id.hasPrefix(prefix) else { return nil }
        let parts = id.dropFirst(prefix.count).split(separator: ".")
        guard parts.count == 2, let device = UInt8(parts[0], radix: 16),
              let action = UInt8(parts[1], radix: 16) else { return nil }
        return (device, action)
    }

    /// A choice option's id is the `fn` byte in hex.
    static func optionID(_ function: UInt8) -> String { String(format: "%02X", function) }

    static func function(optionID: String) -> UInt8? { UInt8(optionID, radix: 16) }
}
