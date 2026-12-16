//
//  SoundcoreCommands.swift
//  OpenSoundLink
//
//  Soundcore command ids, the request payloads the session sends and the
//  decoders for what the buds send back. The per-model state layouts are in
//  SoundcoreModels.swift.
//
//  Ported from OpenSCQ30 (github.com/Oppzippy/OpenSCQ30, GPL-3.0-or-later,
//  Copyright Kyle Scheuing), lib/src/devices/soundcore/common/packet/. Every
//  payload has a unit test against OpenSCQ30's own test frames.
//
//  Foundation-only.
//

import Foundation

enum SoundcoreCommands {
    /// Request / reply: the whole state (layout per model).
    static let state: SoundcoreCommand = 0x0101
    /// Push: TWS status (host bud, both connected). Not used.
    static let twsStatus: SoundcoreCommand = 0x0102
    /// Push: battery levels (1 byte single, 2+ bytes left, right).
    static let batteryLevel: SoundcoreCommand = 0x0103
    /// Push: charging (1 byte single, 2 bytes left, right; 1 = charging).
    static let batteryCharging: SoundcoreCommand = 0x0104
    /// Request / reply: firmware version(s) and serial number.
    static let firmware: SoundcoreCommand = 0x0105
    /// Push: the model's sound-mode group.
    static let soundModes: SoundcoreCommand = 0x0601
    /// Write: the whole sound-mode group. The buds answer with an empty 06 81.
    static let setSoundModes: SoundcoreCommand = 0x0681
    /// Write: equalizer preset id and bands (models without HearID in the write).
    static let setEqualizer: SoundcoreCommand = 0x0281
}

/// Request payloads (host → buds).
enum SoundcoreRequest {
    static func state() -> SoundcoreFrame { SoundcoreFrame(command: SoundcoreCommands.state) }

    static func firmware() -> SoundcoreFrame { SoundcoreFrame(command: SoundcoreCommands.firmware) }

    /// `06 81 <group>`: the full sound-mode group, one field changed.
    static func setSoundModes(_ group: [UInt8]) -> SoundcoreFrame {
        SoundcoreFrame(command: SoundcoreCommands.setSoundModes, body: group)
    }

    /// `02 81 <preset u16 LE> <bands × channels>`.
    static func setEqualizer(presetID: UInt16, channelBands: [UInt8], channels: Int) -> SoundcoreFrame {
        var body = [UInt8(presetID & 0xFF), UInt8(presetID >> 8)]
        for _ in 0..<max(channels, 1) { body += channelBands }
        return SoundcoreFrame(command: SoundcoreCommands.setEqualizer, body: body)
    }
}

/// Decoders for what the buds send.
enum SoundcoreReply {
    /// `01 03` levels in the order sent: one for headphones, left and right
    /// (and 1–2 bytes newer firmwares add, ignored by the caller) for earbuds.
    static func batteryLevels(_ body: [UInt8]) -> [UInt8] { body }

    /// `01 04`: 1 = charging.
    static func charging(_ body: [UInt8]) -> [Bool] { body.map { $0 == 1 } }

    /// `01 05`: one or two 5-character firmware versions ("04.19"), then the
    /// 16-character serial number.
    static func firmwareAndSerial(_ body: [UInt8]) -> (firmware: String, serial: String)? {
        let versionCount: Int
        switch body.count {
        case 21: versionCount = 1
        case 26: versionCount = 2
        default: return nil
        }
        guard let firmware = firmwareVersion(Array(body[0..<(5 * versionCount)])),
              let serial = serialNumber(Array(body[(5 * versionCount)...])) else { return nil }
        return (firmware, serial)
    }

    /// One or two 5-character versions; shown once when both buds agree.
    static func firmwareVersion(_ bytes: [UInt8]) -> String? {
        guard bytes.count == 5 || bytes.count == 10 else { return nil }
        var versions: [String] = []
        for start in stride(from: 0, to: bytes.count, by: 5) {
            let part = Array(bytes[start..<(start + 5)])
            guard part.allSatisfy({ (0x30...0x39).contains($0) || $0 == 0x2E }),
                  let text = String(bytes: part, encoding: .ascii) else { return nil }
            versions.append(text)
        }
        if versions.count == 2, versions[0] == versions[1] { return versions[0] }
        return versions.joined(separator: " / ")
    }

    /// 16 ASCII letters and digits; nil for anything else (an absent serial).
    static func serialNumber(_ bytes: [UInt8]) -> String? {
        guard bytes.count == 16 else { return nil }
        let alphanumeric = bytes.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }
        guard alphanumeric else { return nil }
        return String(bytes: bytes, encoding: .ascii)
    }

    /// The model number a serial starts with ("3936a4…" → "3936").
    static func modelNumber(fromSerial serial: String) -> String? {
        let digits = String(serial.prefix(4))
        return digits.count == 4 && digits.allSatisfy({ $0.isNumber }) ? digits : nil
    }
}

/// Equalizer band values: a byte is tenths of a dB plus 120 (−12.0 … +13.4 dB).
enum SoundcoreEqualizerBands {
    static let minimumTenths = -120
    static let maximumTenths = 134

    static func byte(tenths: Int) -> UInt8 {
        UInt8(min(max(tenths, minimumTenths), maximumTenths) - minimumTenths)
    }

    static func tenths(byte: UInt8) -> Int { Int(byte) + minimumTenths }

    /// One channel for a preset: its 8 bands, then (10-band models) the two
    /// hidden bands OpenSCQ30 sends with every preset, 0 and −12.0 dB.
    static func channel(preset: SoundcoreEqualizerPreset, bandCount: Int) -> [UInt8] {
        var tenths = preset.bands
        if bandCount > 8 { tenths += [0, -120] }
        return tenths.prefix(bandCount).map { byte(tenths: $0) }
    }
}
