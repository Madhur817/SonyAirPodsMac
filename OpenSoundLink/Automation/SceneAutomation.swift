//
//  SceneAutomation.swift
//  OpenSoundLink
//
//  Scene rules: apply a saved scene when headphones connect, when an app
//  comes to the front, or at a time of day. This file holds the rule model,
//  how the rules are stored (a JSON array in UserDefaults, next to
//  `savedScenes`), the schedule arithmetic, and the engine that decides
//  which scene a trigger applies.
//
//  Foundation-only: built with the protocol core in the HeadsetCore SwiftPM
//  target and unit-tested there. AutomationController.swift feeds it events
//  (headset ready, frontmost app, clock, status) and sends what it returns
//  through SonyBluetoothManager.applyScene(_:).
//

import Foundation

// MARK: - Rule

/// Applies `sceneID` when `trigger` fires.
struct SceneRule: Identifiable, Equatable {
    var id: UUID
    var sceneID: UUID
    var isEnabled: Bool
    var trigger: SceneTrigger

    init(id: UUID = UUID(), sceneID: UUID, isEnabled: Bool = true, trigger: SceneTrigger) {
        self.id = id
        self.sceneID = sceneID
        self.isEnabled = isEnabled
        self.trigger = trigger
    }
}

enum SceneTrigger: Equatable {
    /// Headphones finish connecting (once per connection).
    case headsetConnects(HeadsetMatch)
    /// An app becomes the frontmost app.
    case appActivates(AppTrigger)
    /// A time of day on chosen weekdays.
    case schedule(ScheduleTime)

    enum Kind: String, CaseIterable, Identifiable {
        case headsetConnects, appActivates, schedule
        var id: String { rawValue }
    }

    var kind: Kind {
        switch self {
        case .headsetConnects: return .headsetConnects
        case .appActivates: return .appActivates
        case .schedule: return .schedule
        }
    }
}

/// Which headphones a connect rule is for. With neither an address nor a
/// name it's for any headset. The address wins when both are set; the name
/// is kept to show in the list (and matches if the address is missing).
struct HeadsetMatch: Equatable {
    var address: String?
    var name: String?

    static let any = HeadsetMatch()

    var isAny: Bool { HeadsetMatch.normalizedAddress(address) == nil && (name ?? "").isEmpty }

