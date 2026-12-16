//
//  SoundcoreModels.swift
//  OpenSoundLink
//
//  What differs between Soundcore models: where each value sits in the state
//  reply (`01 01`), the battery scale, the sound-mode group and how its bytes
//  map to noise-control choices, and the equalizer. The buds describe none of
//  this, so it comes from a table. A model not in the table gets its firmware
//  version and nothing else: offsets and noise-control bytes are never guessed.
//
//  Each entry's layout is OpenSCQ30's parser for that model
//  (github.com/Oppzippy/OpenSCQ30, GPL-3.0-or-later, Copyright Kyle
//  Scheuing, lib/src/devices/soundcore/<model>), checked against a state
//  packet recorded from that model in OpenSCQ30's tests (the unit tests here
//  replay those packets). docs/multi-brand.md lists the evidence per model.
//
//  Foundation-only.
//

import Foundation

struct SoundcoreEqualizerPreset: Equatable {
    var id: UInt16
    var name: String
    /// The 8 shown bands, tenths of a dB (100 Hz … 12.8 kHz).
    var bands: [Int]
}

/// How the battery sits in the state reply.
enum SoundcoreBatteryKind: Equatable {
    /// Headphones: level, charging.
    case single
    /// Headphones: level only (charging comes from the `01 04` push).
    case singleLevel
    /// Earbuds: left, right, left charging, right charging.
    case dual
}

/// The sound-mode group (`06 01` / `06 81`) of a model. Byte 0 is the same on
/// every model: 0 noise cancelling, 1 transparency, 2 normal (off).
struct SoundcoreNoiseLayout: Equatable {
    /// Bytes in the group.
    var length: Int
    /// The noise-cancelling mode byte (0 manual, 1 adaptive, …), if any.
    var ancModeIndex: Int?
    /// The model has an adaptive ANC mode (value 1 at `ancModeIndex`).
    var offersAdaptive: Bool
    /// Manual strength in the high nibble of byte 1 as weak 1 / moderate 2 /
    /// strong 3 (Space A40), offered as light / medium / deep.
    var namedLevels: Bool
    /// The buds take a noise-cancelling sub-field only while noise
    /// cancelling is already on (OpenSCQ30 `MigrationSteps`): a change from
    /// another mode is sent in two steps.
    var enforced: Bool

    static let modeNoiseCancelling: UInt8 = 0
    static let modeTransparency: UInt8 = 1
    static let modeNormal: UInt8 = 2
    static let ancManual: UInt8 = 0
    static let ancAdaptive: UInt8 = 1

    /// The choices to offer, in display order.
    var options: [HeadsetNoiseSelection] {
        var out: [HeadsetNoiseSelection] = [.off, .transparency, .noiseCancelling]
        if namedLevels {
            out += [HeadsetNoiseLevel.light, .medium, .deep].map { HeadsetNoiseSelection(.noiseCancelling, level: $0) }
        }
        if offersAdaptive { out.append(HeadsetNoiseSelection(.noiseCancelling, level: .automatic)) }
        return out
    }

    /// The choice a reported group means. Unknown values give nil.
    func selection(for group: [UInt8]) -> HeadsetNoiseSelection? {
        guard group.count == length else { return nil }
        switch group[0] {
        case Self.modeNormal: return .off
        case Self.modeTransparency: return .transparency
        case Self.modeNoiseCancelling:
            guard let index = ancModeIndex else { return .noiseCancelling }
            if offersAdaptive, group[index] == Self.ancAdaptive {
                return HeadsetNoiseSelection(.noiseCancelling, level: .automatic)
            }
            if namedLevels, group[index] == Self.ancManual {
                switch group[1] >> 4 {
                case 1: return HeadsetNoiseSelection(.noiseCancelling, level: .light)
                case 2: return HeadsetNoiseSelection(.noiseCancelling, level: .medium)
                case 3: return HeadsetNoiseSelection(.noiseCancelling, level: .deep)
                default: break
                }
            }
            // Manual at an unnamed strength, or another sub-mode (Liberty 4
            // NC transport): noise cancelling, no level.
            return .noiseCancelling
        default:
            return nil
        }
    }

    /// The groups to send, in order, to go from `current` to `selection`.
    /// Bytes this choice doesn't own are kept as the buds reported them.
    /// Plain noise cancelling means manual on models with an ANC mode byte.
    func writes(from current: [UInt8], to selection: HeadsetNoiseSelection) -> [[UInt8]] {
        guard current.count == length, options.contains(selection) else { return [] }
        var target = current
        switch selection.mode {
        case .off: target[0] = Self.modeNormal
        case .transparency: target[0] = Self.modeTransparency
        case .noiseCancelling:
            target[0] = Self.modeNoiseCancelling
            if let index = ancModeIndex {
                target[index] = selection.level == .automatic ? Self.ancAdaptive : Self.ancManual
            }
            if namedLevels, let strength = Self.strength(selection.level) {
                target[1] = strength << 4 | (current[1] & 0x0F)
            }
        case .adaptive:
            return []
        }
        guard target != current else { return [target] }
        if enforced, target[0] != current[0], target[0] == Self.modeNoiseCancelling {
            var first = current
            first[0] = target[0]
            if first != target { return [first, target] }
        }
        return [target]
    }

