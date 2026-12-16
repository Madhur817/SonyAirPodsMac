//
//  SamsungModels.swift
//  OpenSoundLink
//
//  What differs between Galaxy Buds models: how they switch noise control,
//  whether they have ANC levels, where the extended status (`0x61`) puts
//  each field, and whether the touch lock is a single byte. The buds don't
//  describe this themselves, so it comes from a table keyed by the device
//  id in their SDP records (which survives renaming) and else by the
//  Bluetooth name.
//
//  The table holds only models with an extended status captured from real
//  buds (GalaxyBudsClient's test data), each checked against the layout.
//  It never guesses: a model that isn't in it still gets the bud and case
//  batteries and in-ear status from the status head every model shares,
//  but no charging flags and no noise-control, EQ or touch-lock control.
//  docs/multi-brand.md section 1d has the evidence for each entry.
//
//  Ported from GalaxyBudsClient (github.com/timschneeb/GalaxyBudsClient,
//  GPL-3.0): Model/Specifications/*DeviceSpec.cs, Model/Constants.cs
//  (DeviceIds) and ExtendedStatusUpdateDecoder.cs. Device ids cross-checked
//  with BudsLink's galaxyBudsDetector.js (GPL-3.0).
//
//  Foundation-only.
//

import Foundation

/// How a model switches noise control.
enum SamsungNoiseKind: Equatable {
    /// No noise control.
    case none
    /// Ambient sound on or off (`0x80`, status byte, push `0x81`): Buds+.
    case ambientToggle
    /// ANC on or off (`0x98`, status byte, push `0x9B`): Buds Live.
    case noiseReductionToggle
    /// One mode byte (`0x78`, status byte, push `0x77`): Buds Pro and later.
    case modes(adaptive: Bool)
}

/// Offsets into the extended status payload (`[0]` is the revision). nil =
/// not in this model's layout.
struct SamsungStatusLayout: Equatable {
    var noiseModeOffset: Int?
    var ambientOnOffset: Int?
    var noiseReductionOnOffset: Int?
    var noiseLevelOffset: Int?
    var equalizerOffset: Int?
    /// 1 = locked. Only the Buds+, Live and Pro have this byte; later models
    /// carry a gesture bit field, written with all its gestures.
    var touchLockOffset: Int?
    /// The charging byte in the extended status tail, read from
    /// `chargingMinRevision` on.
    var chargingOffset: Int?
    /// Also gates the charging byte of `0x60`. nil = no charging report.
    var chargingMinRevision: Int?
}

struct SamsungModel: Equatable {
    /// Samsung's model number.
    var code: String
    var name: String
    /// Device ids (model and colour) from the device-id service.
    var deviceIDs: [UInt16]
    /// A part of the Bluetooth name that identifies the model, compared
    /// without case. The longest matching part wins ("Buds2 Pro" over "Buds2").
    var namePart: String
    var noise: SamsungNoiseKind
    /// Low / high noise reduction (`0x83`).
    var hasNoiseLevels = false
    var layout: SamsungStatusLayout
    var equalizerPresets: [HeadsetEqualizerPreset] = SamsungModelCatalog.presets

    var hasTouchLock: Bool { layout.touchLockOffset != nil }

    /// The choices this model offers, in display order.
    var noiseOptions: [HeadsetNoiseSelection] {
        switch noise {
        case .none:
            return []
        case .ambientToggle:
            return [.transparency, .off]
        case .noiseReductionToggle:
            return [.noiseCancelling, .off]
        case .modes(let adaptive):
            var options: [HeadsetNoiseSelection] = [.noiseCancelling]
            if hasNoiseLevels {
                options += [HeadsetNoiseSelection(.noiseCancelling, level: .light),
                            HeadsetNoiseSelection(.noiseCancelling, level: .deep)]
            }
            options.append(.transparency)
            if adaptive { options.append(.adaptive) }
            options.append(.off)
            return options
        }
    }
}

enum SamsungModelCatalog {

    /// `0x86` ids, the same on every model from the Buds+ on: GalaxyBudsClient
    /// sends preset + 1 for its EqPresets (BassBoost 0 … TrebleBoost 4) and 0
    /// for "off". Higher ids (custom EQ on later models) show as "Custom".
    static let presets: [HeadsetEqualizerPreset] = [
        (0, "Off"), (1, "Bass Boost"), (2, "Soft"), (3, "Dynamic"), (4, "Clear"), (5, "Treble Boost")
    ].map { HeadsetEqualizerPreset(id: $0.0, name: $0.1) }

