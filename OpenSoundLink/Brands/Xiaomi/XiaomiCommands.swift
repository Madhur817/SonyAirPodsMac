//
//  XiaomiCommands.swift
//  OpenSoundLink
//
//  Opcodes, attribute and config ids, request payloads and reply decoders
//  for the Xiaomi / Redmi earbuds protocol. Every byte layout here has a unit
//  test (Tests/HeadsetCoreTests/XiaomiCommandTests.swift).
//
//  Sources (facts, re-implemented here): Gadgetbridge's Redmi Buds 5 Pro
//  support (AGPL-3.0, documentation only), redmi-buds-linux (MIT) and
//  redmibuds-app's capture notes (AGPL-3.0, documentation only). The letters
//  in brackets name the sources that give a layout: G Gadgetbridge (Buds 5
//  Pro), C redmi-buds-linux (Buds 6 Play and 6 Lite, captures and the
//  vendor app), K redmibuds-app (Buds 8 Pro, verbatim HCI captures).
//
//  Foundation-only.
//

import Foundation

// MARK: - Opcodes

enum XiaomiOpcode {
    /// `FF FF FF FF` → attribute list (name, firmware, VID/PID, batteries). [G C K]
    static let getDeviceInfo: UInt8 = 0x02
    /// Sets a run-info attribute: the noise mode, in-ear detection. [G C K]
    static let setDeviceInfo: UInt8 = 0x08
    /// `FF FF FF FF` → attribute list (noise mode, in-ear detection). [G K]
    static let getRunInfo: UInt8 = 0x09
    /// From the buds: battery and noise-mode changes. Acknowledged. [G K]
    static let reportStatus: UInt8 = 0x0E
    /// `01 <challenge 16>`, either way. [G C K]
    static let authChallenge: UInt8 = 0x50
    /// `01 00` from the challenger once the response arrived; answered `01`. [G C K]
    static let authConfirm: UInt8 = 0x51
    /// Config TLVs. [G C K]
    static let setConfig: UInt8 = 0xF2
    /// Config ids (u16 each) → config TLVs. [G C K]
    static let getConfig: UInt8 = 0xF3
    /// From the buds: config TLVs that changed. Acknowledged. [G K]
    static let notifyConfig: UInt8 = 0xF4
}

/// Attribute types in `getDeviceInfo` replies. [G C K]
enum XiaomiDeviceInfoAttribute {
    static let name: UInt8 = 0x00
    /// Two u16 versions; the first, as nibbles, is the firmware ("1.2.3.6"). [G K]
    static let firmware: UInt8 = 0x01
    /// VID u16, PID u16 (Xiaomi is 0x2717). [G C K]
    static let vendorProduct: UInt8 = 0x03
    /// Left, right, case. [G C K]
    static let batteries: UInt8 = 0x07
}

/// Attribute types of `setDeviceInfo` and `getRunInfo`. They differ: the
/// noise mode is written as 0x04 but read as 0x09. [G K]
enum XiaomiRunAttribute {
    /// Written with `setDeviceInfo`: 00 off, 01 noise cancelling, 02 transparency. [G C K]
    static let setNoiseMode: UInt8 = 0x04
    /// Written with `setDeviceInfo`: 00 on, 01 off. [G K]
    static let setInEarDetection: UInt8 = 0x06
    /// Read from `getRunInfo`: the noise mode. [G K]
    static let noiseMode: UInt8 = 0x09
    /// Read from `getRunInfo`: in-ear detection, 00 on. [G K]
    static let inEarDetection: UInt8 = 0x0A
}

/// Types in a `reportStatus` push. [G K]
enum XiaomiStatusType {
    /// Left, right, case. [G K]
    static let batteries: UInt8 = 0x00
    /// The noise mode. [G K]
    static let noiseMode: UInt8 = 0x04
}

/// Config ids (`getConfig` / `setConfig` / `notifyConfig`), u16 on the wire.
enum XiaomiConfigID {
    /// 01 = answers calls when a bud goes in. [G K]
    static let autoAnswer: UInt16 = 0x0003
    /// 01 = connected to two devices at once. [G K]
    static let dualConnection: UInt16 = 0x0004
    /// The EQ preset, one byte. [G C K]
    static let equalizerPreset: UInt16 = 0x0007
    /// `<mode> <level>`: 01 + the noise-cancelling level, 02 + the
    /// transparency level. [G C K]
    static let noiseLevel: UInt16 = 0x000B
    /// 01 = adaptive noise cancelling. [G]
    static let adaptiveNoiseCancelling: UInt16 = 0x0025
    /// 01 = adaptive sound. [G K]
    static let adaptiveSound: UInt16 = 0x0029
}

/// Noise mode values, for both writing (attribute 0x04) and reading
/// (attribute 0x09, status type 0x04, config 0x0B byte 0). [G C K]
enum XiaomiNoiseMode {
    static let off: UInt8 = 0x00
    static let noiseCancelling: UInt8 = 0x01
    static let transparency: UInt8 = 0x02
}

// MARK: - Requests