    func matches(address otherAddress: String, name otherName: String) -> Bool {
        if let mine = HeadsetMatch.normalizedAddress(address) {
            return mine == HeadsetMatch.normalizedAddress(otherAddress)
        }
        if let mine = name, !mine.isEmpty {
            return mine.compare(otherName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        return true
    }

    /// "AC-80-0A-12-34-56", "ac:80:0a:12:34:56" and "ac800a123456" are the
    /// same address. nil for anything that isn't 12 hex digits.
    static func normalizedAddress(_ raw: String?) -> String? {
        guard let raw = raw else { return nil }
        let hex = raw.lowercased().filter { $0.isHexDigit }
        let separators = raw.filter { !$0.isHexDigit }
        guard hex.count == 12, separators.allSatisfy({ ":-. ".contains($0) }) else { return nil }
        return hex
    }
}

/// An app-in-front rule.
struct AppTrigger: Equatable {
    var bundleID: String
    /// For the list; the bundle ID is what matches.
    var appName: String
    var onLeave: AppLeaveAction

    init(bundleID: String, appName: String, onLeave: AppLeaveAction = .restorePrevious) {
        self.bundleID = bundleID
        self.appName = appName
        self.onLeave = onLeave
    }

    func matches(bundleID other: String?) -> Bool {
        guard let other = other else { return false }
        return bundleID.caseInsensitiveCompare(other) == .orderedSame
    }
}

/// What happens when the app of an app rule is no longer in front. A manual
/// change, or another rule firing, while the app is in front cancels it.
enum AppLeaveAction: Equatable {
    /// Put back the settings the headset had before the app came to the front.
    case restorePrevious
    /// Leave the headset as it is.
    case keepSettings
    /// Apply another saved scene.
    case applyScene(UUID)
}

/// A time of day (local time) on some weekdays.
struct ScheduleTime: Equatable {
    var hour: Int
    var minute: Int
    /// Calendar weekdays, 1 = Sunday … 7 = Saturday. Empty means every day.
    var weekdays: Set<Int>

    init(hour: Int, minute: Int, weekdays: Set<Int> = []) {
        self.hour = min(max(hour, 0), 23)
        self.minute = min(max(minute, 0), 59)
        self.weekdays = weekdays.filter { (1...7).contains($0) }
    }

    static let everyDay: Set<Int> = Set(1...7)
    static let workdays: Set<Int> = [2, 3, 4, 5, 6]
    static let weekend: Set<Int> = [1, 7]

    func runs(onWeekday weekday: Int) -> Bool {
        weekdays.isEmpty || weekdays.contains(weekday)
    }

    /// The last time at or before `date` this schedule came round, looking
    /// back at most a week. nil if no weekday is chosen that exists.
    func lastOccurrence(atOrBefore date: Date, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for: date)
        for daysBack in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: -daysBack, to: today),
                  runs(onWeekday: calendar.component(.weekday, from: day)),
                  let time = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                  time <= date else { continue }
            return time
        }
        return nil
    }

    /// The next time after `date` this schedule comes round.
    func nextOccurrence(after date: Date, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for: date)
        for daysAhead in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: daysAhead, to: today),
                  runs(onWeekday: calendar.component(.weekday, from: day)),
                  let time = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                  time > date else { continue }
            return time
        }
        return nil
    }

    /// "Every day", "Weekdays", "Weekends" or "Mon, Wed, Fri" (in the
    /// calendar's locale, starting on its first weekday).
    func weekdaySummary(calendar: Calendar) -> String {
        let days = weekdays.isEmpty ? ScheduleTime.everyDay : weekdays
        if days == ScheduleTime.everyDay { return "Every day" }
        if days == ScheduleTime.workdays { return "Weekdays" }
        if days == ScheduleTime.weekend { return "Weekends" }
        let symbols = calendar.shortWeekdaySymbols
        return ScheduleTime.orderedWeekdays(calendar: calendar)
            .filter { days.contains($0) }
            .map { symbols[$0 - 1] }
            .joined(separator: ", ")
    }

    /// 1…7 starting at the calendar's first weekday (Monday in most of Europe).
    static func orderedWeekdays(calendar: Calendar) -> [Int] {
        let first = min(max(calendar.firstWeekday, 1), 7)
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }
}

// MARK: - Describing

extension SceneRule {
    /// "When any headphones connect", "When Zoom is in front": the trigger,
    /// for the rule list. Schedule times are formatted by the UI.
    var triggerSummary: String {
        switch trigger {
        case .headsetConnects(let match):
            if match.isAny { return "When any headphones connect" }
            return "When \(match.name ?? match.address ?? "these headphones") connect"
        case .appActivates(let app):
            return "When \(app.appName) is in front"
        case .schedule:
            return "On a schedule"
        }
    }

    /// What happens after an app rule's app leaves the front.
    func leaveSummary(sceneName: (UUID) -> String?) -> String? {
        guard case .appActivates(let app) = trigger else { return nil }
        switch app.onLeave {
        case .restorePrevious: return "Afterwards, goes back to the previous settings"
        case .keepSettings: return "Afterwards, keeps the settings"
        case .applyScene(let id): return "Afterwards, applies “\(sceneName(id) ?? "a deleted scene")”"
        }
    }
}

// MARK: - Coding

extension SceneRule: Codable {

    private enum CodingKeys: String, CodingKey {
        case id, scene, enabled, trigger
        // trigger fields
        case address, name, bundleID, appName, onLeave, onLeaveScene, hour, minute, weekdays
    }

