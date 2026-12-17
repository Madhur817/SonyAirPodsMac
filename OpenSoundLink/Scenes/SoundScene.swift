//
//  SoundScene.swift
//  OpenSoundLink
//
//  Scenes: named sets of sound settings that apply in one click. This file
//  holds the model, what a scene captures from the headset, what applying it
//  sends to a given headset, and how the list is stored (a JSON array in
//  UserDefaults).
//
//  A scene is brand-neutral: a noise-control selection, an EQ preset (with
//  band levels) and brand-specific extras by setting id ("sony.dsee"). The
//  Sony settings keep their own accessors (`soundMode`, `ambientLevel`…) and
//  their old JSON keys, so the stored form of a Sony scene is unchanged and
//  older versions of the app still read it (see Coding).
//
//  Foundation-only: built with the protocol core in the HeadsetCore SwiftPM
//  target and unit-tested there. SceneStore.swift publishes the list to the
//  UI; SonyDeviceSession.apply(_:) sends a scene to the headset.
//

import Foundation

// MARK: - Scene

/// A named set of sound settings. Every setting is optional: nil means the
/// headset the scene was saved from didn't report it, and applying the scene
/// leaves that setting alone.
struct SoundScene: Identifiable, Equatable {
    var id: UUID
    var name: String

    /// Noise control: mode, and level on brands that have levels.
    var noiseControl: HeadsetNoiseSelection?
    var equalizerPresetID: UInt8?
    /// Band levels (dB steps around 0) of a preset the user edits (Manual,
    /// Custom…). Fixed presets need only their ID.
    var equalizerBands: [Int]?
    /// Clear Bass, saved with the bands on headsets that have it.
    var clearBass: Int?
    /// The preset's name on the headset it was saved from, for brands other
    /// than Sony, whose preset ids mean something else (nil on Sony, whose
    /// names come from `SonyEQPreset`, and in scenes saved before 1.4).
    var equalizerPresetName: String?
    /// Brand-specific settings by `HeadsetSetting` id: Sony's ambient level,
    /// Focus on Voice, DSEE and Speak-to-Chat, or another brand's extras.
    var extras: [String: HeadsetSceneValue] = [:]

    /// Longer names don't fit a chip in the menu bar popover.
    static let maxNameLength = 32

    init(id: UUID = UUID(), name: String,
         soundMode: SoundMode? = nil, ambientLevel: Int? = nil, focusOnVoice: Bool? = nil,
         equalizerPresetID: UInt8? = nil, equalizerBands: [Int]? = nil, clearBass: Int? = nil,
         dsee: Bool? = nil, speakToChat: Bool? = nil) {
        self.id = id
        self.name = name
        self.soundMode = soundMode
        self.ambientLevel = ambientLevel
        self.focusOnVoice = focusOnVoice
        self.equalizerPresetID = equalizerPresetID
        self.equalizerBands = equalizerBands
        self.clearBass = clearBass
        self.dsee = dsee
        self.speakToChat = speakToChat
    }

    // MARK: Sony settings

    /// Sony's sound mode: the noise control without a level. nil for a mode
    /// Sony doesn't have.
    var soundMode: SoundMode? {
        get { noiseControl.flatMap { SoundMode($0) } }
        set { noiseControl = newValue?.headsetSelection }
    }

    /// 1…20. Saved only with Ambient Sound, the one mode that uses it.
    var ambientLevel: Int? {
        get { extras[SonySettingID.ambientLevel]?.number }
        set { extras[SonySettingID.ambientLevel] = newValue.map(HeadsetSceneValue.number) }
    }

    /// Saved only with Ambient Sound.
    var focusOnVoice: Bool? {
        get { extras[SonySettingID.focusOnVoice]?.flag }
        set { extras[SonySettingID.focusOnVoice] = newValue.map(HeadsetSceneValue.flag) }
    }

    var dsee: Bool? {
        get { extras[SonySettingID.dsee]?.flag }
        set { extras[SonySettingID.dsee] = newValue.map(HeadsetSceneValue.flag) }
    }

