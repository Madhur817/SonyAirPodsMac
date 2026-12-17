//
//  OPPOModels.swift
//  OpenSoundLink
//
//  What differs between OPPO / OnePlus / realme models: the noise-control
//  bits and the EQ preset ids. The buds don't describe these themselves, so
//  they come from a table keyed by product id (and Bluetooth name).
//
//  The bit layouts are per model and must never be guessed: the Off bytes of
//  the Buds 4 turn ANC *on* on other models. A model not in this table gets
//  no noise-control or EQ control (battery, firmware and wearing still work).
//
//  Entries are facts from QuickBuds' docs/OPPO-PROTOCOL.md §14, §17, §21 and
//  its model list (github.com/spizganed/QuickBuds, GPL-3.0), which come from
//  captures on real buds or from the vendor apps' own model configuration.
//  `verifiedOnHardware` marks models whose noise-control writes an owner has
//  read back. The realme entries follow QuickBuds' models.json (checked
//  2026-12-15): its `ancModes` slots are the bits here (mode 1 Off, 2
//  Transparency, 3 Light, 8 Medium, 4 Deep, 5 noise cancelling, 7 Smart),
//  its realme `eqPresets` types 101-104 are ids 0-3 (realme Link's names),
//  and `confirmed: game` with `06` in `statusQuery` gives `hasLowLatency`
//  (on OnePlus and OPPO models too, for 1.4.0: `confirmed: game` alone, with
//  the switch id chosen from the bitmap as QuickBuds does). The `gestures`
//  rows (and `bothHold`, `oneButton`, `oldTrackBytes`) give the touch
//  controls (OPPOGestures.swift). docs/multi-brand.md lists the evidence.
//
//  Foundation-only.
//

import Foundation

/// One noise-control choice and its bits. The SET bit and the bits the buds
/// report differ: a report names a child of the mode that was set (Buds 4
/// reports Off as 0x0008, Transparency as 0x0100). [§14]
struct OPPONoiseOption: Equatable {
    var selection: HeadsetNoiseSelection
    /// The bit to send in `0404 01 01 <mask>`.
    var setBit: Int
    /// Bits that mean this choice in a report. Includes `setBit`.
    var reportBits: [Int]

    init(_ selection: HeadsetNoiseSelection, set setBit: Int, reports extra: [Int] = []) {
        self.selection = selection
        self.setBit = setBit
        self.reportBits = [setBit] + extra
    }
}

struct OPPOModel: Equatable {
    /// Six hex digits, as `OPPOReply.productID` returns them.
    var productID: String
    var name: String
    var form: HeadsetForm = .earbuds
    /// Display order. Empty = no noise control.
    var noiseOptions: [OPPONoiseOption] = []
    var equalizerPresets: [HeadsetEqualizerPreset] = []
    /// An owner confirmed noise-control writes by reading them back.
    var verifiedOnHardware = false
    /// Low latency (game mode): the model's owners confirmed it (QuickBuds
    /// `confirmed: game`). Shown once `0x810D` lists the switch. [§16, §21.9]
    var hasLowLatency = false
    /// The low latency switch id when a capture proved it (QuickBuds
    /// `gameId`); nil = by the bitmap (`OPPOFeature.lowLatencyID`).
    var lowLatencyFeatureID: UInt8? = nil
    /// Touch controls (QuickBuds' `gestures` rows); nil = none offered.
    var gestures: OPPOGestureLayout? = nil

    /// The option a report mask means: the first option (in table order)
    /// whose report bit is the lowest set bit that any option claims.
    /// nil = a value this table doesn't know.
    func noiseOption(forReport mask: UInt32) -> OPPONoiseOption? {
        guard mask != 0 else { return nil }
        for bit in 0..<32 where mask & (UInt32(1) << UInt32(bit)) != 0 {
            // Prefer a level over the generic "noise cancelling" entry that
            // shares its bit (realme: plain ANC and Deep are both bit 3).
            let matches = noiseOptions.filter { $0.reportBits.contains(bit) }
            if let level = matches.first(where: { $0.selection.level != nil }) { return level }
            if let first = matches.first { return first }
        }
        return nil
    }