    /// Lenient like scenes: a rule this version can't read throws and is
    /// skipped by SceneRuleList, the others survive.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        sceneID = try container.decode(UUID.self, forKey: .scene)
        isEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        switch try container.decode(String.self, forKey: .trigger) {
        case SceneTrigger.Kind.headsetConnects.rawValue:
            trigger = .headsetConnects(HeadsetMatch(
                address: try? container.decodeIfPresent(String.self, forKey: .address),
                name: try? container.decodeIfPresent(String.self, forKey: .name)))
        case SceneTrigger.Kind.appActivates.rawValue:
            let bundleID = try container.decode(String.self, forKey: .bundleID)
            guard !bundleID.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .bundleID, in: container, debugDescription: "empty")
            }
            let appName = (try? container.decodeIfPresent(String.self, forKey: .appName)) ?? nil
            var onLeave = AppLeaveAction.restorePrevious
            switch (try? container.decodeIfPresent(String.self, forKey: .onLeave)) ?? nil {
            case "keep": onLeave = .keepSettings
            case "scene":
                if let id = (try? container.decodeIfPresent(UUID.self, forKey: .onLeaveScene)) ?? nil {
                    onLeave = .applyScene(id)
                }
            default: break
            }
            trigger = .appActivates(AppTrigger(bundleID: bundleID, appName: appName ?? bundleID, onLeave: onLeave))
        case SceneTrigger.Kind.schedule.rawValue:
            let weekdays = (try? container.decodeIfPresent([Int].self, forKey: .weekdays)) ?? nil
            trigger = .schedule(ScheduleTime(hour: try container.decode(Int.self, forKey: .hour),
                                             minute: try container.decode(Int.self, forKey: .minute),
                                             weekdays: Set(weekdays ?? [])))
        default:
            throw DecodingError.dataCorruptedError(forKey: .trigger, in: container, debugDescription: "unknown trigger")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(sceneID, forKey: .scene)
        try container.encode(isEnabled, forKey: .enabled)
        try container.encode(trigger.kind.rawValue, forKey: .trigger)
        switch trigger {
        case .headsetConnects(let match):
            try container.encodeIfPresent(match.address, forKey: .address)
            try container.encodeIfPresent(match.name, forKey: .name)
        case .appActivates(let app):
            try container.encode(app.bundleID, forKey: .bundleID)
            try container.encode(app.appName, forKey: .appName)
            switch app.onLeave {
            case .restorePrevious: try container.encode("restore", forKey: .onLeave)
            case .keepSettings: try container.encode("keep", forKey: .onLeave)
            case .applyScene(let id):
                try container.encode("scene", forKey: .onLeave)
                try container.encode(id, forKey: .onLeaveScene)
            }
        case .schedule(let time):
            try container.encode(time.hour, forKey: .hour)
            try container.encode(time.minute, forKey: .minute)
            try container.encode(time.weekdays.sorted(), forKey: .weekdays)
        }
    }
}

// MARK: - List

/// The rules in the user's order, stored as a JSON array (UTF-8 text) under
/// `defaultsKey`. Earlier rules win when two match the same event.
struct SceneRuleList: Equatable {
    static let defaultsKey = "sceneRules"

    private(set) var rules: [SceneRule]

    init(rules: [SceneRule] = []) {
        var seen = Set<UUID>()
        self.rules = rules.filter { seen.insert($0.id).inserted }
    }

    func rule(withID id: UUID) -> SceneRule? { rules.first { $0.id == id } }

    /// Adds a new rule, or replaces the one with the same ID.
    mutating func save(_ rule: SceneRule) {
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[index] = rule
        } else {
            rules.append(rule)
        }
    }

    mutating func setEnabled(_ id: UUID, _ enabled: Bool) {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[index].isEnabled = enabled
    }

    mutating func remove(_ id: UUID) {
        rules.removeAll { $0.id == id }
    }

    init(jsonData: Data) {
        let entries = (try? JSONDecoder().decode([LenientEntry].self, from: jsonData)) ?? []
        self.init(rules: entries.compactMap(\.rule))
    }

    var jsonData: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(rules)) ?? Data("[]".utf8)
    }

    static func load(from defaults: UserDefaults) -> SceneRuleList {
        if let text = defaults.string(forKey: defaultsKey) { return SceneRuleList(jsonData: Data(text.utf8)) }
        if let data = defaults.data(forKey: defaultsKey) { return SceneRuleList(jsonData: data) }
        return SceneRuleList()
    }

    func save(to defaults: UserDefaults) {
        if rules.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else {
            defaults.set(String(decoding: jsonData, as: UTF8.self), forKey: Self.defaultsKey)
        }
    }

    private struct LenientEntry: Decodable {
        let rule: SceneRule?
        init(from decoder: Decoder) throws {
            rule = try? SceneRule(from: decoder)
        }
    }
}

// MARK: - Engine

