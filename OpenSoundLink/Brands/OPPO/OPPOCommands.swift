//
//  OPPOCommands.swift
//  OpenSoundLink
//
//  Command ids, request payloads and reply decoders for the OPPO / OnePlus /
//  realme protocol. Every byte layout here has a unit test
//  (Tests/HeadsetCoreTests/OPPOCommandTests.swift).
//
//  Evidence for each layout is in QuickBuds docs/OPPO-PROTOCOL.md (sections
//  in brackets below); docs/multi-brand.md says which parts are captured on
//  real buds and which are only the vendor app's behaviour.
//
//  Foundation-only.
//

import Foundation

// MARK: - Command ids

/// Command classes: 01xx query (reply 81xx), 02xx events and pushes, 04xx
/// write (reply 84xx), 05xx requests from the buds. [§4]
enum OPPOCommand {
    static let handshake: UInt16 = 0x0100          // → command bitmap [§5]
    static let productID: UInt16 = 0x0103          // → 00 <id, 3 bytes LE> [§6]
    static let firmware: UInt16 = 0x0105           // → 00 <count> <"type,kind,version" triples> [§6]
    static let battery: UInt16 = 0x0106            // → 00 <count> (<part> <raw>)… [§13]
    static let wearing: UInt16 = 0x0109            // → [00] <count> (<part> <state>)… [§13]
    static let noiseControlQuery: UInt16 = 0x010C  // 01 01 → 00 01 01 <mode mask LE> [§14]
    static let equalizerQuery: UInt16 = 0x010F     // → 00 <preset id> [§17]
    static let featureQuery: UInt16 = 0x010D       // <count> <ids> → 00 <count> (<id> <value>)… [§16]
    static let gestureQuery: UInt16 = 0x0108       // → 00 <count> (<dev> <button> <act> <fn>)… [§15]

    static let offeredEvents: UInt16 = 0x0200      // → 00 <count> <codes> [§8]
    static let subscribeOne: UInt16 = 0x0201       // <code> [§8]
    static let push: UInt16 = 0x0204               // Seq FF, payload[0] = event [§10]
    static let subscribe: UInt16 = 0x0205          // <count> <codes> [§8]

    static let noiseControlSet: UInt16 = 0x0404    // 01 01 <mask LE> → 84 04 <status> [§14]
    static let equalizerSet: UInt16 = 0x0406       // <preset id> → 84 06 <status> [§17]
    static let featureSet: UInt16 = 0x0403         // <id> <01|00> → 84 03 <status> [§16]
    static let gestureSet: UInt16 = 0x0401         // <count> (<dev> <button> <act> <fn>)… → 84 01 <status> [§15]
    /// Game sound type. Only its bitmap bit is used: buds that have it take
    /// low latency on switch `28` instead of `06`. [§16, §18]
    static let gameSound: UInt16 = 0x0423

    // Requests from the buds that must be answered [§11].
    static let timeRequest: UInt16 = 0x0500
    static let foregroundAppRequest: UInt16 = 0x050C
    static let capabilitiesRequest: UInt16 = 0x051C
    static let spatialModeRequest: UInt16 = 0x051D
    /// The buds report an EQ change (no answer expected) [§10].
    static let equalizerChanged: UInt16 = 0x0504
    /// The buds report changed switches: `<count> (<id> <value>)…` [§10].
    static let featureChanged: UInt16 = 0x0503

    /// Commands every model accepts, whatever its bitmap says. [§5]
    static let alwaysEnabled: Set<UInt16> = [0x0100, 0x0101, 0x0102, 0x0103, 0x0104,
                                             0x0106, 0x010B, 0x010D, 0x0F00, 0x0F03, 0x0F04]

    /// Bitmap bit that enables a command (only the ones this core sends). [§5]
    static let bitmapBit: [UInt16: Int] = [
        firmware: 0,
        battery: 1,
        gestureQuery: 3, gestureSet: 3,
        wearing: 4,
        featureSet: 7,
        noiseControlQuery: 8, noiseControlSet: 8,
        equalizerQuery: 10, equalizerSet: 10,
        subscribe: 22,
        gameSound: 49,
        0x0405: 9,   // fit test (decides push 04)
        0x040D: 19,  // hearing test (push 08)
        0x0412: 26   // personalised ANC (push 0B)
    ]
}

