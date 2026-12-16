//
//  SoundScene.swift
//  OpenSoundLink
//
//  Scenes: named sets of sound settings that apply in one click. This file
//  holds the model, what a scene captures from the headset, what applying it
//  sends to a given headset, and how the list is stored (a JSON array in
//  UserDefaults).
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

    var soundMode: SoundMode?
    /// 1…20. Saved only with Ambient Sound, the one mode that uses it.
    var ambientLevel: Int?
    /// Saved only with Ambient Sound.
    var focusOnVoice: Bool?
    var equalizerPresetID: UInt8?
    /// Band levels (dB steps around 0) of a preset the user edits (Manual,
    /// Custom…). Fixed presets need only their ID.
    var equalizerBands: [Int]?
    /// Clear Bass, saved with the bands on headsets that have it.
    var clearBass: Int?
    var dsee: Bool?
    var speakToChat: Bool?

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

    /// Nothing to apply.
    var isEmpty: Bool { settings.isEmpty }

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
    static func canCapture(_ status: SonyDeviceStatus) -> Bool {
        !SoundScene(name: "", capturing: status).isEmpty
    }

    /// Takes the settings `status` reports and keeps the saved value of each
    /// one it doesn't, so a scene used with two headsets keeps what only the
    /// other one has. The sound mode with its ambient level and Focus on
    /// Voice, and the preset with its band levels, are replaced as groups.
    /// Returns false (and changes nothing) if `status` reports nothing.
    @discardableResult
    mutating func capture(_ status: SonyDeviceStatus) -> Bool {
        let current = SoundScene(id: id, name: name, capturing: status)
        guard !current.isEmpty else { return false }
        if current.soundMode != nil {
            soundMode = current.soundMode
            ambientLevel = current.ambientLevel
            focusOnVoice = current.focusOnVoice
        }
        if current.equalizerPresetID != nil {
            equalizerPresetID = current.equalizerPresetID
            equalizerBands = current.equalizerBands
            clearBass = current.clearBass
        }
        if let value = current.dsee { dsee = value }
        if let value = current.speakToChat { speakToChat = value }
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

// MARK: - Other brands

extension SoundScene {

    /// Applies the scene to a brand other than Sony (Sony's session has its
    /// own `apply(_:)`): the sound mode and the EQ preset, if the headset
    /// offers them. Sony's own settings (ambient level, DSEE…) are skipped.
    func apply(to driver: HeadsetDriver) {
        let snapshot = driver.snapshot
        if let selection = soundMode?.headsetSelection, let control = snapshot.noiseControl,
           control.options.contains(selection) {
            driver.setNoiseControl(selection)
        }
        if let preset = equalizerPresetID, let equalizer = snapshot.equalizer,
           equalizer.presets.contains(where: { $0.id == preset }) {
            driver.setEqualizerPreset(id: preset)
        }
    }
}

// MARK: - Summary

extension SoundScene {

    /// "Ambient 12 · Bass Boost · DSEE on": what the scene sets, for lists.
    var summary: String {
        var parts: [String] = []
        switch soundMode {
        case .noiseCancelling?: parts.append(SoundMode.noiseCancelling.displayName)
        case .ambientSound?: parts.append(ambientLevel.map { "Ambient \($0)" } ?? SoundMode.ambientSound.displayName)
        case .off?: parts.append("Sound Mode Off")
        case nil: break
        }
        if focusOnVoice == true { parts.append("Focus on Voice") }
        if let preset = equalizerPresetID {
            parts.append(preset == SonyEQPreset.off.rawValue ? "EQ Off" : EqualizerPresetInfo.displayName(for: preset))
        }
        if let enabled = dsee { parts.append(enabled ? "DSEE on" : "DSEE off") }
        if let enabled = speakToChat { parts.append(enabled ? "Speak-to-Chat on" : "Speak-to-Chat off") }
        return parts.isEmpty ? "No settings" : parts.joined(separator: " · ")
    }
}

// MARK: - Coding

extension SoundScene: Codable {

    private enum CodingKeys: String, CodingKey {
        case id, name, soundMode, ambientLevel, focusOnVoice
        case equalizerPresetID = "equalizerPreset"
        case equalizerBands, clearBass, dsee, speakToChat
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
        ambientLevel = (try? container.decodeIfPresent(Int.self, forKey: .ambientLevel))
            .map(Self.clampedAmbientLevel)
        focusOnVoice = try? container.decodeIfPresent(Bool.self, forKey: .focusOnVoice)
        equalizerPresetID = (try? container.decodeIfPresent(Int.self, forKey: .equalizerPresetID))
            .flatMap { UInt8(exactly: $0) }
        equalizerBands = try? container.decodeIfPresent([Int].self, forKey: .equalizerBands)
        clearBass = try? container.decodeIfPresent(Int.self, forKey: .clearBass)
        dsee = try? container.decodeIfPresent(Bool.self, forKey: .dsee)
        speakToChat = try? container.decodeIfPresent(Bool.self, forKey: .speakToChat)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(soundMode?.rawValue, forKey: .soundMode)
        try container.encodeIfPresent(ambientLevel, forKey: .ambientLevel)
        try container.encodeIfPresent(focusOnVoice, forKey: .focusOnVoice)
        try container.encodeIfPresent(equalizerPresetID, forKey: .equalizerPresetID)
        try container.encodeIfPresent(equalizerBands, forKey: .equalizerBands)
        try container.encodeIfPresent(clearBass, forKey: .clearBass)
        try container.encodeIfPresent(dsee, forKey: .dsee)
        try container.encodeIfPresent(speakToChat, forKey: .speakToChat)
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

    /// Saves what `status` reports as a new scene at the end of the list.
    /// nil if the name is blank or the headset reports nothing to save.
    @discardableResult
    mutating func add(named name: String, capturing status: SonyDeviceStatus, id: UUID = UUID()) -> SoundScene? {
        guard let name = SoundScene.normalizedName(name) else { return nil }
        let scene = SoundScene(id: id, name: name, capturing: status)
        guard !scene.isEmpty else { return nil }
        scenes.append(scene)
        return scene
    }

    /// Updates a scene from what `status` reports (see `SoundScene.capture`).
    @discardableResult
    mutating func update(_ id: UUID, capturing status: SonyDeviceStatus) -> Bool {
        guard let index = scenes.firstIndex(where: { $0.id == id }) else { return false }
        return scenes[index].capture(status)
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