    private static func strength(_ level: HeadsetNoiseLevel?) -> UInt8? {
        switch level {
        case .light: return 1
        case .medium: return 2
        case .deep: return 3
        default: return nil
        }
    }
}

struct SoundcoreEqualizerLayout: Equatable {
    /// Offset of the preset id (u16 LE) in the state; the bands follow.
    var stateOffset: Int
    var channels: Int
    var bands: Int
    var presets: [SoundcoreEqualizerPreset]
}

/// One model number of a table entry: the serial prefix the buds report, the
/// name to show, and the model suffix of its vendor service UUID.
struct SoundcoreModelVariant: Equatable {
    /// "3936": the serial number starts with it.
    var number: String
    var name: String

    /// "A3936".
    var modelID: String { "A" + number }
    /// "B3936": the last 5 hex digits of the vendor service UUID.
    var serviceSuffix: String { "B" + number }
}

struct SoundcoreModel: Equatable {
    var variants: [SoundcoreModelVariant]
    var form: HeadsetForm
    /// The state reply must be at least this long.
    var minimumStateLength: Int
    var battery: SoundcoreBatteryKind
    var batteryOffset: Int
    /// Levels are 0 … batteryScale.
    var batteryScale: Int
    /// The case battery: offset and scale. Read only when the reply is long
    /// enough (it's optional on the Life P3).
    var chargingCase: (offset: Int, scale: Int)?
    var firmwareOffset: Int
    /// 1 (headphones) or 2 (earbuds) 5-character versions.
    var firmwareCount: Int
    var serialOffset: Int
    var noiseOffset: Int?
    var noise: SoundcoreNoiseLayout?
    /// nil = the equalizer isn't offered (its write carries the HearID block:
    /// phase 2).
    var equalizer: SoundcoreEqualizerLayout?

    static func == (lhs: SoundcoreModel, rhs: SoundcoreModel) -> Bool {
        lhs.variants == rhs.variants
    }

    func variant(number: String) -> SoundcoreModelVariant? {
        variants.first { $0.number == number }
    }
}

/// What a state reply says, decoded with one model's layout.
struct SoundcoreState: Equatable {
    var serial: String
    var firmware: String?
    var single: HeadsetBattery?
    var left: HeadsetBattery?
    var right: HeadsetBattery?
    var chargingCase: HeadsetBattery?
    var noiseGroup: [UInt8]?
    /// The preset id; `0xFEFE` is a custom curve.
    var equalizerPresetID: UInt16?

    init?(body: [UInt8], model: SoundcoreModel) {
        guard body.count >= model.minimumStateLength,
              let serial = SoundcoreReply.serialNumber(Array(body[model.serialOffset..<(model.serialOffset + 16)])) else {
            return nil
        }
        self.serial = serial
        let fwLength = 5 * model.firmwareCount
        firmware = SoundcoreReply.firmwareVersion(Array(body[model.firmwareOffset..<(model.firmwareOffset + fwLength)]))
        let at = model.batteryOffset
        let scale = model.batteryScale
        switch model.battery {
        case .single:
            single = Self.battery(body[at], scale: scale, charging: body[at + 1] == 1)
        case .singleLevel:
            single = Self.battery(body[at], scale: scale, charging: false)
        case .dual:
            left = Self.battery(body[at], scale: scale, charging: body[at + 2] == 1)
            right = Self.battery(body[at + 1], scale: scale, charging: body[at + 3] == 1)
        }
        if let caseLayout = model.chargingCase, body.count > caseLayout.offset {
            chargingCase = Self.battery(body[caseLayout.offset], scale: caseLayout.scale, charging: false)
        }
        if let offset = model.noiseOffset, let noise = model.noise {
            noiseGroup = Array(body[offset..<(offset + noise.length)])
        }
        if let eq = model.equalizer {
            equalizerPresetID = UInt16(body[eq.stateOffset]) | UInt16(body[eq.stateOffset + 1]) << 8
        }
    }

    /// A raw level as a battery; nil when it's beyond the scale (unknown).
    static func battery(_ raw: UInt8, scale: Int, charging: Bool) -> HeadsetBattery? {
        guard scale > 0, Int(raw) <= scale else { return nil }
        return HeadsetBattery(level: Int(raw) * 100 / scale, isCharging: charging)
    }
}

