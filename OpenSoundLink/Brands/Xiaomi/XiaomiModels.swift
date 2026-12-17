//
//  XiaomiModels.swift
//  OpenSoundLink
//
//  What differs between Xiaomi / Redmi earbuds: whether they have noise
//  control and named levels, their EQ presets and the switches they take.
//  The buds don't describe this themselves (the vendor app gets it from
//  Xiaomi's servers, and the firmware accepts writes it then ignores [C]),
//  so it comes from a table keyed by the product id the buds report and,
//  for models whose id no source gives, by the Bluetooth name.
//
//  The table holds only what a source shows for that model, and never
//  guesses: a model that isn't in it gets battery and firmware only, and a
//  feature with no source for a model stays hidden on it.
//  docs/multi-brand.md section 1f has the evidence for each entry:
//    G  Gadgetbridge's Redmi Buds 5 Pro support (AGPL-3.0, documentation
//       only): the coordinator, the settings XML and arrays.xml.
//    C  redmi-buds-linux (MIT): Redmi Buds 6 Play (tested), the EQ ids from
//       Xiaomi's product catalogue.
//    K  redmibuds-app's capture notes (AGPL-3.0, documentation only): Redmi
//       Buds 8 Pro, frames from three HCI captures.
//
//  Foundation-only.
//

import Foundation

/// A pick-one setting carried by config 0x0B for one mode (the transparency
/// style on the Buds 5 Pro), shown as an extra.
struct XiaomiLevelChoice: Equatable {
    var settingID: String
    var title: String
    /// The mode byte the level belongs to (byte 0 of config 0x0B).
    var mode: UInt8
    var options: [XiaomiLevelOption]

    var choiceOptions: [HeadsetChoiceOption] {
        options.map { HeadsetChoiceOption(id: $0.id, title: $0.title) }
    }

    func option(id: String) -> XiaomiLevelOption? { options.first { $0.id == id } }
    func option(value: UInt8) -> XiaomiLevelOption? { options.first { $0.value == value } }
}

struct XiaomiLevelOption: Equatable {
    /// Stable id for scenes.
    var id: String
    var value: UInt8
    var title: String
}

/// A switch the model takes, carried by a config id.
struct XiaomiSwitch: Equatable {
    var settingID: String
    var title: String
    var page: HeadsetSettingsPage
    var configID: UInt16
}

struct XiaomiModel: Equatable {
    var name: String
    /// A part of the Bluetooth name that identifies the model, compared
    /// without case. The longest matching part wins.
    var namePart: String
    /// The PID the buds report (`getDeviceInfo` attribute 0x03), when a
    /// source gives it.
    var productIDs: [UInt16] = []
    var hasNoiseControl = false
    /// Noise-cancelling levels and their byte (config 0x0B with mode 01).
    var noiseLevels: [(level: HeadsetNoiseLevel, value: UInt8)] = []
    var transparencyStyle: XiaomiLevelChoice?
    var equalizerPresets: [HeadsetEqualizerPreset] = []
    var switches: [XiaomiSwitch] = []
    /// In-ear detection (attribute 0x06 / 0x0A).
    var hasInEarDetection = false

    static func == (lhs: XiaomiModel, rhs: XiaomiModel) -> Bool {
        lhs.name == rhs.name && lhs.namePart == rhs.namePart && lhs.productIDs == rhs.productIDs
            && lhs.hasNoiseControl == rhs.hasNoiseControl
            && lhs.noiseLevels.map { $0.level } == rhs.noiseLevels.map { $0.level }
            && lhs.noiseLevels.map { $0.value } == rhs.noiseLevels.map { $0.value }
            && lhs.transparencyStyle == rhs.transparencyStyle && lhs.equalizerPresets == rhs.equalizerPresets
            && lhs.switches == rhs.switches && lhs.hasInEarDetection == rhs.hasInEarDetection
    }

    /// The choices this model offers, in display order.
    var noiseOptions: [HeadsetNoiseSelection] {
        guard hasNoiseControl else { return [] }
        return [.noiseCancelling] + noiseLevels.map { HeadsetNoiseSelection(.noiseCancelling, level: $0.level) }
            + [.transparency, .off]
    }

    /// The level byte for a noise-cancelling level.
    func noiseLevelValue(_ level: HeadsetNoiseLevel) -> UInt8? {
        noiseLevels.first { $0.level == level }?.value
    }

    /// The level a reported byte means.
    func noiseLevel(forValue value: UInt8) -> HeadsetNoiseLevel? {
        noiseLevels.first { $0.value == value }?.level
    }

    /// The config ids to read for this model's settings.
    var configIDs: [UInt16] {
        var ids: [UInt16] = []
        if !equalizerPresets.isEmpty { ids.append(XiaomiConfigID.equalizerPreset) }
        if !noiseLevels.isEmpty || transparencyStyle != nil { ids.append(XiaomiConfigID.noiseLevel) }
        ids += switches.map { $0.configID }
        return ids
    }
}

/// Setting ids of the Xiaomi extras (scenes store values by them).
enum XiaomiSetting {
    static let transparencyStyle = "xiaomi.transparencyStyle"
    static let adaptiveNoiseCancelling = "xiaomi.adaptiveNoiseCancelling"
    static let adaptiveSound = "xiaomi.adaptiveSound"
    static let autoAnswer = "xiaomi.autoAnswer"
    static let dualConnection = "xiaomi.dualConnection"
    static let inEarDetection = "xiaomi.inEarDetection"
}