    func noiseOption(for selection: HeadsetNoiseSelection) -> OPPONoiseOption? {
        noiseOptions.first { $0.selection == selection }
    }
}

enum OPPOModelCatalog {

    // MARK: Noise-control layouts

    /// OnePlus Buds 4 [§14 SET table, CAPTURE + FIRMWARE].
    private static let budsFourNoise: [OPPONoiseOption] = [
        OPPONoiseOption(.noiseCancelling, set: 1),
        OPPONoiseOption(.init(.noiseCancelling, level: .light), set: 6),
        OPPONoiseOption(.init(.noiseCancelling, level: .medium), set: 5),
        OPPONoiseOption(.init(.noiseCancelling, level: .deep), set: 4),
        OPPONoiseOption(.init(.noiseCancelling, level: .automatic), set: 7),
        OPPONoiseOption(.adaptive, set: 11),
        OPPONoiseOption(.transparency, set: 2, reports: [8, 9]),
        OPPONoiseOption(.off, set: 0, reports: [3])
    ]

    /// Same bits up to 0x200, no Adaptive (Buds Pro 3, Nord Buds 3 Pro,
    /// Nord Buds 4 Pro) [§14 FIRMWARE, model list].
    private static let budsFourNoNoiseAdaptive: [OPPONoiseOption] = budsFourNoise.filter { $0.selection.mode != .adaptive }

    /// Tree shape "Off 0, Transparency 1, Light 2, Deep 3" (Enco X, Buds Z2),
    /// plus "Smart 4" on the Buds Pro [§21.3 VENDOR].
    private static let flatNoise: [OPPONoiseOption] = [
        OPPONoiseOption(.init(.noiseCancelling, level: .light), set: 2),
        OPPONoiseOption(.init(.noiseCancelling, level: .deep), set: 3),
        OPPONoiseOption(.transparency, set: 1),
        OPPONoiseOption(.off, set: 0)
    ]
    private static let flatNoiseWithSmart: [OPPONoiseOption] =
        [OPPONoiseOption(.init(.noiseCancelling, level: .automatic), set: 4)] + flatNoise

    /// realme: the write and report tables are the same. Off 01, Transparency
    /// 02, Light 04, Deep and plain ANC 08, Medium 10, Smart 20 [§14 VENDOR;
    /// Air7 Pro TESTED].
    private static func realmeNoise(levels: [HeadsetNoiseLevel]) -> [OPPONoiseOption] {
        var options = [OPPONoiseOption(.noiseCancelling, set: 3)]
        let bits: [HeadsetNoiseLevel: Int] = [.light: 2, .medium: 4, .deep: 3, .automatic: 5]
        for level in levels { options.append(OPPONoiseOption(.init(.noiseCancelling, level: level), set: bits[level]!)) }
        options.append(OPPONoiseOption(.transparency, set: 1))
        options.append(OPPONoiseOption(.off, set: 0))
        return options
    }

    // MARK: EQ presets (0x0406 ids) [§17, §21.6]

    private static func presets(_ list: [(UInt8, String)]) -> [HeadsetEqualizerPreset] {
        list.map { HeadsetEqualizerPreset(id: $0.0, name: $0.1) }
    }
    private static let budsFourEQ = presets([(0, "Balanced"), (1, "Clear Vocals"), (2, "Bass")])
    private static let budsProEQ = presets([(0, "Balanced"), (1, "Bass"), (2, "Clear Vocals"), (3, "Bold")])
    private static let realmeEQ = presets([(0, "Nature Balance"), (1, "Bass Boost"), (2, "Clear Vocals"), (3, "Clear Bass")])

    private static let fullLevels: [HeadsetNoiseLevel] = [.light, .medium, .deep, .automatic]

