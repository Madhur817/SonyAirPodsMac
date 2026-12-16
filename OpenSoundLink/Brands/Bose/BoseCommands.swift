//
//  BoseCommands.swift
//  OpenSoundLink
//
//  BMAP addresses, request payloads and reply decoders. Every byte layout
//  here has a unit test (Tests/HeadsetCoreTests/BoseCommandTests.swift).
//
//  Sources (facts, re-implemented here): based-connect (GPL-3.0), bose-rfcomm
//  (MIT / CC BY 4.0), bosectl (MIT), BoseBar (MIT). The letters in brackets
//  name the sources that agree on a layout: B based-connect, R bose-rfcomm,
//  C bosectl, M BoseBar.
//
//  Foundation-only.
//

import Foundation

// MARK: - Addresses

/// The function-block / function pairs the driver uses. Names are the
/// vendor's (bose-rfcomm reads them out of the official app).
enum BoseFunction {
    /// ProductInfo.BmapVersion: the session opener. Some models answer
    /// nothing before it. → ASCII, e.g. "1.0.4" [B R C]
    static let bmapVersion = BoseAddress(0x00, 0x01)
    /// ProductInfo.ProductIdVariants → <id u16 BE> <variant> [B R C]
    static let productID = BoseAddress(0x00, 0x03)
    /// ProductInfo.FirmwareVersion → ASCII [B R C M]
    static let firmware = BoseAddress(0x00, 0x05)

    /// Settings.VoicePrompts → <flags>…: bit 5 on, bits 0–4 language [B R C]
    static let voicePrompts = BoseAddress(0x01, 0x03)
    /// Settings.StandbyTimer (auto-off) → <minutes>, 0 = never [B R]
    static let autoOff = BoseAddress(0x01, 0x04)
    /// Settings.Cnc: the 11-step noise-cancelling scale → <steps> <step> <flags> [R C]
    static let cnc = BoseAddress(0x01, 0x05)
    /// Settings.Anr: the QC35's levels → <level> <accepted-levels mask> [B R C]
    static let anr = BoseAddress(0x01, 0x06)
    /// Settings.RangeControl, the 3-band EQ → (<min> <max> <value> <band>)… [R C]
    static let equalizer = BoseAddress(0x01, 0x07)

    /// Status.BatteryLevel → <percent>, or (<percent> <?> <?> <index>)… [B R C M]
    static let battery = BoseAddress(0x02, 0x02)

    /// Notification.ByFblock: which blocks the headset reports changes for.
    static let notifications = BoseAddress(0x09, 0x02)

    /// AudioModes.GetAll: Start lists every mode record and the current mode. [R C]
    static let modesGetAll = BoseAddress(0x1F, 0x01)
    /// AudioModes.CurrentMode → <index>; Start <index> <announce> switches. [R C M]
    static let currentMode = BoseAddress(0x1F, 0x03)
    /// AudioModes.ModeConfig → one mode record. [R C M]
    static let modeConfig = BoseAddress(0x1F, 0x06)
}

/// Refusal reasons (payload byte 0 of an Error frame), the vendor's names. [R]
enum BoseErrorCode {
    static let length: UInt8 = 0x01
    static let functionBlockNotSupported: UInt8 = 0x03
    static let functionNotSupported: UInt8 = 0x04
    static let operatorNotSupported: UInt8 = 0x05
    static let invalidData: UInt8 = 0x06
    static let dataUnavailable: UInt8 = 0x07
    static let runtime: UInt8 = 0x08
    static let invalidState: UInt8 = 0x0A
    static let busy: UInt8 = 0x0C
}

/// The QC35's noise-cancelling levels (`01 06`). [B R C]
enum BoseANRLevel {
    static let off: UInt8 = 0x00
    static let high: UInt8 = 0x01
    /// Wind mode on some firmware (bosectl). The QC35 in bose-rfcomm refuses
    /// it and leaves its bit out of the mask; not offered.
    static let wind: UInt8 = 0x02
    static let low: UInt8 = 0x03
}

// MARK: - Requests

enum BoseRequest {
    static func bmapVersion() -> BoseFrame { BoseFrame(BoseFunction.bmapVersion, .get) }
    static func productID() -> BoseFrame { BoseFrame(BoseFunction.productID, .get) }
    static func firmware() -> BoseFrame { BoseFrame(BoseFunction.firmware, .get) }
    static func battery() -> BoseFrame { BoseFrame(BoseFunction.battery, .get) }

