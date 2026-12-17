//
//  HuaweiModels.swift
//  OpenSoundLink
//
//  What differs between Huawei / Honor models. The buds don't report a
//  model id the sources map to a feature set, so, as in OpenFreebuds, the
//  model is found by its Bluetooth name (`DEVICE_TO_DRIVER_MAP` in
//  openfreebuds/driver/constants.py), and each entry carries exactly the
//  handlers of that model's driver in openfreebuds/driver/huawei/driver/
//  per_model/. A model's controls come only from its own handler list.
//
//  A name that isn't in the table (a renamed pair, a newer model) gets the
//  battery and firmware only. docs/multi-brand.md (Huawei section) lists the
//  evidence for each entry and what is left out.
//
//  Source: OpenFreebuds (github.com/melianmiko/OpenFreebuds, GPL-3.0).
//
//  Foundation-only.
//

import Foundation

/// `OfbHuaweiAncHandler(w_cancel_lvl, w_cancel_dynamic, w_voice_boost)`.
struct HuaweiNoiseSupport: Equatable {
    /// Noise-cancelling levels, display order (comfort, normal, ultra, dynamic).
    var levels: [HuaweiCancelLevel] = []
    /// Awareness has a voice-boost level.
    var voiceBoost = false

    static let plain = HuaweiNoiseSupport()
    static let levels = HuaweiNoiseSupport(levels: [.comfort, .normal, .ultra])
    static let dynamic = HuaweiNoiseSupport(levels: [.comfort, .normal, .ultra, .dynamic])
    static let dynamicVoiceBoost = HuaweiNoiseSupport(levels: [.comfort, .normal, .ultra, .dynamic], voiceBoost: true)
}

/// `OfbHuaweiEqualizerPresetHandler`.
struct HuaweiEqualizerSupport: Equatable {
    /// The model's built-in presets (`w_presets`). Empty: the ones the buds
    /// list in their reply, named from `KNOWN_BUILT_IN_PRESETS`.
    var presets: [HeadsetEqualizerPreset] = []
    /// False on models built with `wo_read`: the current preset can't be read.
    var readable = true
    /// Presets written as a whole captured frame (`w_raw_packets`), by id:
    /// the parameters of that frame.
    var rawWrites: [UInt8: [HuaweiParameter]] = [:]
}

/// `OfbHuaweiActionDoubleTapHandler` / `OfbHuaweiActionTripleTapHandler`.
struct HuaweiTapSupport: Equatable {
    var actions: [HuaweiAction] = HuaweiActions.tap
    /// `w_in_call`: the during-a-call action (type 4).
    var inCall = false
    /// `w_known_only`: offer only the codes in `actions`, and don't wait for
    /// a reply to a write (FreeBuds 7 doesn't always answer).
    var knownOnly = false
    /// `w_linked`: one setting for both earbuds (a write sets types 1 and 2).
    var linked = false
}

/// `OfbHuaweiActionLongTapSplitHandler(w_left, w_right, w_in_call, w_anc, w_extra_options)`.
struct HuaweiLongTapSupport: Equatable {
    var left = true
    var right = false
    var inCall = false
    /// The modes a long tap cycles through (`2B 19` / `2B 18`).
    var noiseCycle = true
    var extraOptions = false

    var actions: [HuaweiAction] {
        guard extraOptions else { return HuaweiActions.longTap }
        return Array(HuaweiActions.longTap.dropLast()) + HuaweiActions.longTapExtra + [HuaweiActions.off]
    }
}

struct HuaweiModel: Equatable {
    /// Bluetooth names, as OpenFreebuds matches them.
    var names: [String]
    var name: String
    var form: HeadsetForm = .earbuds
    /// `OfbHuaweiBatteryHandler(w_tws:)`: left, right and case. False: one level.
    var twsBattery = true
    var noise: HuaweiNoiseSupport?
    /// `OfbHuaweiAncLegacyChangeHandler`: a `2B 03` means "read the mode again".
    var legacyNoiseChange = false
    /// `OfbHuaweiStateInEarHandler`.
    var wearDetection = false
    var equalizer: HuaweiEqualizerSupport?
    var doubleTap: HuaweiTapSupport?
    var tripleTap: HuaweiTapSupport?
    var longTap: HuaweiLongTapSupport?
    /// `OfbHuaweiActionSwipeGestureHandler`.
    var swipe = false
    /// `OfbHuaweiActionLongTapHandler` (one setting for both sides).
    var legacyLongTap = false
    /// `OfbHuaweiActionsPowerButtonHandler`.
    var powerButton = false
    var autoPause = false
    var lowLatency = false
    var soundQuality = false
    /// `OfbHuaweiDualConnectHandler`: only its on/off switch is driven.
    var dualConnect = false
    /// `_spp_connect_delay`: the FreeLace Pro needs a pause before it is
    /// talked to ("cooldown to prevent device hang").
    var settleDelay: TimeInterval?
}

enum HuaweiModelCatalog {