/// Decides what the rules apply. It's fed events and returns the scenes to
/// send, in order; it sends nothing itself.
///
/// - Headset connects: the first enabled rule for this headset (by address
///   or name) wins over the first rule for any headset. If the frontmost app
///   has a rule, that one applies after it.
/// - App comes to the front: its rule applies. The settings before it are
///   remembered (or the scene to apply instead), and put back when the app
///   leaves the front, unless a manual change or another rule came in
///   between: then the newer settings stay. Moving between two apps with
///   rules keeps the settings from before the first one.
/// - Schedule: a rule fires once when its time comes round. A time missed by
///   more than `scheduleGrace` (the Mac was asleep) is skipped.
/// - Manual changes: the headset leaving the settings of the last automatic
///   change (from the app, the headset's buttons, a shortcut, the URL scheme)
///   counts as one, and wins until the next trigger fires.
///
/// The scene list is passed in with each event, so a renamed or deleted
/// scene is picked up at once. A rule whose scene is gone does nothing.
struct SceneAutomationEngine {

    static let scheduleGrace: TimeInterval = 10 * 60
    /// Status changes this soon after an automatic change are the headset
    /// catching up, not the user.
    static let settleTime: TimeInterval = 2

    var rules: [SceneRule]

    /// The app rule whose app is in front (whether or not a headset is
    /// connected).
    private(set) var activeAppRuleID: UUID?
    /// What leaving the app applies; nil once a manual change or another
    /// rule took over.
    private(set) var pendingLeave: SoundScene?
    /// The settings sent by the last automatic change, to tell a manual
    /// change from the headset confirming ours.
    private(set) var lastAutomatic: SoundScene?
    private var lastAutomaticAt: Date?
    private var lastAutomaticConfirmed = false

    init(rules: [SceneRule] = []) {
        self.rules = rules
    }

    // MARK: Events

    /// A headset finished connecting. `status` is what it reports.
    mutating func headsetReady(address: String, name: String, status: SonyDeviceStatus, scenes: [SoundScene],
                               frontmostApp: String?, now: Date) -> [SoundScene] {
        pendingLeave = nil
        var result: [SoundScene] = []
        let connectRules = enabled.compactMap { rule -> (SceneRule, HeadsetMatch)? in
            if case .headsetConnects(let match) = rule.trigger { return (rule, match) }
            return nil
        }
        let specific = connectRules.first { !$0.1.isAny && $0.1.matches(address: address, name: name) }
        let any = connectRules.first { $0.1.isAny }
        if let rule = (specific ?? any)?.0, let scene = scene(rule.sceneID, in: scenes) {
            result.append(scene)
        }
        // The app in front may have a rule; it's the more specific context.
        activeAppRuleID = nil
        if let (rule, app) = appRule(for: frontmostApp), let scene = scene(rule.sceneID, in: scenes) {
            activeAppRuleID = rule.id
            pendingLeave = leaveScene(for: app, before: result.last ?? capture(status, app: app), scenes: scenes)
            result.append(scene)
        } else if let (rule, _) = appRule(for: frontmostApp) {
            activeAppRuleID = rule.id
        }
        noteAutomatic(result.last, now: now)
        return result
    }

    /// The headset disconnected: what was remembered was for it.
    mutating func headsetDisconnected() {
        pendingLeave = nil
        lastAutomatic = nil
        lastAutomaticAt = nil
    }

    /// Another app came to the front. `status` is nil while no headset is
    /// connected.
    mutating func frontmostAppChanged(to bundleID: String?, status: SonyDeviceStatus?, scenes: [SoundScene],
                                      now: Date) -> [SoundScene] {
        let previousRuleID = activeAppRuleID
        let next = appRule(for: bundleID)
        if let next = next, next.0.id == previousRuleID { return [] }   // same rule, still in front
        activeAppRuleID = next?.0.id

        guard let status = status else {
            pendingLeave = nil
            return []
        }
        var result: [SoundScene] = []
        if let (rule, app) = next, let scene = scene(rule.sceneID, in: scenes) {
            // From one rule's app to another's: keep what was there before the first.
            let before: SoundScene
            if previousRuleID != nil, let pending = pendingLeave, case .restorePrevious = app.onLeave {
                before = pending
            } else {
                before = capture(status, app: app)
            }
            pendingLeave = leaveScene(for: app, before: before, scenes: scenes)
            result.append(scene)
        } else if previousRuleID != nil {
            if let leave = pendingLeave { result.append(leave) }
            pendingLeave = nil
        }
        if !result.isEmpty { noteAutomatic(result.last, now: now) }
        return result
    }