    var speakToChat: Bool? {
        get { extras[SonySettingID.speakToChat]?.flag }
        set { extras[SonySettingID.speakToChat] = newValue.map(HeadsetSceneValue.flag) }
    }

    /// The Sony settings that have their own accessors and JSON keys.
    static let sonyExtraIDs: [String] = [SonySettingID.ambientLevel, SonySettingID.focusOnVoice,
                                         SonySettingID.dsee, SonySettingID.speakToChat]

    /// Extras of other brands (everything but the Sony ones above).
    var otherExtras: [String: HeadsetSceneValue] {
        extras.filter { !Self.sonyExtraIDs.contains($0.key) }
    }

    /// Nothing to apply.
    var isEmpty: Bool { settings.isEmpty && noiseControl == nil && otherExtras.isEmpty }

    /// Presets whose band levels the user sets (Manual, Custom 1…3). The
    /// headset keeps their levels, which can change after the scene is saved,
    /// so a scene stores the levels too.
    static func isEditablePreset(_ id: UInt8) -> Bool {
        (0xA0...0xAF).contains(id)
    }

    /// Trimmed and shortened to `maxNameLength`; nil if nothing is left.
    static func normalizedName(_ raw: String) -> String? {
        let oneLine = raw.components(separatedBy: .newlines).joined(separator: " ")
        let trimmed = oneLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Extra values

/// A stored value of a brand-specific setting.
enum HeadsetSceneValue: Equatable, Codable {
    case flag(Bool)
    case number(Int)
    /// A choice's option id.
    case text(String)

    var flag: Bool? { if case .flag(let value) = self { return value } else { return nil } }
    var number: Int? { if case .number(let value) = self { return value } else { return nil } }
    var text: String? { if case .text(let value) = self { return value } else { return nil } }

    /// What a setting with `value` holds now, if a scene can save it.
    init?(_ value: HeadsetSettingValue) {
        switch value {
        case .toggle(let on): self = .flag(on)
        case .level(let number, _): self = .number(number)
        case .choice(let id, _): self = .text(id)
        case .action, .reading: return nil
        }
    }

    /// The value to send to a setting that currently holds `current`, fitted
    /// to it (a level clamped, an unknown option dropped). nil if the kinds
    /// don't match.
    func settingValue(fitting current: HeadsetSettingValue) -> HeadsetSettingValue? {
        switch (self, current) {
        case (.flag(let on), .toggle):
            return .toggle(on)
        case (.number(let number), .level(_, let range)):
            return .level(min(max(number, range.lowerBound), range.upperBound), range: range)
        case (.text(let id), .choice(_, let options)):
            return options.contains { $0.id == id } ? .choice(id: id, options: options) : nil
        default:
            return nil
        }
    }

    /// JSON true / 12 / "x". Bool is tried first: JSONDecoder doesn't read a
    /// number as a Bool or a Bool as a number.
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .flag(value)
        } else if let value = try? container.decode(Int.self) {
            self = .number(value)
        } else {
            self = .text(try container.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .flag(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        }
    }
}

// MARK: - Capture

extension SoundScene {

    /// The settings `status` reports, saved as `name`. A setting the headset
    /// hasn't reported, or doesn't have, stays nil: DSEE, Speak-to-Chat and
    /// the equalizer only once the headset has answered for them.
    init(id: UUID = UUID(), name: String, capturing status: SonyDeviceStatus) {
        self.init(id: id, name: name)
        if status.soundControl.supportedModes.contains(status.soundMode) {
            soundMode = status.soundMode
            if status.soundMode == .ambientSound {
                ambientLevel = Self.clampedAmbientLevel(status.ambientLevel)
                focusOnVoice = status.focusOnVoice
            }
        }
        if status.supportsEqualizer == true {
            let preset = status.equalizerPresetID ?? status.equalizerPreset.rawValue
            equalizerPresetID = preset
            if Self.isEditablePreset(preset), let capability = status.equalizer, capability.bandCount > 0,
               let bands = status.equalizerBands, bands.count == capability.bandCount {
                equalizerBands = bands
                clearBass = capability.hasClearBass ? (status.clearBass ?? 0) : nil
            }
        }
        if status.supportsDSEE == true { dsee = status.dseeEnabled }
        if status.supportsSpeakToChat == true { speakToChat = status.speakToChatEnabled }
    }

    /// The headset reports at least one setting a scene can hold.
    static func canCapture(_ headset: SceneHeadset) -> Bool {
        !headset.capturedScene(id: UUID(), name: "").isEmpty
    }

    /// Takes the settings `headset` reports and keeps the saved value of each
    /// one it doesn't, so a scene used with two headsets keeps what only the
    /// other one has. The sound mode with its ambient level and Focus on
    /// Voice, and the preset with its band levels, are replaced as groups.
    /// Returns false (and changes nothing) if `headset` reports nothing.
    @discardableResult
    mutating func capture(_ headset: SceneHeadset) -> Bool {
        let current = headset.capturedScene(id: id, name: name)
        guard !current.isEmpty else { return false }
        if current.noiseControl != nil {
            noiseControl = current.noiseControl
            ambientLevel = current.ambientLevel
            focusOnVoice = current.focusOnVoice
        }
        if current.equalizerPresetID != nil {
            equalizerPresetID = current.equalizerPresetID
            equalizerPresetName = current.equalizerPresetName
            equalizerBands = current.equalizerBands
            clearBass = current.clearBass
        }
        if let value = current.dsee { dsee = value }
        if let value = current.speakToChat { speakToChat = value }
        for (key, value) in current.otherExtras { extras[key] = value }
        return true
    }

    fileprivate static func clampedAmbientLevel(_ level: Int) -> Int {
        min(max(level, SonyCommand.ambientLevelRange.lowerBound), SonyCommand.ambientLevelRange.upperBound)
    }
}

// MARK: - Applying

/// One setting of a scene, as it's sent to the headset.
enum SceneSetting: Equatable {
    case soundMode(SoundMode)
    case ambientLevel(Int)
    case focusOnVoice(Bool)
    case equalizerPreset(UInt8)
    /// Band levels, and Clear Bass (nil when the headset has none).
    case equalizerBands([Int], clearBass: Int?)
    case dsee(Bool)
    case speakToChat(Bool)

    /// For "not on these headphones: …".
    var title: String {
        switch self {
        case .soundMode(let mode): return mode == .off ? "Sound mode" : mode.displayName
        case .ambientLevel: return "Ambient level"
        case .focusOnVoice: return "Focus on Voice"
        case .equalizerPreset: return "Equalizer"
        case .equalizerBands: return "Custom EQ levels"
        case .dsee: return "DSEE"
        case .speakToChat: return "Speak-to-Chat"
        }
    }
}

extension SoundScene {

    /// Every setting the scene holds, in the order they're applied.
    var settings: [SceneSetting] {
        var list: [SceneSetting] = []
        if let mode = soundMode { list.append(.soundMode(mode)) }
        if let level = ambientLevel { list.append(.ambientLevel(level)) }
        if let enabled = focusOnVoice { list.append(.focusOnVoice(enabled)) }
        if let preset = equalizerPresetID {
            list.append(.equalizerPreset(preset))
            if let bands = equalizerBands, !bands.isEmpty {
                list.append(.equalizerBands(bands, clearBass: clearBass))
            }
        }
        if let enabled = dsee { list.append(.dsee(enabled)) }
        if let enabled = speakToChat { list.append(.speakToChat(enabled)) }
        return list
    }

    /// What applying the scene to a headset in `status` sends: the scene's
    /// settings the headset has, fitted to it (levels clamped, Clear Bass
    /// added or dropped). A feature the headset hasn't confirmed yet counts
    /// as present, as in the rest of the UI: a headset ignores what it lacks.
    func settingsToApply(for status: SonyDeviceStatus) -> [SceneSetting] {
        settings.compactMap { Self.fitted($0, to: status) }
    }

    /// Settings the scene holds that this headset lacks; applying the scene
    /// leaves them alone.
    func unavailableSettings(for status: SonyDeviceStatus) -> [SceneSetting] {
        settings.filter { Self.fitted($0, to: status) == nil }
    }

    /// "Noise Cancelling, DSEE": what the scene holds that the headset
    /// lacks, or nil. Details of a missing setting (the ambient level of a
    /// missing sound mode, the levels of a missing equalizer) aren't listed.
    func unavailableSummary(for status: SonyDeviceStatus) -> String? {
        let missing = unavailableSettings(for: status)
        let modeMissing = missing.contains { if case .soundMode = $0 { return true } else { return false } }
        let presetMissing = missing.contains { if case .equalizerPreset = $0 { return true } else { return false } }
        let titles = missing.compactMap { (setting: SceneSetting) -> String? in
            switch setting {
            case .ambientLevel, .focusOnVoice: return modeMissing ? nil : setting.title
            case .equalizerBands: return presetMissing ? nil : setting.title
            default: return setting.title
            }
        }
        return titles.isEmpty ? nil : titles.joined(separator: ", ")
    }

    /// The headset already has every setting applying the scene would send.
    /// Features whose state the headset hasn't reported yet count as
    /// different, so a scene isn't shown as current on a guess.
    func isActive(on status: SonyDeviceStatus) -> Bool {
        let settings = settingsToApply(for: status)
        return !settings.isEmpty && settings.allSatisfy { Self.matches($0, status) }
    }

    private static func fitted(_ setting: SceneSetting, to status: SonyDeviceStatus) -> SceneSetting? {
        switch setting {
        case .soundMode(let mode):
            return status.soundControl.supportedModes.contains(mode) ? setting : nil
        case .ambientLevel(let level):
            return status.soundControl.supportedModes.contains(.ambientSound)
                ? .ambientLevel(clampedAmbientLevel(level)) : nil
        case .focusOnVoice:
            return status.soundControl.supportedModes.contains(.ambientSound) ? setting : nil
        case .equalizerPreset:
            return status.supportsEqualizer != false ? setting : nil
        case let .equalizerBands(bands, clearBass):
            guard status.supportsEqualizer != false, let capability = status.equalizer,
                  capability.bandCount == bands.count else { return nil }
            let range = capability.bandRange
            func clamp(_ value: Int) -> Int { min(max(value, range.lowerBound), range.upperBound) }
            return .equalizerBands(bands.map(clamp), clearBass: capability.hasClearBass ? clamp(clearBass ?? 0) : nil)
        case .dsee:
            return status.supportsDSEE != false ? setting : nil
        case .speakToChat:
            return status.supportsSpeakToChat != false ? setting : nil
        }
    }

    /// The headset in `status` already has `setting`.
    private static func matches(_ setting: SceneSetting, _ status: SonyDeviceStatus) -> Bool {
        switch setting {
        case .soundMode(let mode):
            return status.soundMode == mode
        case .ambientLevel(let level):
            return status.ambientLevel == level
        case .focusOnVoice(let enabled):
            return status.focusOnVoice == enabled
        case .equalizerPreset(let id):
            return status.supportsEqualizer == true
                && (status.equalizerPresetID ?? status.equalizerPreset.rawValue) == id
        case let .equalizerBands(bands, clearBass):
            return status.equalizerBands == bands && (clearBass == nil || status.clearBass == clearBass)
        case .dsee(let enabled):
            return status.supportsDSEE == true && status.dseeEnabled == enabled
        case .speakToChat(let enabled):
            return status.supportsSpeakToChat == true && status.speakToChatEnabled == enabled
        }
    }
}

// MARK: - Headsets of any brand

/// What scenes need from a connected headset: what it has now, and how a
/// scene fits it. A Sony headset answers from its full status (the Sony
/// rules above); any other brand from its brand-neutral snapshot.
protocol SceneHeadset {
    /// The settings the headset reports, as a scene.
    func capturedScene(id: UUID, name: String) -> SoundScene
    /// Applying `scene` would change something on this headset.
    func canApply(_ scene: SoundScene) -> Bool
    /// The headset already has everything applying `scene` would send.
    func isActive(_ scene: SoundScene) -> Bool
    /// "Noise Cancelling, DSEE": what the scene holds that the headset lacks.
    func unavailableSummary(of scene: SoundScene) -> String?
    /// The headset's own name for an EQ preset id, on brands other than
    /// Sony (nil on Sony, whose names `SonyEQPreset` has).
    func equalizerPresetName(for id: UInt8) -> String?
}

extension SonyDeviceStatus: SceneHeadset {
    func capturedScene(id: UUID, name: String) -> SoundScene { SoundScene(id: id, name: name, capturing: self) }
    func canApply(_ scene: SoundScene) -> Bool { !scene.settingsToApply(for: self).isEmpty }
    func isActive(_ scene: SoundScene) -> Bool { scene.isActive(on: self) }
    func unavailableSummary(of scene: SoundScene) -> String? { scene.unavailableSummary(for: self) }
    func equalizerPresetName(for id: UInt8) -> String? { nil }
}

/// What applying a scene sends to a brand-neutral headset.
struct HeadsetScenePlan: Equatable {
    var noiseControl: HeadsetNoiseSelection?
    var equalizerPresetID: UInt8?
    /// Extras by id, fitted to the headset's settings, in the scene's key order.
    var extras: [(id: String, value: HeadsetSettingValue)] = []
    /// Titles of what the headset lacks.
    var missing: [String] = []

    var isEmpty: Bool { noiseControl == nil && equalizerPresetID == nil && extras.isEmpty }

    static func == (a: HeadsetScenePlan, b: HeadsetScenePlan) -> Bool {
        a.noiseControl == b.noiseControl && a.equalizerPresetID == b.equalizerPresetID
            && a.extras.map(\.id) == b.extras.map(\.id) && a.extras.map(\.value) == b.extras.map(\.value)
            && a.missing == b.missing
    }
}

extension HeadsetSnapshot: SceneHeadset {

    /// The noise mode, the EQ preset and the sound and voice extras the
    /// headset reported (not its controls or device settings).
    func capturedScene(id: UUID, name: String) -> SoundScene {
        var scene = SoundScene(id: id, name: name)
        scene.noiseControl = noiseControl?.current
        scene.equalizerPresetID = equalizer?.currentID
        scene.equalizerPresetName = equalizer?.currentPreset?.name
        for setting in extras where setting.page == .sound || setting.page == .voice {
            if let value = HeadsetSceneValue(setting.value) { scene.extras[setting.id] = value }
        }
        return scene
    }

    /// What applying `scene` sends: the noise mode if offered (at the scene's
    /// level, or the mode's first option when the scene has no level), the
    /// EQ preset if listed, and each extra the headset has, fitted to it.
    /// Band levels are Sony's (its session applies them).
    func plan(for scene: SoundScene) -> HeadsetScenePlan {
        var plan = HeadsetScenePlan()
        if let wanted = scene.noiseControl {
            let options = noiseControl?.options ?? []
            if options.contains(wanted) {
                plan.noiseControl = wanted
            } else if wanted.level == nil, let first = options.first(where: { $0.mode == wanted.mode }) {
                plan.noiseControl = first
            } else {
                plan.missing.append(wanted.title)
            }
        }
        if let preset = scene.equalizerPresetID {
            if let equalizer = equalizer, equalizer.presets.contains(where: { $0.id == preset }) {
                plan.equalizerPresetID = preset
            } else {
                plan.missing.append("Equalizer")
            }
        }
        for (key, value) in scene.extras.sorted(by: { $0.key < $1.key }) {
            if let setting = extras.first(where: { $0.id == key }), let fitted = value.settingValue(fitting: setting.value) {
                plan.extras.append((key, fitted))
            } else {
                plan.missing.append(extras.first { $0.id == key }?.title ?? SoundScene.extraTitle(key))
            }
        }
        return plan
    }

    func canApply(_ scene: SoundScene) -> Bool { !plan(for: scene).isEmpty }

    func isActive(_ scene: SoundScene) -> Bool {
        let plan = self.plan(for: scene)
        guard !plan.isEmpty else { return false }
        if let wanted = plan.noiseControl, noiseControl?.current != wanted { return false }
        if let preset = plan.equalizerPresetID, equalizer?.currentID != preset { return false }
        for (key, value) in plan.extras where extras.first(where: { $0.id == key })?.value != value {
            return false
        }
        return true
    }

    func unavailableSummary(of scene: SoundScene) -> String? {
        let missing = plan(for: scene).missing
        return missing.isEmpty ? nil : missing.joined(separator: ", ")
    }

    func equalizerPresetName(for id: UInt8) -> String? {
        equalizer?.presets.first { $0.id == id }?.name
    }
}

extension SoundScene {

    /// Applies the scene to a brand other than Sony (Sony's session has its
    /// own `apply(_:)`): what `HeadsetSnapshot.plan(for:)` says, through the
    /// driver, so changes queue while its channel reopens.
    func apply(to driver: HeadsetDriver) {
        let plan = driver.snapshot.plan(for: self)
        if let selection = plan.noiseControl { driver.setNoiseControl(selection) }
        if let preset = plan.equalizerPresetID { driver.setEqualizerPreset(id: preset) }
        for (key, value) in plan.extras { driver.set(settingID: key, value: value) }
    }

    /// A readable name for an extra the headset no longer lists.
    static func extraTitle(_ id: String) -> String {
        switch id {
        case SonySettingID.ambientLevel: return "Ambient level"
        case SonySettingID.focusOnVoice: return "Focus on Voice"
        case SonySettingID.dsee: return "DSEE"
        case SonySettingID.speakToChat: return "Speak-to-Chat"
        default:
            let last = id.split(separator: ".").last.map(String.init) ?? id
            return last.prefix(1).uppercased() + last.dropFirst()
        }
    }
}

// MARK: - Summary

extension SoundScene {

    /// "Ambient 12 · Bass Boost · DSEE on": what the scene sets, for lists.
    var summary: String { summary(on: nil) }

    /// The summary, naming an EQ preset the scene didn't save a name for
    /// from `headset` when the scene comes from a brand other than Sony.
    func summary(on headset: SceneHeadset?) -> String {
        var parts: [String] = []
        switch soundMode {
        case .noiseCancelling?: parts.append(noiseControl?.title ?? SoundMode.noiseCancelling.displayName)
        case .ambientSound?: parts.append(ambientLevel.map { "Ambient \($0)" } ?? SoundMode.ambientSound.displayName)
        case .off?: parts.append("Sound Mode Off")
        case nil: if let selection = noiseControl { parts.append(selection.title) }
        }
        if focusOnVoice == true { parts.append("Focus on Voice") }
        if let title = equalizerTitle(on: headset) { parts.append(title) }
        if let enabled = dsee { parts.append(enabled ? "DSEE on" : "DSEE off") }
        if let enabled = speakToChat { parts.append(enabled ? "Speak-to-Chat on" : "Speak-to-Chat off") }
        for (key, value) in otherExtras.sorted(by: { $0.key < $1.key }) {
            let title = Self.extraTitle(key)
            switch value {
            case .flag(let on): parts.append("\(title) \(on ? "on" : "off")")
            case .number(let number): parts.append("\(title) \(number)")
            case .text: parts.append(title)
            }
        }
        return parts.isEmpty ? "No settings" : parts.joined(separator: " · ")
    }

    /// The EQ preset's name, or nil without a preset. A preset id means
    /// something different on each brand, so: the name saved with the scene;
    /// else, for a scene from another brand (or one that could be from the
    /// connected one), that headset's name for it, or "Equalizer"; else
    /// Sony's name, as scenes always showed.
    func equalizerTitle(on headset: SceneHeadset? = nil) -> String? {
        guard let preset = equalizerPresetID else { return nil }
        if let name = equalizerPresetName, !name.isEmpty { return name }
        let headsetName = headset?.equalizerPresetName(for: preset)
        if isFromOtherBrand || (!hasSonyOnlySettings && headsetName != nil) {
            return headsetName ?? "Equalizer"
        }
        return preset == SonyEQPreset.off.rawValue ? "EQ Off" : EqualizerPresetInfo.displayName(for: preset)
    }

    /// Holds something only another brand saves: its own settings, a noise
    /// level, or a noise mode Sony doesn't have.
    var isFromOtherBrand: Bool {
        !otherExtras.isEmpty || noiseControl?.level != nil || (noiseControl != nil && soundMode == nil)
    }

    /// Holds something only a Sony headset saves.
    private var hasSonyOnlySettings: Bool {
        ambientLevel != nil || focusOnVoice != nil || dsee != nil || speakToChat != nil
            || equalizerBands != nil || clearBass != nil
    }
}

// MARK: - Coding

/// The stored form is the one from before brands other than Sony: a Sony
/// scene is written with exactly the keys it always had (`soundMode`,
/// `ambientLevel`, `focusOnVoice`, `equalizerPreset`, `equalizerBands`,
/// `clearBass`, `dsee`, `speakToChat`), so scenes saved by any version read
/// the same, and an older version still reads scenes saved by this one. What
/// those keys can't say is added under new keys that older versions ignore:
/// `noiseMode` (a mode Sony lacks), `noiseLevel` and `extras` (other
/// brands' settings by id) and `equalizerPresetName` (the preset's name on
/// another brand).
extension SoundScene: Codable {

    private enum CodingKeys: String, CodingKey {
        case id, name, soundMode, ambientLevel, focusOnVoice
        case equalizerPresetID = "equalizerPreset"
        case equalizerBands, clearBass, dsee, speakToChat
        case noiseMode, noiseLevel, extras, equalizerPresetName
    }

    /// Lenient: a value this version doesn't understand (a newer sound mode,
    /// a wrong type) is dropped instead of losing the whole scene. Only the
    /// id and name are required.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        if let raw = try? container.decodeIfPresent(String.self, forKey: .soundMode) {
            soundMode = SoundMode(rawValue: raw)
        }
        if let raw = try? container.decodeIfPresent(String.self, forKey: .noiseMode),
           let mode = HeadsetNoiseMode(rawValue: raw) {
            noiseControl = HeadsetNoiseSelection(mode)
        }
        if noiseControl != nil, let raw = try? container.decodeIfPresent(String.self, forKey: .noiseLevel) {
            noiseControl?.level = HeadsetNoiseLevel(rawValue: raw)
        }
        if let stored = try? container.decodeIfPresent([String: LenientValue].self, forKey: .extras) {
            for (key, value) in stored where !Self.sonyExtraIDs.contains(key) {
                if let value = value.value { extras[key] = value }
            }
        }
        ambientLevel = (try? container.decodeIfPresent(Int.self, forKey: .ambientLevel))
            .map(Self.clampedAmbientLevel)
        focusOnVoice = try? container.decodeIfPresent(Bool.self, forKey: .focusOnVoice)
        equalizerPresetID = (try? container.decodeIfPresent(Int.self, forKey: .equalizerPresetID))
            .flatMap { UInt8(exactly: $0) }
        equalizerBands = try? container.decodeIfPresent([Int].self, forKey: .equalizerBands)
        clearBass = try? container.decodeIfPresent(Int.self, forKey: .clearBass)
        if equalizerPresetID != nil {
            equalizerPresetName = try? container.decodeIfPresent(String.self, forKey: .equalizerPresetName)
        }
        dsee = try? container.decodeIfPresent(Bool.self, forKey: .dsee)
        speakToChat = try? container.decodeIfPresent(Bool.self, forKey: .speakToChat)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        if let selection = noiseControl {
            if let mode = SoundMode(selection) {
                try container.encode(mode.rawValue, forKey: .soundMode)
            } else {
                try container.encode(selection.mode.rawValue, forKey: .noiseMode)
            }
            try container.encodeIfPresent(selection.level?.rawValue, forKey: .noiseLevel)
        }
        try container.encodeIfPresent(ambientLevel, forKey: .ambientLevel)
        try container.encodeIfPresent(focusOnVoice, forKey: .focusOnVoice)
        try container.encodeIfPresent(equalizerPresetID, forKey: .equalizerPresetID)
        try container.encodeIfPresent(equalizerBands, forKey: .equalizerBands)
        try container.encodeIfPresent(clearBass, forKey: .clearBass)
        if equalizerPresetID != nil {
            try container.encodeIfPresent(equalizerPresetName, forKey: .equalizerPresetName)
        }
        try container.encodeIfPresent(dsee, forKey: .dsee)
        try container.encodeIfPresent(speakToChat, forKey: .speakToChat)
        let others = otherExtras
        if !others.isEmpty { try container.encode(others, forKey: .extras) }
    }