    /// A realme model with realme Link's four EQ presets. `noise` nil = no
    /// noise control; `lowLatency` defaults to on (owners confirmed game
    /// mode); pass false where QuickBuds has no such confirmation.
    private static func realme(_ id: String, _ name: String, noise: [HeadsetNoiseLevel]? = nil,
                               lowLatency: Bool = true, verified: Bool = false,
                               gestures: OPPOGestureLayout? = nil) -> OPPOModel {
        OPPOModel(productID: id, name: name, noiseOptions: noise.map { realmeNoise(levels: $0) } ?? [],
                  equalizerPresets: realmeEQ, verifiedOnHardware: verified, hasLowLatency: lowLatency,
                  gestures: gestures)
    }

    // MARK: Touch controls (models.json `gestures`: code, options mask) [§21.4]

    private typealias G = OPPOGestureLayout
    /// Most realme buds with a noise-control hold: double tap (581: none,
    /// play/pause, next, voice assistant) and triple tap (8825: those plus
    /// volume up / down and game mode). Their hold is the noise cycle: not here.
    private static let realmeTapsWide = G([(2, 581), (3, 8825)])
    /// As above, triple tap without volume (8801).
    private static let realmeTapsNarrow = G([(2, 581), (3, 8801)])
    /// As above, triple tap with switch devices too (12921).
    private static let realmeTapsSwitch = G([(2, 581), (3, 12921)])
    /// realme Buds T110, T200 Lite, Air 3S: double tap, triple tap and hold,
    /// each with 637 (none, play/pause, previous, next, voice assistant,
    /// volume up / down), plus holding both buds.
    private static let realmeTapsAndHold = G([(2, 637), (3, 637), (4, 637)], bothHold: true)
    /// realme neckbands: one button, single / double / triple press and hold,
    /// each 8805 (none, play/pause, next, voice assistant, game mode).
    private static let realmeNeckband = G([(1, 8805), (2, 8805), (3, 8805), (4, 8805)], oneButton: true)

    // MARK: Table

