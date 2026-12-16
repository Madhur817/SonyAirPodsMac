//
//  NothingCommands.swift
//  OpenSoundLink
//
//  Command ids, request payloads and reply decoders for the Nothing / CMF
//  protocol. Every byte layout here has a unit test
//  (Tests/HeadsetCoreTests/NothingCommandTests.swift).
//
//  Sources (facts, re-implemented here): Gadgetbridge (AGPL-3.0, read as
//  documentation only), BudsLink (GPL-3.0), EarA (GPL-3.0), something-x
//  (MIT), nada (MIT), ear (web) (AGPL-3.0, documentation only). The letters
//  in brackets name the sources that agree on a layout: G Gadgetbridge,
//  B BudsLink, E EarA, S something-x, N nada, W ear (web).
//
//  Foundation-only.
//

import Foundation

// MARK: - Command ids

/// Requests are `C0xx` (read) and `F0xx` (write); the reply clears bit 15
/// (`40xx`, `70xx`). Pushes from the buds are `E0xx`.
enum NothingCommand {
    static let protocolVersion: UInt16 = 0xC001   // → ASCII, e.g. "4.0" [B S N]
    static let activate: UInt16 = 0xF001          // sent after the 0xC001 reply [B S]
    static let battery: UInt16 = 0xC007           // → <count> (<part> <raw>)… [G B E S N W]
    static let earphoneStatus: UInt16 = 0xC00A    // → <count> (<part> <status>)… [S N]
    static let modelID: UInt16 = 0xC01C           // → <model id u16 LE>, e.g. 55 B1 = B155 [B N]
    static let noiseControlGet: UInt16 = 0xC01E   // → (<group> <value> 00)… [G B E S N W]
    static let equalizerGet: UInt16 = 0xC01F      // → <preset> [B E S N W]
    static let firmware: UInt16 = 0xC042          // → ASCII version [B E S N W]
    static let listeningModeGet: UInt16 = 0xC050  // CMF: → <preset> [B E S W]

    static let noiseControlSet: UInt16 = 0xF00F   // 01 <mode> 00 [G B E S N W]
    static let equalizerSet: UInt16 = 0xF010      // <preset> 00 [B W]
    static let listeningModeSet: UInt16 = 0xF01D  // CMF: <preset> 00 [B S W]

    static let batteryPush: UInt16 = 0xE001       // same layout as the 0xC007 reply [G B S W]
    static let earphoneStatusPush: UInt16 = 0xE002 // trigger only: re-read 0xC00A [G S]
    static let noiseControlPush: UInt16 = 0xE003  // same layout as the 0xC01E reply [B S N W]
}

/// Values of the noise-control mode byte (`F00F 01 <mode> 00`, group 01 of
/// a report). [G B E S N W]
enum NothingNoiseValue {
    static let high: UInt8 = 0x01
    static let mid: UInt8 = 0x02
    static let low: UInt8 = 0x03
    static let adaptive: UInt8 = 0x04
    static let off: UInt8 = 0x05
    static let transparency: UInt8 = 0x07
}

/// Battery and earphone-status part ids. [G B E S N W]
enum NothingPart {
    static let left: UInt8 = 0x02
    static let right: UInt8 = 0x03
    static let chargingCase: UInt8 = 0x04
    /// One battery for the whole device (headphones). [B E N W]
    static let single: UInt8 = 0x06
}

// MARK: - Requests

enum NothingRequest {
    static func protocolVersion() -> (UInt16, [UInt8]) { (NothingCommand.protocolVersion, []) }
    static func activate() -> (UInt16, [UInt8]) { (NothingCommand.activate, []) }
    static func modelID() -> (UInt16, [UInt8]) { (NothingCommand.modelID, []) }
    static func battery() -> (UInt16, [UInt8]) { (NothingCommand.battery, []) }
    static func earphoneStatus() -> (UInt16, [UInt8]) { (NothingCommand.earphoneStatus, []) }
    static func noiseControl() -> (UInt16, [UInt8]) { (NothingCommand.noiseControlGet, []) }
    static func firmware() -> (UInt16, [UInt8]) { (NothingCommand.firmware, []) }