    /// One extra, or nil if it isn't a value this version can read.
    private struct LenientValue: Decodable {
        let value: HeadsetSceneValue?
        init(from decoder: Decoder) throws {
            value = try? HeadsetSceneValue(from: decoder)
        }
    }
}

// MARK: - Library

/// The saved scenes in the user's order, and how they're stored: a JSON
/// array (UTF-8 text) under `defaultsKey` in UserDefaults.
struct SceneLibrary: Equatable {
    static let defaultsKey = "savedScenes"

    private(set) var scenes: [SoundScene]

    /// Drops repeated IDs (the first one wins) and tidies names.
    init(scenes: [SoundScene] = []) {
        var seen = Set<UUID>()
        self.scenes = scenes.compactMap { scene -> SoundScene? in
            guard seen.insert(scene.id).inserted else { return nil }
            var tidy = scene
            tidy.name = SoundScene.normalizedName(scene.name) ?? "Scene"
            return tidy
        }
    }

    func scene(withID id: UUID) -> SoundScene? {
        scenes.first { $0.id == id }
    }

    // MARK: Editing

    /// Saves what the headset reports as a new scene at the end of the list.
    /// nil if the name is blank or the headset reports nothing to save.
    @discardableResult
    mutating func add(named name: String, capturing headset: SceneHeadset, id: UUID = UUID()) -> SoundScene? {
        guard let name = SoundScene.normalizedName(name) else { return nil }
        let scene = headset.capturedScene(id: id, name: name)
        guard !scene.isEmpty else { return nil }
        scenes.append(scene)
        return scene
    }