/// Push event codes (payload[0] of 0x0204). [§10]
enum OPPOEvent {
    static let battery: UInt8 = 0x01
    static let wearing: UInt8 = 0x02
    static let noiseControl: UInt8 = 0x03
    static let fitTest: UInt8 = 0x04
    static let gameMode: UInt8 = 0x05
    static let hearingTest: UInt8 = 0x08
    static let personalisedANC: UInt8 = 0x0B
    static let connectedDevicesInfo: UInt8 = 0xF2
}

/// Feature switch ids for `0x010D` / `0x0403` / `0x0503`. [§16]
enum OPPOFeature {
    /// Asked first in every status read; the vendor app ignores the value.
    static let firstQueried: UInt8 = 0x05
    /// Game mode; the apps call it Low latency mode. Not on models whose
    /// bitmap has `0x0423`: they use `lowLatencyMain`.
    static let lowLatency: UInt8 = 0x06
    /// Game mode's switch on buds whose bitmap has `0x0423` (HeyMelody writes
    /// and reads `28` there). [§16, QuickBuds `RowRules.gameModeId`]
    static let lowLatencyMain: UInt8 = 0x28

    /// The low latency switch for these buds: the model's own id when a
    /// capture proved one, else `28` when the bitmap has `0x0423`, else `06`.
    static func lowLatencyID(model: OPPOModel?, bitmap: OPPOCommandBitmap?) -> UInt8 {
        if let id = model?.lowLatencyFeatureID { return id }
        return bitmap?.allows(OPPOCommand.gameSound) == true ? lowLatencyMain : lowLatency
    }
}

/// Status byte of a write reply. 00 = accepted (not proof it was applied:
/// read the state back). [§3, §14]
enum OPPOWriteStatus {
    static let accepted: UInt8 = 0x00
    /// 0x0404 refused because no bud is in an ear.
    static let noBudInEar: UInt8 = 0x0E
}

// MARK: - Command bitmap

/// The 0x8100 reply: bit n enables a fixed list of commands. [§5]
struct OPPOCommandBitmap: Equatable {
    var bytes: [UInt8]

    /// From the 0x8100 payload (`00` then bytes, least significant bit first).
    init?(reply payload: [UInt8]) {
        guard payload.first == 0x00 else { return nil }
        bytes = Array(payload.dropFirst())
    }

    init(bytes: [UInt8]) { self.bytes = bytes }

    func isSet(_ bit: Int) -> Bool {
        let index = bit / 8
        guard bit >= 0, index < bytes.count else { return false }
        return bytes[index] & (1 << UInt8(bit % 8)) != 0
    }

    func allows(_ command: UInt16) -> Bool {
        if OPPOCommand.alwaysEnabled.contains(command) { return true }
        guard let bit = OPPOCommand.bitmapBit[command] else { return false }
        return isSet(bit)
    }
}

// MARK: - Requests

enum OPPORequest {
    static func handshake() -> (UInt16, [UInt8]) { (OPPOCommand.handshake, []) }
    static func productID() -> (UInt16, [UInt8]) { (OPPOCommand.productID, []) }
    static func firmware() -> (UInt16, [UInt8]) { (OPPOCommand.firmware, []) }
    static func battery() -> (UInt16, [UInt8]) { (OPPOCommand.battery, []) }
    static func wearing() -> (UInt16, [UInt8]) { (OPPOCommand.wearing, []) }
    static func offeredEvents() -> (UInt16, [UInt8]) { (OPPOCommand.offeredEvents, []) }
    /// Current noise-control mode: `010C 01 01`.
    static func noiseControlMode() -> (UInt16, [UInt8]) { (OPPOCommand.noiseControlQuery, [0x01, 0x01]) }
    static func equalizer() -> (UInt16, [UInt8]) { (OPPOCommand.equalizerQuery, []) }