    private static func presets(_ list: [(UInt8, String)]) -> [HeadsetEqualizerPreset] {
        list.map { HeadsetEqualizerPreset(id: $0.0, name: $0.1) }
    }

    /// `KNOWN_BUILT_IN_PRESETS` (config_equalizer.py), for models whose
    /// presets come from the buds' own list.
    static let knownPresetNames: [UInt8: String] = [1: "Default", 2: "Bass Boost", 3: "Treble Boost", 9: "Vocals"]

    /// {1 default, 2 hardbass, 3 treble, 9 voices}: 5i, 6i, SE 2, SE 4 ANC, FreeClip 2.
    private static let fourPresets = presets([(1, "Default"), (2, "Bass Boost"), (3, "Treble Boost"), (9, "Vocals")])
    /// {1, 2, 3}: Pro 2, Studio.
    private static let threePresets = presets([(1, "Default"), (2, "Bass Boost"), (3, "Treble Boost")])
    /// Pro 3 / Pro 5 (buds_pro_3.py, buds_pro_5.py): {5 default, 1 hardbass, 2 treble, 9 voice}.
    private static let pro3Presets = presets([(5, "Default"), (1, "Bass Boost"), (2, "Treble Boost"), (9, "Vocals")])
    /// FreeBuds 7 (buds_7.py).
    private static let freeBuds7Presets = presets([(5, "Default"), (9, "Vocals"), (2, "Bass Boost"), (0xC9, "Symphony"),
                                                   (13, "Movie"), (15, "Podcast"), (14, "Game"), (16, "Sport")])
    /// buds_7.py `w_raw_packets[0xC9]`:
    /// `5A 00 1D 00 2B 49 01 01 C9 02 01 0A 05 01 01 03 0A FB 14 1E 0A 00 00 E7 F6 0A 00 04 03 32 30 31 C3 67`.
    private static let freeBuds7SymphonyWrite: [HuaweiParameter] = [
        HuaweiParameter(1, [0xC9]), HuaweiParameter(2, [0x0A]), HuaweiParameter(5, [0x01]),
        HuaweiParameter(3, [0xFB, 0x14, 0x1E, 0x0A, 0x00, 0x00, 0xE7, 0xF6, 0x0A, 0x00]),
        HuaweiParameter(4, Array("201".utf8))
    ]

    /// buds_pro_3.py; also "HUAWEI FreeBuds Pro 4" and "HUAWEI FreeClip".
    private static func pro3(_ names: [String], _ name: String) -> HuaweiModel {
        HuaweiModel(names: names, name: name, noise: .dynamicVoiceBoost, wearDetection: true,
                    equalizer: HuaweiEqualizerSupport(presets: pro3Presets),
                    doubleTap: HuaweiTapSupport(), longTap: HuaweiLongTapSupport(right: true), swipe: true,
                    autoPause: true, lowLatency: true, soundQuality: true, dualConnect: true)
    }

