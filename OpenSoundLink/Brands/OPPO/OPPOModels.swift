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
//  read back. docs/multi-brand.md lists the evidence.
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

    // MARK: Table

    static let models: [OPPOModel] = [
        OPPOModel(productID: "065414", name: "OnePlus Buds 4",
                  noiseOptions: budsFourNoise, equalizerPresets: budsFourEQ, verifiedOnHardware: true),
        OPPOModel(productID: "064414", name: "OnePlus Nord Buds 3 Pro",
                  noiseOptions: budsFourNoNoiseAdaptive,
                  equalizerPresets: presets([(3, "Balanced"), (4, "Clear Vocals"), (5, "Bass")])),
        OPPOModel(productID: "060C14", name: "OnePlus Buds Pro",
                  noiseOptions: flatNoiseWithSmart, equalizerPresets: budsProEQ),
        OPPOModel(productID: "061014", name: "OnePlus Buds Z2",
                  noiseOptions: flatNoise, equalizerPresets: budsProEQ),
        OPPOModel(productID: "060414", name: "OnePlus Buds"),
        OPPOModel(productID: "060814", name: "OnePlus Buds Z"),
        OPPOModel(productID: "061410", name: "OPPO Enco X", noiseOptions: flatNoise),
        // Reports 060C12 (the realme Buds Q2s id): matched by name first.
        OPPOModel(productID: "064810", name: "OPPO Enco Buds2"),
        OPPOModel(productID: "064C12", name: "realme Buds Air7 Pro",
                  noiseOptions: realmeNoise(levels: [.light, .medium, .deep, .automatic]),
                  equalizerPresets: realmeEQ, verifiedOnHardware: true),
        OPPOModel(productID: "061C12", name: "realme Buds Air 5 Pro",
                  noiseOptions: realmeNoise(levels: [.light, .medium, .deep, .automatic]), equalizerPresets: realmeEQ),
        OPPOModel(productID: "063C12", name: "realme Buds T310",
                  noiseOptions: realmeNoise(levels: [.light, .medium, .deep]), equalizerPresets: realmeEQ),
        OPPOModel(productID: "062412", name: "realme Buds T300",
                  noiseOptions: realmeNoise(levels: []), equalizerPresets: realmeEQ),
        OPPOModel(productID: "065452", name: "realme Buds T200",
                  noiseOptions: realmeNoise(levels: []), equalizerPresets: realmeEQ),
        OPPOModel(productID: "062812", name: "realme Buds T110"),
        OPPOModel(productID: "060C12", name: "realme Buds Q2s")
    ]

    /// The vendor apps' rule: an exact Bluetooth-name match wins over a
    /// product-id match (OPPO Enco Buds2 report another model's id). [§21.1]
    static func model(name: String?, productID: String?) -> OPPOModel? {
        let byName = name.flatMap { n in models.first { $0.name == n } }
        let byID = productID.flatMap { id in models.first { $0.productID == id } }
        if let byName = byName, let id = productID, byName.productID == id { return byName }
        return byName ?? byID
    }
}
