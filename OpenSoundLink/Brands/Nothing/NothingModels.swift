//
//  NothingModels.swift
//  OpenSoundLink
//
//  What differs between Nothing / CMF models: which noise-control modes and
//  levels they have, their EQ presets and the command that carries them. The
//  buds don't describe this themselves, so it comes from a table keyed by the
//  model id the buds report (`C01C`, e.g. "B155") and, when they don't
//  answer, by the Bluetooth name.
//
//  The table holds only models whose layout several sources agree on, and
//  never guesses: a model that isn't in it still gets battery, in-ear status
//  and firmware, but no noise-control or EQ control. docs/multi-brand.md has
//  the evidence for each entry.
//
//  Sources: BudsLink's per-model configs (GPL-3.0), EarA's model table and
//  captures (GPL-3.0), Gadgetbridge's coordinators (AGPL-3.0, documentation
//  only), ear (web) (AGPL-3.0, documentation only), something-x and nada
//  (MIT).
//
//  Foundation-only.
//

import Foundation

/// One noise-control choice and the mode byte that selects it.
struct NothingNoiseOption: Equatable {
    var selection: HeadsetNoiseSelection
    /// `F00F 01 <value> 00`; also what group 01 of a report carries.
    var value: UInt8
    /// Other values the buds use in a report for the same choice. [W]
    var reportAliases: [UInt8] = []

    init(_ selection: HeadsetNoiseSelection, _ value: UInt8, reports aliases: [UInt8] = []) {
        self.selection = selection
        self.value = value
        self.reportAliases = aliases
    }

    /// "Noise cancelling" without a level: sent as a level (see
    /// `NothingModelCatalog.plainNoiseCancellingValue`).
    var isPlainNoiseCancelling: Bool { selection == .noiseCancelling }
}

struct NothingModel: Equatable {
    /// The ids `C01C` reports for this model ("B162" and "B183" are both
    /// Ear (a)).
    var modelIDs: [String]
    var name: String
    /// Bluetooth names it ships with, compared without case.
    var bluetoothNames: [String]
    var form: HeadsetForm = .earbuds
    /// Display order. Empty = no noise control (Ear (stick), Ear (open)).
    var noiseOptions: [NothingNoiseOption] = []
    var equalizerPresets: [HeadsetEqualizerPreset] = []
    var equalizerCommands: NothingEqualizerCommands = .equalizer
    /// Has a wear sensor, so `C00A` reports in-ear status.
    var hasWearSensor = true

    /// The option a reported mode byte means, nil for a value this table
    /// doesn't know.
    func noiseOption(forReport value: UInt8) -> NothingNoiseOption? {
        // The plain "noise cancelling" option has no byte of its own: a
        // report always names a level.
        noiseOptions.first { !$0.isPlainNoiseCancelling && ($0.value == value || $0.reportAliases.contains(value)) }
    }

    func noiseOption(for selection: HeadsetNoiseSelection) -> NothingNoiseOption? {
        noiseOptions.first { $0.selection == selection }
    }

    /// The levels this model offers, as options.
    var noiseLevelOptions: [NothingNoiseOption] {
        noiseOptions.filter { $0.selection.mode == .noiseCancelling && $0.selection.level != nil }
    }
}

enum NothingModelCatalog {

    // MARK: Noise control

    /// The plain "Noise cancelling" pill. It has no byte of its own: the
    /// session sends the level the buds last reported (group 02), else the
    /// model's first level.
    static let plainNoiseCancellingValue: UInt8 = 0

    private static let off = NothingNoiseOption(.off, NothingNoiseValue.off, reports: [0x00])
    private static let transparency = NothingNoiseOption(.transparency, NothingNoiseValue.transparency, reports: [0xFE])