    static func anr() -> BoseFrame { BoseFrame(BoseFunction.anr, .get) }
    /// `01 06 02 01 <level>`. [B C]
    static func setANR(_ level: UInt8) -> BoseFrame { BoseFrame(BoseFunction.anr, .setGet, [level]) }

    static func cnc() -> BoseFrame { BoseFrame(BoseFunction.cnc, .get) }
    /// `01 05 02 02 <step> 01`: step 0 cancels most, 10 least; 01 = enabled. [C, NC 700]
    static func setCNC(step: UInt8) -> BoseFrame { BoseFrame(BoseFunction.cnc, .setGet, [step, 0x01]) }

    static func equalizer() -> BoseFrame { BoseFrame(BoseFunction.equalizer, .get) }
    /// `01 07 02 02 <value, signed> <band>`: one band per write. [R C]
    static func setEqualizer(band: UInt8, value: Int) -> BoseFrame {
        BoseFrame(BoseFunction.equalizer, .setGet, [UInt8(bitPattern: Int8(clamping: value)), band])
    }

    /// `1F 01 05 00`: Processing, a Status per record, then Result. [R C]
    static func listModes() -> BoseFrame { BoseFrame(BoseFunction.modesGetAll, .start) }
    static func currentMode() -> BoseFrame { BoseFrame(BoseFunction.currentMode, .get) }
    /// `1F 03 05 02 <index> 00`: switch mode without the spoken prompt. [R C M]
    static func setMode(_ index: UInt8) -> BoseFrame {
        BoseFrame(BoseFunction.currentMode, .start, [index, 0x00])
    }

    static func autoOff() -> BoseFrame { BoseFrame(BoseFunction.autoOff, .get) }
    /// `01 04 02 01 <minutes>`. [B]
    static func setAutoOff(minutes: UInt8) -> BoseFrame {
        BoseFrame(BoseFunction.autoOff, .setGet, [minutes])
    }

    static func voicePrompts() -> BoseFrame { BoseFrame(BoseFunction.voicePrompts, .get) }
    /// `01 03 02 01 <flags>`: the language byte read back, with bit 5 set
    /// for prompts on. [B: QC35]
    static func setVoicePrompts(_ on: Bool, languageFlags: UInt8) -> BoseFrame {
        let flags = on ? languageFlags | BoseReply.voicePromptsBit : languageFlags & ~BoseReply.voicePromptsBit
        return BoseFrame(BoseFunction.voicePrompts, .setGet, [flags])
    }

    /// `09 02 02 05 01 00 05 02 37`: what the Bose app sends to the NC 700
    /// (mask 01, then blocks 0, 1, 2, 4, 5, 9, 16, 18 as a big-endian
    /// bitmap). Without it the 700 applies a write but never answers it. [C]
    static func enableNotifications() -> BoseFrame {
        BoseFrame(BoseFunction.notifications, .setGet, [0x01, 0x00, 0x05, 0x02, 0x37])
    }
}

// MARK: - Replies

/// One battery cell of a `02 02` report.
struct BoseBatteryCell: Equatable {
    /// The cell's index (nil in the one-byte report of the QC35).
    var index: UInt8?
    var level: Int
}

/// One band of the 3-band EQ.
struct BoseEqualizerBand: Equatable {
    /// 0 bass, 1 mid, 2 treble.
    var band: UInt8
    var range: ClosedRange<Int>
    var value: Int
}

/// The 11-step noise-cancelling scale (`01 05`).
struct BoseCNCState: Equatable {
    /// Number of steps, 11 on every model in the sources.
    var steps: Int
    /// 0 cancels most, `steps − 1` least.
    var step: Int
    var flags: UInt8?
}

/// One audio mode record (`1F 06`).
struct BoseModeRecord: Equatable {
    var index: UInt8
    /// The id of the word the headset says for the mode (01 Quiet, 02 Aware…).
    var promptID: UInt8
    var name: String

    /// An unused slot: no prompt and a placeholder name (empty on the QC
    /// Earbuds II, "None" on the QC Ultra Headphones). A user's silent mode
    /// has prompt 0 and a real name, and is kept. [R]
    var isEmptySlot: Bool {
        promptID == 0 && (name.isEmpty || name.lowercased() == "none")
    }

    /// Names for the prompt ids bose-rfcomm saw on its devices, for records
    /// that leave the name empty.
    static let promptNames: [UInt8: String] = [0x01: "Quiet", 0x02: "Aware", 0x09: "Workout", 0x0A: "Home",
                                                0x0D: "Focus", 0x22: "Immersion"]