    static let models: [OPPOModel] = [
        OPPOModel(productID: "065414", name: "OnePlus Buds 4",
                  noiseOptions: budsFourNoise, equalizerPresets: budsFourEQ, verifiedOnHardware: true,
                  hasLowLatency: true, gestures: G([(1, 516), (2, 8807), (3, 3154531), (5, 3584)])),
        OPPOModel(productID: "064414", name: "OnePlus Nord Buds 3 Pro",
                  noiseOptions: budsFourNoNoiseAdaptive,
                  equalizerPresets: presets([(3, "Balanced"), (4, "Clear Vocals"), (5, "Bass")]),
                  hasLowLatency: true, gestures: G([(1, 516), (2, 8807), (3, 8803), (6, 536)])),
        OPPOModel(productID: "060C14", name: "OnePlus Buds Pro",
                  noiseOptions: flatNoiseWithSmart, equalizerPresets: budsProEQ, gestures: G([(3, 33)])),
        OPPOModel(productID: "061014", name: "OnePlus Buds Z2",
                  noiseOptions: flatNoise, equalizerPresets: budsProEQ,
                  hasLowLatency: true, gestures: G([(1, 612), (2, 613), (3, 613), (6, 4608)])),
        OPPOModel(productID: "060414", name: "OnePlus Buds", gestures: G([(2, 101)], oldTrackBytes: true)),
        OPPOModel(productID: "060814", name: "OnePlus Buds Z", gestures: G([(2, 101)], oldTrackBytes: true)),
        OPPOModel(productID: "061410", name: "OPPO Enco X", noiseOptions: flatNoise,
                  gestures: G([(2, 612), (3, 515), (5, 3584), (6, 4608)])),
        // Reports 060C12 (the realme Buds Q2s id): matched by name first.
        OPPOModel(productID: "064810", name: "OPPO Enco Buds2", hasLowLatency: true,
                  gestures: G([(1, 516), (2, 8805), (3, 8801), (4, 536)])),
        // realme. Full = Light, Medium, Deep and Smart; LMD = no Smart; NC = one level.
        realme("064C12", "realme Buds Air7 Pro", noise: fullLevels, verified: true, gestures: realmeTapsNarrow),
        realme("061C12", "realme Buds Air 5 Pro", noise: fullLevels, lowLatency: false, gestures: realmeTapsWide),
        realme("063C12", "realme Buds T310", noise: [.light, .medium, .deep], gestures: realmeTapsWide),
        realme("062412", "realme Buds T300", noise: [], gestures: realmeTapsSwitch),
        realme("065452", "realme Buds T200", noise: [], gestures: realmeTapsWide),
        realme("065852", "realme Buds T200x", noise: [], gestures: G([(2, 637), (3, 8829)], bothHold: true)),
        realme("065052", "realme Buds T200 Lite", gestures: realmeTapsAndHold),
        realme("067052", "realme Buds T500", noise: [], gestures: realmeTapsWide),
        realme("066452", "realme Buds T500 Pro", noise: fullLevels, gestures: realmeTapsWide),
        realme("067452", "realme Buds T500 Pro Harry Potter Edition", noise: fullLevels, lowLatency: false,
               gestures: realmeTapsWide),
        realme("067852", "realme TechLife Buds T500 Pro", noise: fullLevels, lowLatency: false,
               gestures: realmeTapsWide),
        realme("062012", "realme Buds Air 5", noise: fullLevels, gestures: realmeTapsSwitch),
        realme("063412", "realme Buds Air6", noise: fullLevels, gestures: realmeTapsSwitch),
        realme("063012", "realme Buds Air6 Pro", noise: fullLevels, gestures: realmeTapsWide),
        realme("064812", "realme Buds Air7", noise: fullLevels, gestures: realmeTapsWide),
        realme("066812", "realme Buds Air8", noise: fullLevels, gestures: realmeTapsWide),
        realme("066C12", "realme Buds Air8 Pro", noise: fullLevels, gestures: realmeTapsNarrow),
        realme("063812", "realme Buds N1 Pro", noise: fullLevels, lowLatency: false, gestures: realmeTapsSwitch),
        realme("064012", "realme Buds N1", noise: [.light, .medium, .deep], lowLatency: false,
               gestures: realmeTapsWide),
        realme("050812", "realme Buds Wireless 3", noise: []),
        realme("050C12", "realme Buds Wireless 3 Neo", lowLatency: false, gestures: realmeNeckband),
        realme("051412", "realme Buds Wireless 5 ANC", noise: fullLevels, gestures: realmeNeckband),
        realme("051812", "realme Buds Wireless 6 Neo", lowLatency: false, gestures: realmeNeckband),
        realme("051C52", "realme Buds Wireless 6", lowLatency: false, gestures: realmeNeckband),
        realme("052052", "realme Buds Wireless 6 ANC", noise: fullLevels, lowLatency: false, gestures: realmeNeckband),
        realme("061012", "realme Buds Air 3S", lowLatency: false, gestures: realmeTapsAndHold),
        realme("065C12", "realme Buds Clip", lowLatency: false, gestures: realmeTapsWide),
        realme("066012", "realme TechLife Buds", lowLatency: false, gestures: realmeTapsWide),
        // No EQ: realme Link shows Bass Boost+, Balanced and Bright on the
        // T110, with ids no source has (QuickBuds §17: "no EQ until a capture").
        OPPOModel(productID: "062812", name: "realme Buds T110", hasLowLatency: true, gestures: realmeTapsAndHold),
        OPPOModel(productID: "060020", name: "realme Buds T100", hasLowLatency: true),
        OPPOModel(productID: "061412", name: "realme Buds T100", hasLowLatency: true),
        OPPOModel(productID: "200006", name: "realme Buds Air Pro", noiseOptions: realmeNoise(levels: [])),
        OPPOModel(productID: "060C12", name: "realme Buds Q2s")
    ]

    /// The vendor apps' rule: an exact Bluetooth-name match wins over a
    /// product-id match (OPPO Enco Buds2 report another model's id). [§21.1]
    static func model(name: String?, productID: String?) -> OPPOModel? {
        // Name and id first: one name can have two ids (realme Buds T100).
        if let n = name, let id = productID,
           let both = models.first(where: { $0.name == n && $0.productID == id }) { return both }
        let byName = name.flatMap { n in models.first { $0.name == n } }
        let byID = productID.flatMap { id in models.first { $0.productID == id } }
        if let byName = byName, let id = productID, byName.productID == id { return byName }
        return byName ?? byID
    }
}