    /// Updates a scene from what the headset reports (see `SoundScene.capture`).
    @discardableResult
    mutating func update(_ id: UUID, capturing headset: SceneHeadset) -> Bool {
        guard let index = scenes.firstIndex(where: { $0.id == id }) else { return false }
        return scenes[index].capture(headset)
    }

    @discardableResult
    mutating func rename(_ id: UUID, to name: String) -> Bool {
        guard let name = SoundScene.normalizedName(name),
              let index = scenes.firstIndex(where: { $0.id == id }) else { return false }
        scenes[index].name = name
        return true
    }

    mutating func remove(_ id: UUID) {
        scenes.removeAll { $0.id == id }
    }

    /// "Scene 1", "Scene 2"…: the first one not taken.
    var suggestedName: String {
        let taken = Set(scenes.map { $0.name.lowercased() })
        var number = 1
        while taken.contains("scene \(number)") { number += 1 }
        return "Scene \(number)"
    }

    // MARK: Storage

    /// Reads a stored list. Entries this version can't read are skipped;
    /// anything that isn't a JSON array gives an empty library.
    init(jsonData: Data) {
        let entries = (try? JSONDecoder().decode([LenientEntry].self, from: jsonData)) ?? []
        self.init(scenes: entries.compactMap(\.scene))
    }

    var jsonData: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(scenes)) ?? Data("[]".utf8)
    }

    static func load(from defaults: UserDefaults) -> SceneLibrary {
        if let text = defaults.string(forKey: defaultsKey) { return SceneLibrary(jsonData: Data(text.utf8)) }
        if let data = defaults.data(forKey: defaultsKey) { return SceneLibrary(jsonData: data) }
        return SceneLibrary()
    }

    func save(to defaults: UserDefaults) {
        if scenes.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else {
            defaults.set(String(decoding: jsonData, as: UTF8.self), forKey: Self.defaultsKey)
        }
    }

    /// One array element, or nil if it isn't a scene this version can read.
    private struct LenientEntry: Decodable {
        let scene: SoundScene?
        init(from decoder: Decoder) throws {
            scene = try? SoundScene(from: decoder)
        }
    }
}