    var title: String {
        if !name.isEmpty { return name }
        return Self.promptNames[promptID] ?? "Mode \(index + 1)"
    }
}

enum BoseReply {

    static let voicePromptsBit: UInt8 = 0x20

    /// NUL-padded ASCII.
    static func text(_ payload: [UInt8]) -> String? {
        let bytes = payload.prefix { $0 != 0 }
        guard let string = String(bytes: bytes, encoding: .ascii) else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// `<id u16 BE> <variant>`, e.g. `40 0C 01`. [B R C]
    static func productID(_ payload: [UInt8]) -> (id: UInt16, variant: UInt8?)? {
        guard payload.count >= 2 else { return nil }
        return (UInt16(payload[0]) << 8 | UInt16(payload[1]), payload.count >= 3 ? payload[2] : nil)
    }

    /// One byte on the QC35 [B]; else one `<percent> <?> <?> <index>` record
    /// per cell (`ff ff` or `00 00` in the middle) [R C M]. A level over 100
    /// is a cell that isn't there.
    static func battery(_ payload: [UInt8]) -> [BoseBatteryCell]? {
        if payload.count == 1 {
            return payload[0] <= 100 ? [BoseBatteryCell(index: nil, level: Int(payload[0]))] : []
        }
        guard !payload.isEmpty, payload.count % 4 == 0 else { return nil }
        return stride(from: 0, to: payload.count, by: 4).compactMap { offset in
            let level = payload[offset]
            return level <= 100 ? BoseBatteryCell(index: payload[offset + 3], level: Int(level)) : nil
        }
    }

    /// `<level> <mask>`: bit n of the mask set = level n accepted (`0B` on a
    /// QC35: off, high and low). [B R C]
    static func anr(_ payload: [UInt8]) -> (level: UInt8, mask: UInt8?)? {
        guard let level = payload.first else { return nil }
        return (level, payload.count >= 2 ? payload[1] : nil)
    }

    /// `<steps> <step> <flags>`, e.g. `0B 03 01`. [R C]
    static func cnc(_ payload: [UInt8]) -> BoseCNCState? {
        guard payload.count >= 2, payload[0] >= 2, payload[1] < payload[0] else { return nil }
        return BoseCNCState(steps: Int(payload[0]), step: Int(payload[1]), flags: payload.count >= 3 ? payload[2] : nil)
    }

    /// `(<min> <max> <value> <band>)…`, all signed. [R C]
    static func equalizer(_ payload: [UInt8]) -> [BoseEqualizerBand]? {
        guard !payload.isEmpty, payload.count % 4 == 0 else { return nil }
        var bands: [BoseEqualizerBand] = []
        for offset in stride(from: 0, to: payload.count, by: 4) {
            let low = Int(Int8(bitPattern: payload[offset]))
            let high = Int(Int8(bitPattern: payload[offset + 1]))
            guard low < high else { return nil }
            let value = Int(Int8(bitPattern: payload[offset + 2]))
            bands.append(BoseEqualizerBand(band: payload[offset + 3], range: low...high,
                                           value: min(max(value, low), high)))
        }
        return bands
    }

    /// `<index>`, from a Status or the Result of a switch.
    static func modeIndex(_ payload: [UInt8]) -> UInt8? { payload.first }

    /// `<index> <prompt u16> <configurable> <configured> <favorite> <name 32>…`
    /// (44, 47 or 48 bytes by model; only the common start is read). [R C M]
    static func modeRecord(_ payload: [UInt8]) -> BoseModeRecord? {
        guard payload.count >= 38 else { return nil }
        let nameBytes = payload[6..<38].prefix { $0 != 0 }
        let name = String(decoding: nameBytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return BoseModeRecord(index: payload[0], promptID: payload[2], name: name)
    }

    /// `<minutes>`. [B]
    static func autoOff(_ payload: [UInt8]) -> UInt8? { payload.first }

    /// `<flags>…`: bit 5 = prompts on; the whole byte is kept for the write. [B R C]
    static func voicePrompts(_ payload: [UInt8]) -> (isOn: Bool, flags: UInt8)? {
        guard let flags = payload.first else { return nil }
        return (flags & voicePromptsBit != 0, flags)
    }

    /// The reason of an Error frame.
    static func errorCode(_ payload: [UInt8]) -> UInt8? { payload.first }
}