    /// Events to subscribe to: 01 02 03 always, 04 / 08 / 0B when the bitmap
    /// enables their feature, keeping only what the buds offered (the vendor
    /// app registers exactly the offered list). Never drop 03: without it ANC
    /// changes made on the buds are silent. [§6, §8]
    static func eventCodes(bitmap: OPPOCommandBitmap?, offered: [UInt8]?) -> [UInt8] {
        var codes: [UInt8] = [OPPOEvent.battery, OPPOEvent.wearing, OPPOEvent.noiseControl]
        if let bitmap = bitmap {
            if bitmap.allows(0x0405) { codes.append(OPPOEvent.fitTest) }
            if bitmap.allows(0x040D) { codes.append(OPPOEvent.hearingTest) }
            if bitmap.allows(0x0412) { codes.append(OPPOEvent.personalisedANC) }
        }
        if let offered = offered, !offered.isEmpty {
            codes = codes.filter { offered.contains($0) }
        }
        return codes
    }

    /// `0205 <count> <codes>`, count first. (`01 01 02 02` would mean "count
    /// 1, battery only".)
    static func subscribe(_ codes: [UInt8]) -> (UInt16, [UInt8]) {
        (OPPOCommand.subscribe, [UInt8(codes.count)] + codes)
    }

    /// For buds without 0x0205 in their bitmap: one `0201 <code>` per event.
    static func subscribeOne(_ code: UInt8) -> (UInt16, [UInt8]) { (OPPOCommand.subscribeOne, [code]) }

    /// `0404 01 01 <mask LE>`: one bit, the fewest bytes that hold it, low
    /// byte first. Bit 11 (Adaptive on Buds 4) is `00 08`. [§14]
    static func setNoiseControl(bit: Int) -> (UInt16, [UInt8]) {
        precondition(bit >= 0 && bit < 32)
        let mask = UInt32(1) << UInt32(bit)
        var bytes: [UInt8] = []
        var rest = mask
        repeat {
            bytes.append(UInt8(rest & 0xFF))
            rest >>= 8
        } while rest > 0
        return (OPPOCommand.noiseControlSet, [0x01, 0x01] + bytes)
    }

    /// `0406 <preset id>`. [§17]
    static func setEqualizerPreset(_ id: UInt8) -> (UInt16, [UInt8]) { (OPPOCommand.equalizerSet, [id]) }

    /// `010D <count> <ids>`: read feature switches. Keep the list short: a
    /// long one drops some links (Enco Buds2). [§16]
    static func features(_ ids: [UInt8]) -> (UInt16, [UInt8]) {
        (OPPOCommand.featureQuery, [UInt8(ids.count)] + ids)
    }

    /// `0403 <id> <01|00>`: set a feature switch. [§16]
    static func setFeature(_ id: UInt8, on: Bool) -> (UInt16, [UInt8]) {
        (OPPOCommand.featureSet, [id, on ? 0x01 : 0x00])
    }

    /// `0108`: read the gesture table. [§15]
    static func gestures() -> (UInt16, [UInt8]) { (OPPOCommand.gestureQuery, []) }

    /// `0401 <count> (<dev> <button> <act> <fn>)…`. A bud's change goes back
    /// as the whole table, the other entries as last read; holding both buds
    /// is one entry (`04 01 04 <fn>`). [§15, §21.4]
    static func setGestures(_ entries: [OPPOGestureEntry]) -> (UInt16, [UInt8]) {
        precondition(entries.count <= 0xFF)
        return (OPPOCommand.gestureSet, [UInt8(entries.count)] + entries.flatMap { $0.bytes })
    }
}

/// One entry of the gesture table: which bud (`01` left, `02` right, `04`
/// both), which button group (`01` main, `06` on a call), which gesture
/// (`act`: 1 single, 2 double, 3 triple tap, 4 hold, 5 slide, 6 long hold)
/// and the function bound to it. [§15]
struct OPPOGestureEntry: Equatable {
    var device: UInt8
    var button: UInt8
    var action: UInt8
    var function: UInt8

    static let left: UInt8 = 0x01
    static let right: UInt8 = 0x02
    static let bothBuds: UInt8 = 0x04
    static let mainButton: UInt8 = 0x01
    static let onCallButton: UInt8 = 0x06

    var bytes: [UInt8] { [device, button, action, function] }
}

// MARK: - Replies and pushes

enum OPPOReply {