enum XiaomiRequest {
    /// Every attribute.
    static let allAttributes: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF]

    /// `01 <challenge>`, and the same layout for a response. [G C K]
    static func authChallenge(_ challenge: [UInt8]) -> [UInt8] { [0x01] + challenge }
    /// `01 00`: protocol version 1, result 0. [G C K]
    static let authConfirm: [UInt8] = [0x01, 0x00]
    /// Our answer to the buds' `authConfirm`. [G K]
    static let authConfirmResponse: [UInt8] = [0x01]

    /// `02 04 <mode>`. [G C K]
    static func setNoiseMode(_ mode: UInt8) -> [UInt8] { runAttribute(XiaomiRunAttribute.setNoiseMode, mode) }

    /// `02 06 <00 on | 01 off>`. [G K]
    static func setInEarDetection(_ on: Bool) -> [UInt8] {
        runAttribute(XiaomiRunAttribute.setInEarDetection, on ? 0x00 : 0x01)
    }

    /// `<len> <type> <value>` with len counting type and value.
    static func runAttribute(_ type: UInt8, _ value: UInt8) -> [UInt8] { [0x02, type, value] }

    /// The ids, u16 each: `00 07 00 0B …`. [C K]
    static func getConfig(_ ids: [UInt16]) -> [UInt8] {
        ids.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    }

    /// `<len> <id u16> <value…>`, len = 2 + value. [G C K]
    static func setConfig(_ id: UInt16, _ value: [UInt8]) -> [UInt8] {
        [UInt8(2 + value.count), UInt8(id >> 8), UInt8(id & 0xFF)] + value
    }

    /// `03 00 07 <preset>`. [G C K]
    static func setEqualizerPreset(_ preset: UInt8) -> [UInt8] {
        setConfig(XiaomiConfigID.equalizerPreset, [preset])
    }

    /// `04 00 0B <mode> <level>`. [G K]
    static func setNoiseLevel(mode: UInt8, level: UInt8) -> [UInt8] {
        setConfig(XiaomiConfigID.noiseLevel, [mode, level])
    }

    /// `03 00 <id> <00 | 01>`. [G K]
    static func setSwitch(_ id: UInt16, _ on: Bool) -> [UInt8] {
        setConfig(id, [on ? 0x01 : 0x00])
    }
}

// MARK: - Replies

/// One `<len> <type> <value>` attribute of a device-info, run-info or
/// status reply.
struct XiaomiAttribute: Equatable {
    var type: UInt8
    var value: [UInt8]
}

/// One `<len> <id u16> <value>` config entry.
struct XiaomiConfig: Equatable {
    var id: UInt16
    var value: [UInt8]
}

enum XiaomiReply {

    /// `(<len> <type> <value len-1>)…`. Stops at a truncated entry. [G C K]
    static func attributes(_ payload: [UInt8]) -> [XiaomiAttribute] {
        var result: [XiaomiAttribute] = []
        var offset = 0
        while offset < payload.count {
            let length = Int(payload[offset])
            guard length >= 1, offset + length < payload.count else { break }
            result.append(XiaomiAttribute(type: payload[offset + 1],
                                          value: Array(payload[(offset + 2)..<(offset + 1 + length)])))
            offset += length + 1
        }
        return result
    }

    /// `(<len> <id u16> <value len-2>)…`. A `FF <id u16> <len u16> <value>`
    /// entry (long values) is skipped. Stops at a truncated entry. [C]
    static func configs(_ payload: [UInt8]) -> [XiaomiConfig] {
        var result: [XiaomiConfig] = []
        var offset = 0
        while offset < payload.count {
            let length = Int(payload[offset])
            if length == 0xFF {
                guard offset + 5 <= payload.count else { break }
                let inner = Int(payload[offset + 3]) << 8 | Int(payload[offset + 4])
                offset += 5 + inner
                continue
            }
            guard length >= 2, offset + length < payload.count else { break }
            let id = UInt16(payload[offset + 1]) << 8 | UInt16(payload[offset + 2])
            result.append(XiaomiConfig(id: id, value: Array(payload[(offset + 3)..<(offset + 1 + length)])))
            offset += length + 1
        }
        return result
    }

    /// Left, right, case: level `raw & 7F`, charging `raw & 80`, FF = not
    /// known (the case once the buds are out of it). [G C K]
    static func batteries(_ value: [UInt8]) -> (left: HeadsetBattery?, right: HeadsetBattery?,
                                                chargingCase: HeadsetBattery?)? {
        guard value.count >= 3 else { return nil }
        func battery(_ raw: UInt8) -> HeadsetBattery? {
            guard raw != 0xFF, raw & 0x7F <= 100 else { return nil }
            return HeadsetBattery(level: Int(raw & 0x7F), isCharging: raw & 0x80 != 0)
        }
        return (battery(value[0]), battery(value[1]), battery(value[2]))
    }

    /// The first two bytes as nibbles: `12 36` → "1.2.3.6". [G K]
    static func firmware(_ value: [UInt8]) -> String? {
        guard value.count >= 2 else { return nil }
        return [value[0] >> 4, value[0] & 0x0F, value[1] >> 4, value[1] & 0x0F]
            .map(String.init).joined(separator: ".")
    }

    /// VID and PID. [G C K]
    static func vendorProduct(_ value: [UInt8]) -> (vendor: UInt16, product: UInt16)? {
        guard value.count >= 4 else { return nil }
        return (UInt16(value[0]) << 8 | UInt16(value[1]), UInt16(value[2]) << 8 | UInt16(value[3]))
    }

    /// A one-byte switch: 01 on, 00 off.
    static func flag(_ value: [UInt8]) -> Bool? {
        guard let byte = value.first, byte <= 1 else { return nil }
        return byte == 1
    }
}