    static let models: [HuaweiModel] = [
        // buds_3.py
        HuaweiModel(names: ["HUAWEI FreeBuds 3", "FreeBuds 3"], name: "HUAWEI FreeBuds 3", wearDetection: true,
                    doubleTap: HuaweiTapSupport(actions: HuaweiActions.freeBuds3DoubleTap)),
        // buds_4i.py; the Honor Earbuds 2 family uses the same driver.
        HuaweiModel(names: ["HUAWEI FreeBuds 4i", "HONOR Earbuds 2", "HONOR Earbuds 2 SE", "HONOR Earbuds 2 Lite"],
                    name: "HUAWEI FreeBuds 4i", noise: .plain, wearDetection: true,
                    doubleTap: HuaweiTapSupport(), longTap: HuaweiLongTapSupport(), autoPause: true),
        // buds_5i.py
        HuaweiModel(names: ["HUAWEI FreeBuds 5i"], name: "HUAWEI FreeBuds 5i", noise: .dynamic, wearDetection: true,
                    equalizer: HuaweiEqualizerSupport(presets: fourPresets),
                    doubleTap: HuaweiTapSupport(inCall: true), tripleTap: HuaweiTapSupport(),
                    longTap: HuaweiLongTapSupport(right: true), swipe: true,
                    autoPause: true, lowLatency: true, soundQuality: true, dualConnect: true),
        // buds_6i.py
        HuaweiModel(names: ["HUAWEI FreeBuds 6i"], name: "HUAWEI FreeBuds 6i", noise: .dynamic, wearDetection: true,
                    equalizer: HuaweiEqualizerSupport(presets: fourPresets),
                    doubleTap: HuaweiTapSupport(inCall: true), tripleTap: HuaweiTapSupport(),
                    longTap: HuaweiLongTapSupport(right: true), swipe: true,
                    autoPause: true, lowLatency: true, soundQuality: true, dualConnect: true),
        // buds_7.py (pinch gestures left out: write-only, no state to show)
        HuaweiModel(names: ["HUAWEI FreeBuds 7"], name: "HUAWEI FreeBuds 7", noise: .dynamic, wearDetection: true,
                    equalizer: HuaweiEqualizerSupport(presets: freeBuds7Presets,
                                                      rawWrites: [0xC9: freeBuds7SymphonyWrite]),
                    doubleTap: HuaweiTapSupport(inCall: true, knownOnly: true, linked: true),
                    tripleTap: HuaweiTapSupport(knownOnly: true),
                    longTap: HuaweiLongTapSupport(right: true), swipe: true,
                    autoPause: true, lowLatency: true, soundQuality: true, dualConnect: true),
        // buds_pro.py
        HuaweiModel(names: ["HUAWEI FreeBuds Pro"], name: "HUAWEI FreeBuds Pro", noise: .dynamicVoiceBoost,
                    wearDetection: true, longTap: HuaweiLongTapSupport(right: true), swipe: true, dualConnect: true),
        // buds_pro_2.py
        HuaweiModel(names: ["HUAWEI FreeBuds Pro 2"], name: "HUAWEI FreeBuds Pro 2", noise: .levels,
                    wearDetection: true, equalizer: HuaweiEqualizerSupport(presets: threePresets),
                    longTap: HuaweiLongTapSupport(right: true), swipe: true,
                    autoPause: true, soundQuality: true, dualConnect: true),
        pro3(["HUAWEI FreeBuds Pro 3"], "HUAWEI FreeBuds Pro 3"),
        pro3(["HUAWEI FreeBuds Pro 4"], "HUAWEI FreeBuds Pro 4"),
        pro3(["HUAWEI FreeClip"], "HUAWEI FreeClip"),
        // buds_pro_5.py: the same handlers as the Pro 3.
        pro3(["HUAWEI FreeBuds Pro 5"], "HUAWEI FreeBuds Pro 5"),
        // free_clip_2.py
        HuaweiModel(names: ["HUAWEI FreeClip 2"], name: "HUAWEI FreeClip 2", wearDetection: true,
                    equalizer: HuaweiEqualizerSupport(presets: fourPresets),
                    doubleTap: HuaweiTapSupport(), tripleTap: HuaweiTapSupport(),
                    longTap: HuaweiLongTapSupport(extraOptions: true), swipe: true,
                    autoPause: true, lowLatency: true, soundQuality: true, dualConnect: true),
        // buds_se.py
        HuaweiModel(names: ["HUAWEI FreeBuds SE"], name: "HUAWEI FreeBuds SE", doubleTap: HuaweiTapSupport()),
        // buds_se_2.py
        HuaweiModel(names: ["HUAWEI FreeBuds SE 2"], name: "HUAWEI FreeBuds SE 2",
                    equalizer: HuaweiEqualizerSupport(presets: fourPresets),
                    doubleTap: HuaweiTapSupport(inCall: true), tripleTap: HuaweiTapSupport(),
                    longTap: HuaweiLongTapSupport(left: false, inCall: true, noiseCycle: false), lowLatency: true),
        // buds_se_4.py
        HuaweiModel(names: ["HUAWEI FreeBuds SE 4 ANC"], name: "HUAWEI FreeBuds SE 4 ANC", noise: .dynamic,
                    equalizer: HuaweiEqualizerSupport(presets: fourPresets),
                    doubleTap: HuaweiTapSupport(inCall: true), tripleTap: HuaweiTapSupport(),
                    longTap: HuaweiLongTapSupport(right: true, extraOptions: true), lowLatency: true),
        // buds_studio.py: over-ear, one battery, EQ write-only.
        HuaweiModel(names: ["HUAWEI FreeBuds Studio"], name: "HUAWEI FreeBuds Studio", form: .overEar,
                    twsBattery: false, noise: .dynamicVoiceBoost,
                    equalizer: HuaweiEqualizerSupport(presets: threePresets, readable: false), autoPause: true),
        // honor_earbuds_s2.py
        HuaweiModel(names: ["HONOR Earbuds S2", "荣耀Earbuds S2"], name: "HONOR Earbuds S2", noise: .levels,
                    wearDetection: true),
        // lace_pro.py: neckband.
        HuaweiModel(names: ["HUAWEI FreeLace Pro"], name: "HUAWEI FreeLace Pro", noise: .levels,
                    legacyNoiseChange: true, legacyLongTap: true, powerButton: true, settleDelay: 2),
        // lace_pro_2.py: neckband, one battery, presets from the buds' list.
        HuaweiModel(names: ["HUAWEI FreeLace Pro 2"], name: "HUAWEI FreeLace Pro 2", twsBattery: false,
                    noise: .dynamicVoiceBoost, equalizer: HuaweiEqualizerSupport(),
                    longTap: HuaweiLongTapSupport(), lowLatency: true, soundQuality: true, dualConnect: true)
    ]

    /// The model whose names include `name` (case and surrounding spaces ignored).
    static func model(named name: String) -> HuaweiModel? {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        return models.first { $0.names.contains { $0.lowercased() == key } }
    }
}