    /// Product id from `0x8103`: `00 b0 b1 b2 [extra]`, little endian, shown
    /// as six hex digits (`00 14 54 06` → "065414"). Colour variants fold
    /// into one id. [§6, §21.1]
    static func productID(_ payload: [UInt8]) -> String? {
        guard payload.count >= 4, payload[0] == 0x00 else { return nil }
        let value = Int(payload[1]) | Int(payload[2]) << 8 | Int(payload[3]) << 16
        let id = String(format: "%06X", value)
        return foldColourVariant(id)
    }

    static func foldColourVariant(_ id: String) -> String {
        switch id {
        case "100100", "100101", "100102": return "060414"
        case "100200", "100201", "100202": return "060814"
        case "108100", "108101", "108102": return "068414"
        case "108200", "108201", "108202": return "068814"
        default: return id
        }
    }

    /// Battery list from `0x8106` (`00 <count> …`) or push 01 (`<count> …`,
    /// event code already removed). Part 01 left, 02 right, 03 case;
    /// level = raw & 7F, charging = raw & 80. Level 0 means "not known" and
    /// is left out. nil = no valid list. [§13]
    static func batteries(_ list: [UInt8]) -> [(part: UInt8, battery: HeadsetBattery)]? {
        guard let count = list.first, count > 0, list.count >= 1 + 2 * Int(count) else { return nil }
        var result: [(UInt8, HeadsetBattery)] = []
        for i in 0..<Int(count) {
            let part = list[1 + 2 * i]
            let raw = list[2 + 2 * i]
            guard (1...3).contains(part) else { continue }
            let level = Int(raw & 0x7F)
            guard level > 0 else { continue }
            result.append((part, HeadsetBattery(level: level, isCharging: raw & 0x80 != 0)))
        }
        return result
    }

    static func batteryReply(_ payload: [UInt8]) -> [(part: UInt8, battery: HeadsetBattery)]? {
        guard payload.first == 0x00 else { return nil }
        return batteries(Array(payload.dropFirst()))
    }

    /// Wearing list: `<count> (<part> <state>)…`, with or without a status
    /// byte in front. State bit 1 = in the ear. [§13]
    static func wearing(_ payload: [UInt8]) -> [(part: UInt8, inEar: Bool)]? {
        func parse(_ list: ArraySlice<UInt8>) -> [(part: UInt8, inEar: Bool)]? {
            let l = Array(list)
            guard let count = l.first, count > 0, l.count >= 1 + 2 * Int(count) else { return nil }
            var result: [(UInt8, Bool)] = []
            for i in 0..<Int(count) {
                let part = l[1 + 2 * i]
                guard (1...3).contains(part) else { return nil }
                result.append((part, l[2 + 2 * i] & 0x02 != 0))
            }
            return result
        }
        if payload.first == 0x00, let withStatus = parse(payload.dropFirst()) { return withStatus }
        return parse(payload[...])
    }

    /// The noise-control mode mask from a `0x810C` reply (`00 01 01 <mask>`)
    /// or a push 03 (`01 01 <mask>` after the event code). Other forms
    /// (`02 <kind> <mask>` hold cycle, `04 01 <mask>` Smart's level) are not
    /// a mode and give nil. [§14]
    static func noiseControlMask(reply payload: [UInt8]) -> UInt32? {
        guard payload.first == 0x00 else { return nil }
        return noiseControlMask(push: Array(payload.dropFirst()))
    }

    static func noiseControlMask(push body: [UInt8]) -> UInt32? {
        guard body.count >= 3, body[0] == 0x01, body[1] == 0x01 else { return nil }
        return littleEndian(body[2...].prefix(4))
    }

    /// Smart (automatic) mode's chosen level: push 03 `04 01 <mask>`. [§14]
    static func automaticLevelMask(push body: [UInt8]) -> UInt32? {
        guard body.count >= 3, body[0] == 0x04, body[1] == 0x01 else { return nil }
        return littleEndian(body[2...].prefix(4))
    }

    /// Current EQ preset from `0x810F` (`00 <id>`). [§17]
    static func equalizerPreset(_ payload: [UInt8]) -> UInt8? {
        guard payload.count >= 2, payload[0] == 0x00 else { return nil }
        return payload[1]
    }