    /// The clock moved from `from` to `to` (a timer tick or a wake from
    /// sleep). Returns the scene of the schedule rule that came round last
    /// in that span, if any; nil `status` (no headset) applies nothing.
    mutating func clockAdvanced(from: Date, to: Date, calendar: Calendar, status: SonyDeviceStatus?,
                                scenes: [SoundScene]) -> [SoundScene] {
        guard to > from else { return [] }
        var best: (time: Date, scene: SoundScene)?
        for rule in enabled {
            guard case .schedule(let time) = rule.trigger,
                  let last = time.lastOccurrence(atOrBefore: to, calendar: calendar),
                  last > from, to.timeIntervalSince(last) <= Self.scheduleGrace,
                  let scene = scene(rule.sceneID, in: scenes) else { continue }
            if best == nil || last > best!.time { best = (last, scene) }
        }
        guard let fire = best, status != nil else { return [] }
        pendingLeave = nil
        noteAutomatic(fire.scene, now: to)
        return [fire.scene]
    }

    /// The headset's settings changed. If they left what the last automatic
    /// change set, that's a manual change: leaving the app keeps it.
    mutating func statusChanged(_ status: SonyDeviceStatus, now: Date) {
        guard let applied = lastAutomatic else { return }
        if applied.isActive(on: status) {
            lastAutomaticConfirmed = true
            return
        }
        let settled = lastAutomaticAt.map { now.timeIntervalSince($0) >= Self.settleTime } ?? true
        guard lastAutomaticConfirmed, settled else { return }
        manualChange()
    }

    /// The user changed something by hand (or through a shortcut or URL).
    mutating func manualChange() {
        pendingLeave = nil
        lastAutomatic = nil
        lastAutomaticAt = nil
        lastAutomaticConfirmed = false
    }

    // MARK: Helpers

    private var enabled: [SceneRule] { rules.filter(\.isEnabled) }

    private func appRule(for bundleID: String?) -> (SceneRule, AppTrigger)? {
        for rule in enabled {
            if case .appActivates(let app) = rule.trigger, app.matches(bundleID: bundleID) { return (rule, app) }
        }
        return nil
    }

    private func scene(_ id: UUID, in scenes: [SoundScene]) -> SoundScene? {
        scenes.first { $0.id == id && !$0.isEmpty }
    }

    private func capture(_ status: SonyDeviceStatus, app: AppTrigger) -> SoundScene {
        SoundScene(name: "Before \(app.appName)", capturing: status)
    }

    private func leaveScene(for app: AppTrigger, before: SoundScene, scenes: [SoundScene]) -> SoundScene? {
        switch app.onLeave {
        case .restorePrevious: return before.isEmpty ? nil : before
        case .keepSettings: return nil
        case .applyScene(let id): return scene(id, in: scenes)
        }
    }

    private mutating func noteAutomatic(_ scene: SoundScene?, now: Date) {
        guard let scene = scene else { return }
        lastAutomatic = scene
        lastAutomaticAt = now
        lastAutomaticConfirmed = false
    }
}

// MARK: - Cycling scenes

extension SceneLibrary {

    /// The scene a "next scene" shortcut applies: the one after the scene the
    /// headset is in (or after `lastCycled` if none matches), skipping scenes
    /// with nothing for this headset. nil if no scene applies.
    func sceneToCycle(from status: SonyDeviceStatus, lastCycled: UUID?) -> SoundScene? {
        let usable = scenes.filter { !$0.settingsToApply(for: status).isEmpty }
        guard !usable.isEmpty else { return nil }
        let current = usable.firstIndex { $0.isActive(on: status) }
            ?? usable.firstIndex { $0.id == lastCycled }
        guard let index = current else { return usable[0] }
        return usable[(index + 1) % usable.count]
    }

    /// A scene by name (case- and accent-insensitive) or UUID string.
    func scene(named name: String) -> SoundScene? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = UUID(uuidString: trimmed), let scene = scene(withID: id) { return scene }
        return scenes.first {
            $0.name.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }
}
