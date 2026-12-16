//
//  SamsungCommands.swift
//  OpenSoundLink
//
//  Message ids, request payloads and decoders for the Galaxy Buds protocol.
//  Every byte layout here has a unit test
//  (Tests/HeadsetCoreTests/SamsungCommandTests.swift), and the status
//  decoder is tested against frames captured from real buds.
//
//  Ported from GalaxyBudsClient (github.com/timschneeb/GalaxyBudsClient,
//  GPL-3.0): SppMessageEnums.cs, the encoders, StatusUpdateDecoder.cs,
//  ExtendedStatusUpdateDecoder.cs, AcknowledgementDecoder.cs and its test
//  captures. The letters in brackets name the sources that agree on a
//  layout: C GalaxyBudsClient, G Gadgetbridge (AGPL-3.0, documentation
//  only), L BudsLink (GPL-3.0), Q QuickBuds' SAMSUNG-PROTOCOL.md (GPL-3.0),
//  X a frame captured from real buds (GalaxyBudsClient's test data).
//
//  Foundation-only.
//

import Foundation

// MARK: - Message ids

/// One byte. The same id is used both ways: the phone writes `0x78` and the
/// buds acknowledge with `0x42 78 <value>`.
enum SamsungMessage {
    /// Buds → phone: `<id> <values…>`, the answer to most writes. [C L Q]
    static let acknowledgement: UInt8 = 0x42
    /// Buds → phone: `<id> <result>`, 0 = success. [C Q]
    static let response: UInt8 = 0x51
    /// Buds → phone: batteries, placement, case, charging. [C G L Q X]
    static let statusUpdate: UInt8 = 0x60
    /// Buds → phone: everything, laid out per model. An empty `0x61` from
    /// the phone asks for it [L]; the buds also push it on connect and on
    /// changes. [C G L Q X]
    static let extendedStatus: UInt8 = 0x61
    /// Buds → phone: `<mode>`. [C L Q]
    static let noiseControlsUpdate: UInt8 = 0x77
    /// Phone → buds: `<mode>` (Buds Pro and later). [C G L Q]
    static let noiseControls: UInt8 = 0x78
    /// Phone → buds: `<0|1>` (Buds+). [C G L Q]
    static let setAmbientMode: UInt8 = 0x80
    /// Buds → phone: `<0|1>`. [C L Q]
    static let ambientModeUpdated: UInt8 = 0x81
    /// Phone → buds: `<0 low|1 high>` (Buds Pro, Buds FE). [C G L]
    static let noiseReductionLevel: UInt8 = 0x83
    /// Phone → buds: `<preset>`. [C G Q]; BudsLink has 0x56, a slip.
    static let equalizer: UInt8 = 0x86
    /// Phone → buds: `01 <client type> <Android SDK>`, after the first status. [C L Q]
    static let managerInfo: UInt8 = 0x88
    /// Phone → buds: `<1 locked|0>` (Buds+, Live, Pro). [C G L]
    static let lockTouchpad: UInt8 = 0x90
    /// Buds → phone: `<1 locked|0>`. [C Q]
    static let touchUpdated: UInt8 = 0x91
    /// Phone → buds: `<0|1>` ANC (Buds Live). [C G L Q]
    static let setNoiseReduction: UInt8 = 0x98
    /// Buds → phone: `<0|1>`. [C L Q]
    static let noiseReductionModeUpdate: UInt8 = 0x9B
}

/// The noise-control mode byte of `0x78`, `0x77` and the status. [C G L Q]
enum SamsungNoiseValue {
    static let off: UInt8 = 0
    static let noiseReduction: UInt8 = 1
    static let ambientSound: UInt8 = 2
    /// Buds4 generation in GalaxyBudsClient's feature table. [C]
    static let adaptive: UInt8 = 3
}

/// The noise-reduction level of `0x83` and the status. [C G L]
enum SamsungNoiseLevelValue {
    static let low: UInt8 = 0
    static let high: UInt8 = 1
}

/// Where a bud is: the placement nibble of the status. [C L Q X]
enum SamsungPlacement {
    static let disconnected: UInt8 = 0
    static let wearing: UInt8 = 1
    static let idle: UInt8 = 2
    static let inCase: UInt8 = 3
    static let closedCase: UInt8 = 4

    /// Worn, not worn, or not known (the bud isn't connected).
    static func inEar(_ placement: UInt8) -> Bool? {
        switch placement {
        case disconnected: return nil
        case wearing: return true
        default: return false
        }
    }
}

// MARK: - Requests

enum SamsungRequest {
    /// An empty `0x61`: asks for the extended status. [L]
    static func extendedStatus() -> (UInt8, [UInt8]) { (SamsungMessage.extendedStatus, []) }

    /// `01 01 22`: version 1, client type 1, Android SDK 34, what
    /// GalaxyBudsClient and BudsLink send on every platform. [C L]
    static func managerInfo() -> (UInt8, [UInt8]) { (SamsungMessage.managerInfo, [0x01, 0x01, 0x22]) }

    static func setNoiseControls(_ mode: UInt8) -> (UInt8, [UInt8]) { (SamsungMessage.noiseControls, [mode]) }

    static func setAmbientMode(_ on: Bool) -> (UInt8, [UInt8]) { (SamsungMessage.setAmbientMode, [on ? 1 : 0]) }

    static func setNoiseReduction(_ on: Bool) -> (UInt8, [UInt8]) { (SamsungMessage.setNoiseReduction, [on ? 1 : 0]) }