    /// Offered event codes from `0x8200` (`00 <count> <codes>`). [§8]
    static func offeredEvents(_ payload: [UInt8]) -> [UInt8]? {
        guard payload.count >= 2, payload[0] == 0x00 else { return nil }
        let count = Int(payload[1])
        return Array(payload.dropFirst(2).prefix(count))
    }

    /// Firmware from `0x8105`: `00 <count>` then UTF-8
    /// `deviceType,versionType,version` triples. The versions of type 2, in
    /// reply order, joined by dots (`138.138.105`). Realme repeats an already
    /// dotted version: keep the first. Unparseable text is returned as is. [§6]
    static func firmwareVersion(_ payload: [UInt8]) -> String? {
        guard payload.count > 2, payload[0] == 0x00 else { return nil }
        let text = String(decoding: payload.dropFirst(2).filter { $0 != 0 }, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard parts.count % 3 == 0 else { return text }
        var versions: [String] = []
        for i in stride(from: 0, to: parts.count, by: 3) where parts[i + 1] == "2" {
            let version = parts[i + 2]
            if version.contains(".") { return version }
            versions.append(version)
        }
        return versions.isEmpty ? text : versions.joined(separator: ".")
    }

    /// Feature switches from `0x810D` (`00 <count> (<id> <value>)…`). [§16]
    static func features(reply payload: [UInt8]) -> [(id: UInt8, value: UInt8)]? {
        guard payload.first == 0x00 else { return nil }
        return features(list: Array(payload.dropFirst()))
    }

    /// Feature switches from a `0x0503` report (`<count> (<id> <value>)…`,
    /// sometimes with one extra byte after the last pair). [§10]
    static func features(list: [UInt8]) -> [(id: UInt8, value: UInt8)]? {
        guard let count = list.first, list.count >= 1 + 2 * Int(count) else { return nil }
        return (0..<Int(count)).map { (list[1 + 2 * $0], list[2 + 2 * $0]) }
    }

    /// Game mode from push 05: `<state>`; on four OPPO ids `<x> <x> <state>`. [§10, §21.9]
    static func gameMode(push body: [UInt8], productID: String?) -> Bool? {
        let threeByte: Set<String> = ["062410", "062810", "063010", "063410"]
        if let id = productID, threeByte.contains(id) {
            return body.count >= 3 ? body[2] != 0 : nil
        }
        return body.first.map { $0 != 0 }
    }

    /// The gesture table from `0x8108`: `00 <count>` then `count` four-byte
    /// entries. A reply with no entries is no table (nil): a write is built
    /// from the last good one. [§15]
    static func gestures(_ payload: [UInt8]) -> [OPPOGestureEntry]? {
        guard payload.count >= 2, payload[0] == 0x00 else { return nil }
        let body = Array(payload.dropFirst(2))
        let count = min(Int(payload[1]), body.count / 4)
        guard count > 0 else { return nil }
        return (0..<count).map { i in
            OPPOGestureEntry(device: body[4 * i], button: body[4 * i + 1],
                             action: body[4 * i + 2], function: body[4 * i + 3])
        }
    }

    /// Status byte of a write reply (`84xx <status> …`).
    static func writeStatus(_ payload: [UInt8]) -> UInt8? { payload.first }

    private static func littleEndian(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        var value: UInt32 = 0
        for (i, byte) in bytes.enumerated() { value |= UInt32(byte) << UInt32(8 * i) }
        return value
    }
}

// MARK: - Readable diagnostics

/// Turns what the buds report into Activity-log text, so an owner's Copy
/// Diagnostics tells us what a model has (docs/multi-brand.md section 5).
enum OPPODescribe {
    /// Bitmap bits and the commands they enable. [§5]
    static let bitNames: [Int: String] = [
        0: "0105 firmware", 1: "0106 battery", 2: "0107", 3: "0108/0401 gestures", 4: "0109 wearing",
        5: "0400 find", 6: "0402", 7: "0403 feature switches", 8: "010C/0404 noise control",
        9: "0405 fit test", 10: "010F/0406 EQ", 11: "0407", 13: "0408", 14: "0409", 17: "0114 codec",
        19: "040D hearing test", 20: "040F", 21: "0410", 22: "0205 subscribe", 23: "0F00",
        25: "0411", 26: "0412 personalised ANC", 27: "0413 dual connection", 29: "040B", 30: "0415",
        49: "0423 game sound"
    ]