enum SoundcoreModelCatalog {

    /// OpenSCQ30 `common_settings` presets (the 8 shown bands).
    static let commonPresets: [SoundcoreEqualizerPreset] = [
        .init(id: 0, name: "Soundcore Signature", bands: [0, 0, 0, 0, 0, 0, 0, 0]),
        .init(id: 1, name: "Acoustic", bands: [40, 10, 20, 20, 40, 40, 40, 20]),
        .init(id: 2, name: "Bass Booster", bands: [40, 30, 10, 0, 0, 0, 0, 0]),
        .init(id: 3, name: "Bass Reducer", bands: [-40, -30, -10, 0, 0, 0, 0, 0]),
        .init(id: 4, name: "Classical", bands: [30, 30, -20, -20, 0, 20, 30, 40]),
        .init(id: 5, name: "Podcast", bands: [-30, 20, 40, 40, 30, 20, 0, -20]),
        .init(id: 6, name: "Dance", bands: [20, -30, -10, 10, 20, 20, 10, -30]),
        .init(id: 7, name: "Deep", bands: [20, 10, 30, 30, 20, -20, -40, -50]),
        .init(id: 8, name: "Electronic", bands: [30, 20, -20, 20, 10, 20, 30, 30]),
        .init(id: 9, name: "Flat", bands: [-20, -20, -10, 0, 0, 0, -20, -20]),
        .init(id: 10, name: "Hip-Hop", bands: [20, 30, -10, -10, 20, -10, 20, 30]),
        .init(id: 11, name: "Jazz", bands: [20, 20, -20, -20, 0, 20, 30, 40]),
        .init(id: 12, name: "Latin", bands: [0, 0, -20, -20, -20, 0, 30, 50]),
        .init(id: 13, name: "Lounge", bands: [-10, 20, 40, 30, 0, -20, 20, 10]),
        .init(id: 14, name: "Piano", bands: [0, 30, 30, 20, 40, 50, 30, 40]),
        .init(id: 15, name: "Pop", bands: [-10, 10, 30, 30, 10, -10, -20, -30]),
        .init(id: 16, name: "R&B", bands: [60, 20, -20, -20, 20, 30, 30, 40]),
        .init(id: 17, name: "Rock", bands: [30, 20, -10, -10, 10, 30, 30, 30]),
        .init(id: 18, name: "Small Speakers", bands: [40, 30, 10, 0, -20, -30, -40, -40]),
        .init(id: 19, name: "Spoken Word", bands: [-30, -20, 10, 20, 20, 10, 0, -30]),
        .init(id: 20, name: "Treble Booster", bands: [-20, -20, -20, -10, 10, 20, 20, 40]),
        .init(id: 21, name: "Treble Reducer", bands: [0, 0, 0, -20, -30, -40, -40, -60]),
    ]

    /// The id of a custom curve in the state and in writes.
    static let customPresetID: UInt16 = 0xFEFE

    /// Life Q30 (A3028; Life Tune A3029 shares the layout). OpenSCQ30 a3028;
    /// recorded packets: GitHub issue #141 and Flathub issue #34. Battery,
    /// charging; EQ 1 × 8 with a plain write; modes: OpenSCQ30 `SoundModes`
    /// (byte 1 is transport / outdoor / indoor, not a strength).
    static let lifeQ30 = SoundcoreModel(
        variants: [.init(number: "3028", name: "Soundcore Life Q30"),
                   .init(number: "3029", name: "Soundcore Life Tune")],
        form: .overEar, minimumStateLength: 60,
        battery: .single, batteryOffset: 0, batteryScale: 5, chargingCase: nil,
        firmwareOffset: 39, firmwareCount: 1, serialOffset: 44,
        noiseOffset: 35,
        noise: SoundcoreNoiseLayout(length: 4, ancModeIndex: nil, offersAdaptive: false, namedLevels: false, enforced: false),
        equalizer: SoundcoreEqualizerLayout(stateOffset: 2, channels: 1, bands: 8, presets: commonPresets))

    /// Space Q45 (A3040). OpenSCQ30 a3040; recorded packet in its tests
    /// ("known good"). Battery level only; modes: 6 bytes, ANC mode at 3
    /// (manual / adaptive), manual strength 1–5 in byte 1's high nibble
    /// (kept, not offered), enforced. EQ write carries HearID: not offered.
    static let spaceQ45 = SoundcoreModel(
        variants: [.init(number: "3040", name: "Soundcore Space Q45")],
        form: .overEar, minimumStateLength: 55,
        battery: .singleLevel, batteryOffset: 0, batteryScale: 5, chargingCase: nil,
        firmwareOffset: 2, firmwareCount: 1, serialOffset: 7,
        noiseOffset: 49,
        noise: SoundcoreNoiseLayout(length: 6, ancModeIndex: 3, offersAdaptive: true, namedLevels: false, enforced: true),
        equalizer: nil)