    static func setNoiseReductionLevel(_ level: UInt8) -> (UInt8, [UInt8]) {
        (SamsungMessage.noiseReductionLevel, [level])
    }

    /// `<preset>`: 0 off, 1 Bass boost … 5 Treble boost (GalaxyBudsClient
    /// sends preset + 1, or 0 when the EQ is off).
    static func setEqualizer(_ preset: UInt8) -> (UInt8, [UInt8]) { (SamsungMessage.equalizer, [preset]) }

    /// The one-byte lock of the Buds+, Live and Pro.
    static func lockTouchpad(_ locked: Bool) -> (UInt8, [UInt8]) { (SamsungMessage.lockTouchpad, [locked ? 1 : 0]) }

    /// The message that confirms a write besides an acknowledgement: the
    /// buds report the new value with it.
    static func confirmingPush(for id: UInt8) -> UInt8? {
        switch id {
        case SamsungMessage.noiseControls: return SamsungMessage.noiseControlsUpdate
        case SamsungMessage.setAmbientMode: return SamsungMessage.ambientModeUpdated
        case SamsungMessage.setNoiseReduction: return SamsungMessage.noiseReductionModeUpdate
        case SamsungMessage.lockTouchpad: return SamsungMessage.touchUpdated
        default: return nil
        }
    }
}

// MARK: - Replies

/// Charging flags: bit 4 left, bit 2 right, bit 0 case. [C Q]
struct SamsungCharging: Equatable {
    var left: Bool
    var right: Bool
    var chargingCase: Bool

    init(left: Bool, right: Bool, chargingCase: Bool) {
        self.left = left
        self.right = right
        self.chargingCase = chargingCase
    }

    init(byte: UInt8) {
        self.init(left: byte & 0x10 != 0, right: byte & 0x04 != 0, chargingCase: byte & 0x01 != 0)
    }
}

/// What the head of `0x60` and `0x61` says on every model from the Buds+
/// on, plus the fields of the model's layout.
struct SamsungStatus: Equatable {
    var revision: UInt8
    /// Raw 0…100; 0 or above 100 means not known (the Buds+ capture has a
    /// case of 101, a worn pair with its case away reports 0).
    var leftRaw: UInt8
    var rightRaw: UInt8
    var caseRaw: UInt8
    /// High nibble left, low nibble right (`SamsungPlacement`).
    var placement: UInt8
    var charging: SamsungCharging?

    // Extended status only, from the model's layout (nil = not in it).
    var noiseMode: UInt8?
    var ambientOn: Bool?
    var noiseReductionOn: Bool?
    var noiseLevel: UInt8?
    var equalizer: UInt8?
    var touchLocked: Bool?

    var leftPlacement: UInt8 { placement >> 4 }
    var rightPlacement: UInt8 { placement & 0x0F }

    static func battery(_ raw: UInt8) -> Int? { (1...100).contains(raw) ? Int(raw) : nil }
}

enum SamsungReply {

    /// `0x60` (Buds+ and later): `<rev> <L> <R> <coupled> <main> <placement>
    /// <case> [<charging>]`. The charging byte counts only on models that
    /// report it, from `chargingMinRevision` of the extended status on. [C G L Q]
    static func status(_ payload: [UInt8], chargingFrom minRevision: Int?, extendedRevision: Int?) -> SamsungStatus? {
        guard payload.count >= 7 else { return nil }
        var status = SamsungStatus(revision: payload[0], leftRaw: payload[1], rightRaw: payload[2],
                                   caseRaw: payload[6], placement: payload[5])
        if let min = minRevision, let revision = extendedRevision, revision >= min, payload.count > 7 {
            status.charging = SamsungCharging(byte: payload[7])
        }
        return status
    }

    /// `0x61` (Buds+ and later): `<rev> <ear type> <L> <R> <coupled> <main>
    /// <placement> <case> …`, then the fields `layout` places. With no layout
    /// (a model not in the table) only the head is read. [C Q X]
    static func extendedStatus(_ payload: [UInt8], layout: SamsungStatusLayout?) -> SamsungStatus? {
        guard payload.count >= 8 else { return nil }
        var status = SamsungStatus(revision: payload[0], leftRaw: payload[2], rightRaw: payload[3],
                                   caseRaw: payload[7], placement: payload[6])
        guard let layout = layout else { return status }
        func byte(_ offset: Int?) -> UInt8? {
            guard let offset = offset, offset < payload.count else { return nil }
            return payload[offset]
        }
        status.noiseMode = byte(layout.noiseModeOffset)
        status.ambientOn = byte(layout.ambientOnOffset).map { $0 == 1 }
        status.noiseReductionOn = byte(layout.noiseReductionOnOffset).map { $0 == 1 }
        status.noiseLevel = byte(layout.noiseLevelOffset)
        status.equalizer = byte(layout.equalizerOffset)
        status.touchLocked = byte(layout.touchLockOffset).map { $0 == 1 }
        if let min = layout.chargingMinRevision, Int(status.revision) >= min,
           let charging = byte(layout.chargingOffset) {
            status.charging = SamsungCharging(byte: charging)
        }
        return status
    }

    /// `0x42`: the id it answers and the values in force after the write.
    static func acknowledgement(_ payload: [UInt8]) -> (id: UInt8, values: [UInt8])? {
        guard let id = payload.first else { return nil }
        return (id, Array(payload.dropFirst()))
    }

    /// `0x51`: the id it answers and the result, 0 = success.
    static func response(_ payload: [UInt8]) -> (id: UInt8, result: UInt8)? {
        guard payload.count >= 2 else { return nil }
        return (payload[0], payload[1])
    }
}