enum XiaomiModelCatalog {

    private static func presets(_ list: [(UInt8, String)]) -> [HeadsetEqualizerPreset] {
        list.map { HeadsetEqualizerPreset(id: $0.0, name: $0.1) }
    }

    private static let adaptiveSound = XiaomiSwitch(settingID: XiaomiSetting.adaptiveSound, title: "Adaptive Sound",
                                                    page: .sound, configID: XiaomiConfigID.adaptiveSound)
    private static let autoAnswer = XiaomiSwitch(settingID: XiaomiSetting.autoAnswer,
                                                 title: "Answer Calls by Putting a Bud In", page: .voice,
                                                 configID: XiaomiConfigID.autoAnswer)
    private static let dualConnection = XiaomiSwitch(settingID: XiaomiSetting.dualConnection,
                                                     title: "Connect to Two Devices", page: .device,
                                                     configID: XiaomiConfigID.dualConnection)

    static let models: [XiaomiModel] = [
        // Gadgetbridge's coordinator and settings: off / noise cancelling /
        // transparency; ANC Balanced 0, Light 1, Deep 2; transparency
        // Regular 0, Enhance Voices 1, Enhance Ambient Sounds 2; presets
        // Standard 0, Enhance Treble 6, Enhance Bass 5, Enhance Voice 1
        // (10 = the custom curve, shown as Custom); adaptive ANC, adaptive
        // sound, auto-answer, dual connection, in-ear detection. [G]
        XiaomiModel(name: "Redmi Buds 5 Pro", namePart: "Redmi Buds 5 Pro",
                    hasNoiseControl: true,
                    noiseLevels: [(.light, 0x01), (.medium, 0x00), (.deep, 0x02)],
                    transparencyStyle: XiaomiLevelChoice(
                        settingID: XiaomiSetting.transparencyStyle, title: "Transparency",
                        mode: XiaomiNoiseMode.transparency,
                        options: [XiaomiLevelOption(id: "regular", value: 0x00, title: "Regular"),
                                  XiaomiLevelOption(id: "voices", value: 0x01, title: "Enhance Voices"),
                                  XiaomiLevelOption(id: "ambient", value: 0x02, title: "Enhance Ambient Sounds")]),
                    equalizerPresets: presets([(0, "Standard"), (6, "Enhance Treble"), (5, "Enhance Bass"),
                                               (1, "Enhance Voice")]),
                    switches: [XiaomiSwitch(settingID: XiaomiSetting.adaptiveNoiseCancelling,
                                            title: "Adaptive Noise Cancelling", page: .sound,
                                            configID: XiaomiConfigID.adaptiveNoiseCancelling),
                               adaptiveSound, autoAnswer, dualConnection],
                    hasInEarDetection: true),
        // PID 0x50E3 and every control from the HCI captures: the three
        // modes, presets 01 and 05 written (00 standard, 01 voice, 05 bass,
        // 06 treble in the notes), adaptive sound, auto-answer, dual
        // connection and in-ear detection toggled. The level bytes have
        // conflicting names (a 0–0x13 depth slider in the capture, four
        // named depths in another owner's notes), so no levels. [K]
        XiaomiModel(name: "Redmi Buds 8 Pro", namePart: "Redmi Buds 8 Pro", productIDs: [0x50E3],
                    hasNoiseControl: true,
                    equalizerPresets: presets([(0, "Standard"), (1, "Enhance Voice"), (5, "Enhance Bass"),
                                               (6, "Enhance Treble")]),
                    switches: [adaptiveSound, autoAnswer, dualConnection],
                    hasInEarDetection: true),
        // PID 0x509B. No noise control. The presets Xiaomi's catalogue gives
        // it, in app order; the owner checked by ear that exactly these
        // change the sound. [C]
        XiaomiModel(name: "Redmi Buds 6 Play", namePart: "Redmi Buds 6 Play", productIDs: [0x509B],
                    equalizerPresets: presets([(0, "Balanced"), (6, "Enhance Treble"), (5, "Enhance Bass"),
                                               (1, "Enhance Voice"), (7, "Boost Volume")])),
        // Same features and the same preset list as the 6 Play in Xiaomi's
        // catalogue. [C]
        XiaomiModel(name: "Redmi Buds 6 Active", namePart: "Redmi Buds 6 Active",
                    equalizerPresets: presets([(0, "Balanced"), (6, "Enhance Treble"), (5, "Enhance Bass"),
                                               (1, "Enhance Voice"), (7, "Boost Volume")]))
    ]

    /// The model for a PID, nil if no source gives it.
    static func model(productID: UInt16) -> XiaomiModel? {
        models.first { $0.productIDs.contains(productID) }
    }

    /// The name fallback, for models whose PID no source gives and before
    /// the buds answer.
    static func model(bluetoothName name: String) -> XiaomiModel? {
        let lower = name.lowercased()
        return models.filter { lower.contains($0.namePart.lowercased()) }
            .max { $0.namePart.count < $1.namePart.count }
    }
}