    /// Buds Live and later put these at the same offsets. [C Q X]
    private static func laterLayout(noiseMode: Int? = 12, noiseReductionOn: Int? = nil, noiseLevel: Int? = nil,
                                    touchLock: Int? = nil, charging: Int? = nil,
                                    chargingFrom: Int? = nil) -> SamsungStatusLayout {
        SamsungStatusLayout(noiseModeOffset: noiseMode, noiseReductionOnOffset: noiseReductionOn,
                            noiseLevelOffset: noiseLevel, equalizerOffset: 9, touchLockOffset: touchLock,
                            chargingOffset: charging, chargingMinRevision: chargingFrom)
    }

    static let models: [SamsungModel] = [
        // Ambient sound only. Capture: rev 13. [C G L Q X]
        SamsungModel(code: "SM-R175", name: "Galaxy Buds+", deviceIDs: Array(0x0102...0x010A),
                     namePart: "Galaxy Buds+", noise: .ambientToggle,
                     layout: SamsungStatusLayout(ambientOnOffset: 8, equalizerOffset: 11, touchLockOffset: 12)),
        // ANC on / off, no ambient byte. Capture: rev 9. [C G L Q X]
        SamsungModel(code: "SM-R180", name: "Galaxy Buds Live", deviceIDs: Array(0x0116...0x011C),
                     namePart: "Buds Live", noise: .noiseReductionToggle,
                     layout: laterLayout(noiseMode: nil, noiseReductionOn: 12, touchLock: 10)),
        // Off / ANC / ambient, ANC low or high. Capture: rev 10. [C G L Q X]
        SamsungModel(code: "SM-R190", name: "Galaxy Buds Pro", deviceIDs: Array(0x012A...0x012D),
                     namePart: "Buds Pro", noise: .modes(adaptive: false), hasNoiseLevels: true,
                     layout: laterLayout(noiseLevel: 24, touchLock: 10)),
        // Charging from status revision 10. Capture: rev 10. [C L Q X]
        SamsungModel(code: "SM-R177", name: "Galaxy Buds2", deviceIDs: Array(0x0139...0x0141) + [0x3801],
                     namePart: "Buds2", noise: .modes(adaptive: false),
                     layout: laterLayout(charging: 36, chargingFrom: 10)),
        // Charging from revision 11; tail offset 34 + 7 + 1 + 1. Capture: rev 13. [C L Q X]
        SamsungModel(code: "SM-R510", name: "Galaxy Buds2 Pro", deviceIDs: Array(0x0145...0x0148),
                     namePart: "Buds2 Pro", noise: .modes(adaptive: false),
                     layout: laterLayout(charging: 43, chargingFrom: 11)),
        // ANC low or high. GalaxyBudsClient calls its status tail approximate
        // (and the capture disagrees with it), so charging comes only from
        // `0x60`. Capture: rev 2. [C L Q X]
        SamsungModel(code: "SM-R400N", name: "Galaxy Buds FE", deviceIDs: [0x014A, 0x014B],
                     namePart: "Buds FE", noise: .modes(adaptive: false), hasNoiseLevels: true,
                     layout: laterLayout(noiseLevel: 24, chargingFrom: 0)),
        // Adaptive noise control (GalaxyBudsClient's Buds4 feature table, its
        // layout checked against the vendor app). Capture: rev 4. [C L Q X]
        SamsungModel(code: "SM-R640", name: "Galaxy Buds4 Pro", deviceIDs: [0x0167, 0x0168, 0x0169],
                     namePart: "Buds4 Pro", noise: .modes(adaptive: true),
                     layout: laterLayout(charging: 43, chargingFrom: 0))
    ]

    /// The model for a device id. An id the table doesn't know means an
    /// unknown model, even when the name matches one (the buds can be renamed).
    static func model(deviceID: UInt16) -> SamsungModel? {
        models.first { $0.deviceIDs.contains(deviceID) }
    }

    /// The name fallback, for buds whose SDP records aren't cached.
    static func model(bluetoothName name: String) -> SamsungModel? {
        let lower = name.lowercased()
        return models.filter { lower.contains($0.namePart.lowercased()) }
            .max { $0.namePart.count < $1.namePart.count }
    }

    /// The device id first, then the name.
    static func model(deviceName: String, serviceUUIDs: [String]) -> SamsungModel? {
        if let id = SamsungProtocol.deviceID(in: serviceUUIDs) { return model(deviceID: id) }
        return model(bluetoothName: deviceName)
    }
}