    static let eventNames: [UInt8: String] = [
        0x01: "battery", 0x02: "wearing", 0x03: "noise control", 0x04: "fit test", 0x05: "game mode",
        0x06: "dual connection devices", 0x08: "hearing test", 0x0B: "personalised ANC",
        0x0D: "related device", 0x0F: "public event", 0xF1: "gesture", 0xF2: "connected devices"
    ]

    static let featureNames: [UInt8: String] = [
        0x04: "wear detection", 0x05: "unknown", 0x06: "low latency", 0x07: "party mode",
        0x08: "auto-answer", 0x09: "enhance voices", 0x0B: "hearing profile", 0x11: "dual connection",
        0x18: "Hi-Res", 0x1A: "wind noise", 0x1B: "3D sound", 0x1D: "bass boost (BassWave)",
        0x26: "find phone", 0x28: "low latency (main switch)", 0x36: "virtual bass"
    ]

    static func bitmap(_ map: OPPOCommandBitmap) -> String {
        let bits = (0..<(map.bytes.count * 8)).filter { map.isSet($0) }
        let named = bits.map { bit in bitNames[bit].map { "\(bit) \($0)" } ?? "\(bit)" }
        return "command bitmap " + hex(map.bytes) + "; bits set: " + (named.isEmpty ? "none" : named.joined(separator: ", "))
    }

    static func events(_ codes: [UInt8]) -> String {
        "offered events: " + (codes.isEmpty ? "none" : codes.map { code in
            String(format: "%02X", code) + (eventNames[code].map { " \($0)" } ?? "")
        }.joined(separator: ", "))
    }

    static func features(_ pairs: [(id: UInt8, value: UInt8)]) -> String {
        "feature switches: " + (pairs.isEmpty ? "none" : pairs.map { pair in
            String(format: "%02X=%02X", pair.id, pair.value) + (featureNames[pair.id].map { " (\($0))" } ?? "")
        }.joined(separator: ", "))
    }

    /// The gesture table, readable: `left 01/02=01` is dev/button/act = fn.
    static func gestures(_ entries: [OPPOGestureEntry]) -> String {
        let devices: [UInt8: String] = [0x01: "left", 0x02: "right", 0x04: "both"]
        return "gesture table: " + entries.map { e in
            (devices[e.device] ?? String(format: "dev %02X", e.device))
                + String(format: " %02X/%02X=%02X", e.button, e.action, e.function)
        }.joined(separator: ", ")
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

// MARK: - Answers to the buds' own requests

/// Some firmwares reset the link when these go unanswered (Nord Buds 3 Pro
/// resets 3–5 s after connect without a time answer). An answer repeats the
/// request's Seq and sets bit 15 of its command. [§11]
enum OPPOAnswer {
    static func answer(to frame: OPPOFrame, now: Date) -> OPPOFrame? {
        let reply = frame.command | OPPOProtocol.replyBit
        switch frame.command {
        case OPPOCommand.timeRequest:
            let seconds = UInt32(clamping: Int64(now.timeIntervalSince1970))
            let le = [UInt8(seconds & 0xFF), UInt8((seconds >> 8) & 0xFF),
                      UInt8((seconds >> 16) & 0xFF), UInt8(seconds >> 24)]
            return OPPOFrame(command: reply, sequence: frame.sequence, payload: [0x00] + le)
        case OPPOCommand.foregroundAppRequest:
            return OPPOFrame(command: reply, sequence: frame.sequence, payload: [0x00, 0x01, 0x00])
        case OPPOCommand.capabilitiesRequest:
            return OPPOFrame(command: reply, sequence: frame.sequence, payload: [0x00, 0x00, 0x00])
        case OPPOCommand.spatialModeRequest:
            return OPPOFrame(command: reply, sequence: frame.sequence, payload: [0x01])
        case OPPOCommand.push where frame.payload.first == OPPOEvent.connectedDevicesInfo:
            return OPPOFrame(command: reply, sequence: frame.sequence, payload: [0x00, OPPOEvent.connectedDevicesInfo])
        default:
            return nil
        }
    }
}