    /// Space A40 (A3936). OpenSCQ30 a3936; recorded packets: its "known good"
    /// test and GitHub issue #157; QuickBuds reports it working on hardware.
    /// Modes: 6 bytes, ANC mode at 3 (manual / adaptive), manual strength
    /// weak / moderate / strong (1–3) in byte 1's high nibble. Case 0–10.
    static let spaceA40 = SoundcoreModel(
        variants: [.init(number: "3936", name: "Soundcore Space A40")],
        form: .earbuds, minimumStateLength: 125,
        battery: .dual, batteryOffset: 2, batteryScale: 5, chargingCase: (124, 10),
        firmwareOffset: 6, firmwareCount: 2, serialOffset: 16,
        noiseOffset: 117,
        noise: SoundcoreNoiseLayout(length: 6, ancModeIndex: 3, offersAdaptive: true, namedLevels: true, enforced: false),
        equalizer: nil)

    /// Liberty 4 NC (A3947). OpenSCQ30 a3947; recorded packet in its tests
    /// ("known good"). Modes: 7 bytes, ANC mode at 3 (manual / adaptive /
    /// transport), manual strength 1–5 (kept, not offered), enforced. Case 0–5.
    static let liberty4NC = SoundcoreModel(
        variants: [.init(number: "3947", name: "Soundcore Liberty 4 NC")],
        form: .earbuds, minimumStateLength: 140,
        battery: .dual, batteryOffset: 2, batteryScale: 5, chargingCase: (139, 5),
        firmwareOffset: 6, firmwareCount: 2, serialOffset: 16,
        noiseOffset: 126,
        noise: SoundcoreNoiseLayout(length: 7, ancModeIndex: 3, offersAdaptive: true, namedLevels: false, enforced: true),
        equalizer: nil)

    /// Life P3 (A3939) and Life Note 3 (A3933), one OpenSCQ30 module (a3933);
    /// recorded packet from a Life P3 in its tests. Modes: OpenSCQ30
    /// `SoundModes`. EQ 2 × 10 with a plain write. Case 0–5 (optional tail).
    static let lifeP3 = SoundcoreModel(
        variants: [.init(number: "3939", name: "Soundcore Life P3"),
                   .init(number: "3933", name: "Soundcore Life Note 3")],
        form: .earbuds, minimumStateLength: 120,
        battery: .dual, batteryOffset: 2, batteryScale: 5, chargingCase: (125, 5),
        firmwareOffset: 6, firmwareCount: 2, serialOffset: 16,
        noiseOffset: 116,
        noise: SoundcoreNoiseLayout(length: 4, ancModeIndex: nil, offersAdaptive: false, namedLevels: false, enforced: false),
        equalizer: SoundcoreEqualizerLayout(stateOffset: 32, channels: 2, bands: 10, presets: commonPresets))

    static let all: [SoundcoreModel] = [lifeQ30, spaceQ45, spaceA40, liberty4NC, lifeP3]

    /// The table entry and variant for a model number ("3936").
    static func model(number: String) -> (SoundcoreModel, SoundcoreModelVariant)? {
        for model in all { if let variant = model.variant(number: number) { return (model, variant) } }
        return nil
    }

    /// A hint before the state arrives: the vendor service UUID's suffix
    /// ("B3936"), then the exact Bluetooth name.
    static func hint(name: String, serviceUUIDs: [String]) -> (SoundcoreModel, SoundcoreModelVariant)? {
        for uuid in serviceUUIDs {
            guard let suffix = SoundcoreProtocol.modelSuffix(ofServiceUUID: uuid), suffix.hasPrefix("B") else { continue }
            if let match = model(number: String(suffix.dropFirst())) { return match }
        }
        let lower = name.lowercased()
        for model in all {
            if let variant = model.variants.first(where: { $0.name.lowercased() == lower }) { return (model, variant) }
        }
        return nil
    }

    /// Identifies a state reply by the serial number each layout puts where
    /// it expects one. `preferred` is tried first. nil = no table entry fits.
    static func identify(stateBody body: [UInt8], preferred: SoundcoreModel? = nil)
        -> (SoundcoreModel, SoundcoreModelVariant, SoundcoreState)? {
        let candidates = (preferred.map { [$0] } ?? []) + all.filter { $0 != preferred }
        for model in candidates {
            guard let state = SoundcoreState(body: body, model: model),
                  let number = SoundcoreReply.modelNumber(fromSerial: state.serial),
                  let variant = model.variant(number: number) else { continue }
            return (model, variant, state)
        }
        return nil
    }
}
