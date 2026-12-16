//
//  BoseModels.swift
//  OpenSoundLink
//
//  What differs between Bose models: how noise cancelling is controlled
//  (the QC35's levels, the NC 700's 11-step scale, or audio modes on newer
//  models), whether the 3-band EQ is there, which battery cell is which, and
//  the QC35's simple settings. The headset reports its product id (`00 03`),
//  so the table is keyed by it; the variant byte is only logged.
//
//  The table holds only models whose layout a source confirmed on hardware,
//  and never guesses: a model that isn't in it still gets its battery when
//  it reports one cell, and its firmware, but no noise control, EQ or
//  extras. docs/multi-brand.md (section 1e) has the evidence for each entry
//  and the candidates left out.
//
//  Sources: based-connect (GPL-3.0), bose-rfcomm (MIT / CC BY 4.0), bosectl
//  (MIT), BoseBar (MIT).
//
//  Foundation-only.
//

import Foundation

/// How a model's noise cancelling is controlled.
enum BoseNoiseControl: Equatable {
    /// None the driver can drive.
    case none
    /// `01 06`: off, high and low (the QC35 family).
    case anr
    /// `01 05`: an 11-step scale, written directly (the NC 700). Shown as a
    /// 0–10 "Noise Cancelling" slider, 10 cancelling most, as the Bose app
    /// shows it.
    case cncSteps
    /// `1F 03`: switch between the audio modes stored on the headset. The
    /// two built-in modes sit at fixed indices.
    case audioModes(quiet: UInt8, aware: UInt8)
}

/// What a battery cell's index means.
enum BoseBatteryPart: Equatable {
    case left
    case right
    case chargingCase
}

struct BoseModel: Equatable {
    var productIDs: [UInt16]
    var name: String
    var form: HeadsetForm
    var noise: BoseNoiseControl = .none
    /// `01 07` reads and writes (one band per write).
    var hasEqualizer = false
    /// Battery cell index → part, for earbuds whose cells a source named.
    /// Empty: a one-cell report is the whole headset; several unnamed cells
    /// are not shown.
    var batteryCells: [UInt8: BoseBatteryPart] = [:]
    /// Send `09 02` after the handshake (the NC 700 answers no write without it).
    var needsNotificationSetup = false
    /// The QC35's auto-off timer (`01 04`) and voice-prompt switch (`01 03`).
    var hasQC35Settings = false
}

enum BoseModelCatalog {

    /// The auto-off choices the QC35 offers, in minutes. [B]
    static let autoOffMinutes: [UInt8] = [0, 5, 20, 40, 60, 180]

    /// Audio modes 0 and 1 are Quiet and Aware on every model that has them
    /// in the sources (their records carry prompt ids 01 and 02). [R C M]
    private static let quietAware = BoseNoiseControl.audioModes(quiet: 0, aware: 1)

    static let models: [BoseModel] = [
        // QC35: ANR levels with the accepted-levels mask [B R C], auto-off and
        // voice prompts [B]. QC35 II (Baywolf): same firmware family [B C].
        BoseModel(productIDs: [0x400C], name: "Bose QuietComfort 35", form: .overEar,
                  noise: .anr, hasQC35Settings: true),
        BoseModel(productIDs: [0x4020], name: "Bose QuietComfort 35 II", form: .overEar,
                  noise: .anr, hasQC35Settings: true),
        // NC 700: no audio modes, no ANR; the step scale written directly,
        // after notifications are on. EQ only read so far. [C]
        BoseModel(productIDs: [0x4024], name: "Bose Noise Cancelling Headphones 700", form: .overEar,
                  noise: .cncSteps, needsNotificationSetup: true),
        // QC45, on macOS [C]; QuietComfort Headphones (2023) [C M].
        BoseModel(productIDs: [0x4039], name: "Bose QuietComfort 45", form: .overEar,
                  noise: quietAware, hasEqualizer: true),
        BoseModel(productIDs: [0x4075], name: "Bose QuietComfort Headphones", form: .overEar,
                  noise: quietAware, hasEqualizer: true),
        // QC Ultra Headphones [R] and its 2nd generation [C].
        BoseModel(productIDs: [0x4066], name: "Bose QuietComfort Ultra Headphones", form: .overEar,
                  noise: quietAware, hasEqualizer: true),
        BoseModel(productIDs: [0x4082], name: "Bose QuietComfort Ultra Headphones (2nd Gen)", form: .overEar,
                  noise: quietAware, hasEqualizer: true),
        // Earbuds: modes confirmed; only the 2nd-gen Ultra Earbuds have
        // named battery cells (01 right, 02 left, 03 case; 04 is both buds). [C]
        BoseModel(productIDs: [0x4062], name: "Bose QuietComfort Ultra Earbuds (2nd Gen)", form: .earbuds,
                  noise: quietAware, batteryCells: [0x01: .right, 0x02: .left, 0x03: .chargingCase]),
        BoseModel(productIDs: [0x4064], name: "Bose QuietComfort Earbuds II", form: .earbuds,
                  noise: quietAware),
        BoseModel(productIDs: [0x402F], name: "Bose QuietComfort Earbuds", form: .earbuds,
                  noise: quietAware)
    ]

    static func model(productID: UInt16) -> BoseModel? {
        models.first { $0.productIDs.contains(productID) }
    }
}