    /// `F00F 01 <mode> 00`.
    static func setNoiseControl(_ value: UInt8) -> (UInt16, [UInt8]) {
        (NothingCommand.noiseControlSet, [0x01, value, 0x00])
    }

    static func equalizer(_ commands: NothingEqualizerCommands) -> (UInt16, [UInt8]) {
        (commands.get, [])
    }

    /// `F010 <preset> 00`, or `F01D <preset> 00` on CMF listening-mode models.
    static func setEqualizer(_ preset: UInt8, _ commands: NothingEqualizerCommands) -> (UInt16, [UInt8]) {
        (commands.set, [preset, 0x00])
    }
}

/// Which pair of commands carries a model's EQ presets.
enum NothingEqualizerCommands: Equatable {
    /// Nothing Ear models: `C01F` / `F010`.
    case equalizer
    /// CMF models with "listening modes": `C050` / `F01D`.
    case listeningMode

    var get: UInt16 {
        switch self {
        case .equalizer: return NothingCommand.equalizerGet
        case .listeningMode: return NothingCommand.listeningModeGet
        }
    }

    var set: UInt16 {
        switch self {
        case .equalizer: return NothingCommand.equalizerSet
        case .listeningMode: return NothingCommand.listeningModeSet
        }
    }
}

// MARK: - Replies

/// The noise-control report: group 01 is the mode in effect, group 02 the
/// ANC level the buds return to (kept while Off or Transparency is on).
struct NothingNoiseReport: Equatable {
    var mode: UInt8?
    var level: UInt8?
}

enum NothingReply {

    /// `<count> (<part> <raw>)…`: level `raw & 7F`, charging `raw & 80`.
    /// Parts the report leaves out are not known (a bud in the closed case,
    /// the case with its lid shut).
    static func batteries(_ payload: [UInt8]) -> [(part: UInt8, battery: HeadsetBattery)]? {
        guard let pairs = pairs(payload) else { return nil }
        return pairs.compactMap { part, raw in
            let level = Int(raw & 0x7F)
            guard level <= 100 else { return nil }
            return (part, HeadsetBattery(level: level, isCharging: raw & 0x80 != 0))
        }
    }

    /// `<count> (<part> <status>)…`; status bit 2 = in an ear (bit 0 in the
    /// case, bit 7 connected), from the vendor app's EarphoneStatus. [S]
    static func earphoneStatus(_ payload: [UInt8]) -> [(part: UInt8, inEar: Bool)]? {
        pairs(payload)?.map { ($0.0, $0.1 & 0x04 != 0) }
    }

    /// `(<group> <value> 00)…`. Old firmware may answer a bare
    /// `<x> <mode>`; then byte 1 is the mode. [N E]
    static func noiseControl(_ payload: [UInt8]) -> NothingNoiseReport? {
        guard payload.count >= 2 else { return nil }
        var report = NothingNoiseReport()
        if payload.count % 3 == 0 {
            for offset in stride(from: 0, to: payload.count, by: 3) {
                switch payload[offset] {
                case 0x01: report.mode = payload[offset + 1]
                case 0x02: report.level = payload[offset + 1]
                default: break
                }
            }
        }
        if report.mode == nil { report.mode = payload[1] }
        return report
    }

    /// The first byte, for `401F` and `4050`.
    static func equalizerPreset(_ payload: [UInt8]) -> UInt8? { payload.first }

    /// `<id u16 LE>` read as hex digits: `55 B1` → "B155". [B]
    static func modelID(_ payload: [UInt8]) -> String? {
        guard payload.count >= 2 else { return nil }
        return String(format: "%04X", Int(payload[0]) | Int(payload[1]) << 8)
    }

    /// NUL-padded ASCII.
    static func text(_ payload: [UInt8]) -> String? {
        let bytes = payload.prefix { $0 != 0 }
        guard let string = String(bytes: bytes, encoding: .ascii) else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func pairs(_ payload: [UInt8]) -> [(UInt8, UInt8)]? {
        guard let count = payload.first else { return nil }
        var out: [(UInt8, UInt8)] = []
        for i in 0..<Int(count) {
            let offset = 1 + 2 * i
            guard offset + 1 < payload.count else { break }
            out.append((payload[offset], payload[offset + 1]))
        }
        return out
    }
}