    /// High 01, Mid 02, Low 03, Adaptive 04, Off 05, Transparency 07.
    /// [B E N W; S for High, Off, Transparency]
    private static let fullNoise: [NothingNoiseOption] = [
        NothingNoiseOption(.noiseCancelling, plainNoiseCancellingValue),
        NothingNoiseOption(.init(.noiseCancelling, level: .deep), NothingNoiseValue.high),
        NothingNoiseOption(.init(.noiseCancelling, level: .medium), NothingNoiseValue.mid),
        NothingNoiseOption(.init(.noiseCancelling, level: .light), NothingNoiseValue.low),
        NothingNoiseOption(.init(.noiseCancelling, level: .automatic), NothingNoiseValue.adaptive),
        transparency,
        off
    ]

    /// Ear (1): High and Light only, no Mid or Adaptive. [G B E]
    private static let earOneNoise: [NothingNoiseOption] = [
        NothingNoiseOption(.noiseCancelling, plainNoiseCancellingValue),
        NothingNoiseOption(.init(.noiseCancelling, level: .deep), NothingNoiseValue.high),
        NothingNoiseOption(.init(.noiseCancelling, level: .light), NothingNoiseValue.low),
        transparency,
        off
    ]

    // MARK: EQ presets (the Custom and Advanced slots are left out)

    private static func presets(_ list: [(UInt8, String)]) -> [HeadsetEqualizerPreset] {
        list.map { HeadsetEqualizerPreset(id: $0.0, name: $0.1) }
    }

    /// `F010` ids, as ear (web) and BudsLink send them. Some sources swap
    /// Voice (1) and More Bass (3): see docs/multi-brand.md.
    private static let nothingEQ = presets([(0, "Balanced"), (3, "More Bass"), (2, "More Treble"), (1, "Voice")])

    /// CMF listening modes, `F01D` ids. [B S W]
    private static let cmfListeningModes = presets([(0, "Dirac Opteo"), (1, "Rock"), (2, "Electronic"),
                                                    (3, "Pop"), (4, "Enhance Vocals"), (5, "Classical")])

    // MARK: Table

    static let models: [NothingModel] = [
        NothingModel(modelIDs: ["B181"], name: "Nothing Ear (1)", bluetoothNames: ["Nothing ear (1)"],
                     noiseOptions: earOneNoise, equalizerPresets: nothingEQ),
        NothingModel(modelIDs: ["B155"], name: "Nothing Ear (2)", bluetoothNames: ["Ear (2)"],
                     noiseOptions: fullNoise, equalizerPresets: nothingEQ),
        // No noise cancelling hardware. [G E W]
        NothingModel(modelIDs: ["B157"], name: "Nothing Ear (stick)", bluetoothNames: ["Ear (stick)"],
                     equalizerPresets: nothingEQ),
        NothingModel(modelIDs: ["B162", "B183"], name: "Nothing Ear (a)", bluetoothNames: ["Nothing Ear (a)"],
                     noiseOptions: fullNoise, equalizerPresets: nothingEQ),
        // Open-ear: no noise cancelling and no wear sensor. [B E W]
        NothingModel(modelIDs: ["B174"], name: "Nothing Ear (open)", bluetoothNames: ["Nothing Ear (open)"],
                     equalizerPresets: nothingEQ, hasWearSensor: false),
        NothingModel(modelIDs: ["B173"], name: "Nothing Ear (3)", bluetoothNames: ["Nothing Ear (3)"],
                     noiseOptions: fullNoise, equalizerPresets: nothingEQ),
        NothingModel(modelIDs: ["B172", "B187"], name: "CMF Buds Pro 2", bluetoothNames: ["CMF Buds Pro 2"],
                     noiseOptions: fullNoise, equalizerPresets: cmfListeningModes,
                     equalizerCommands: .listeningMode)
    ]

    /// The model for a reported id. An id the table doesn't know means an
    /// unknown model, even when the name matches one (CMF Buds Pro 2 ships
    /// under three ids, one of them with other settings).
    static func model(modelID: String) -> NothingModel? {
        let id = modelID.uppercased()
        return models.first { $0.modelIDs.contains(id) }
    }

    /// The name fallback, for buds that don't answer `C01C`.
    static func model(bluetoothName name: String) -> NothingModel? {
        let lower = name.lowercased().trimmingCharacters(in: .whitespaces)
        return models.first { $0.bluetoothNames.contains { $0.lowercased() == lower } }
    }
}
