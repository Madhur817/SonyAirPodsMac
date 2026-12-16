//
//  SceneRulesSection.swift
//  OpenSoundLink
//
//  The Automation section of the Scenes page: the scene rules, each with a
//  switch, and a sheet to add or edit one. The rules themselves are in
//  SceneAutomation.swift; AutomationController runs them.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SceneRulesSection: View {
    @ObservedObject var automation: AutomationController
    @ObservedObject var scenes: SceneStore
    @ObservedObject var state: SonyHeadphoneState

    @State private var draft: RuleDraft?
    @State private var ruleToDelete: SceneRule?

    var body: some View {
        Section {
            ForEach(automation.rules) { rule in
                SceneRuleRow(rule: rule,
                             sceneName: { scenes.library.scene(withID: $0)?.name },
                             isEnabled: Binding(get: { rule.isEnabled },
                                                set: { automation.setRule(rule.id, enabled: $0) }),
                             onEdit: { draft = RuleDraft(rule) },
                             onDelete: { ruleToDelete = rule })
            }
            LabeledContent {
                Button("Add Rule…") { draft = RuleDraft(sceneID: scenes.scenes.first?.id) }
                    .disabled(scenes.scenes.isEmpty)
            } label: {
                RowLabel("Apply Scenes Automatically", detail: scenes.scenes.isEmpty
                         ? "Save a scene first."
                         : "When headphones connect, when an app is in front, or at a time of day.")
            }
            .sheet(item: $draft) { draft in
                SceneRuleSheet(draft: draft, scenes: scenes.scenes,
                               connectedHeadset: state.isDeviceConnected && !state.deviceAddress.isEmpty
                                   ? HeadsetMatch(address: state.deviceAddress, name: state.deviceName) : nil) { rule in
                    automation.saveRule(rule)
                }
            }
            .confirmationDialog("Delete this rule?",
                                isPresented: Binding(get: { ruleToDelete != nil },
                                                     set: { if !$0 { ruleToDelete = nil } }),
                                presenting: ruleToDelete) { rule in
                Button("Delete", role: .destructive) { automation.deleteRule(rule.id) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The scene itself is kept.")
            }
        } header: {
            Text("Automation")
        } footer: {
            Text("A change you make yourself wins until the next rule fires. Launchers and Shortcuts can apply "
                 + "a scene with \(AppInfo.name.lowercased())://scene/Name.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Row

private struct SceneRuleRow: View {
    let rule: SceneRule
    let sceneName: (UUID) -> String?
    @Binding var isEnabled: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: rule.trigger.kind.symbolName)
                .font(.system(size: 15))
                .foregroundStyle(isEnabled ? Color.accentColor : Color.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if let name = sceneName(rule.sceneID) {
                    Text("Apply “\(name)”").lineLimit(1)
                } else {
                    Text("Scene deleted").foregroundStyle(.orange)
                }
                Text(RuleText.trigger(rule))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let leave = rule.leaveSummary(sceneName: sceneName) {
                    Text(leave)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Toggle("Enabled", isOn: $isEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            Menu {
                Button("Edit…", action: onEdit)
                Divider()
                Button("Delete…", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Actions for this rule")
        }
    }
}

private extension SceneTrigger.Kind {
    var symbolName: String {
        switch self {
        case .headsetConnects: return "headphones"
        case .appActivates: return "macwindow"
        case .schedule: return "clock"
        }
    }

    var title: String {
        switch self {
        case .headsetConnects: return "Headphones Connect"
        case .appActivates: return "An App Is in Front"
        case .schedule: return "Time of Day"
        }
    }
}

private enum RuleText {
    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    static func time(_ schedule: ScheduleTime) -> String {
        let date = Calendar.current.date(bySettingHour: schedule.hour, minute: schedule.minute, second: 0,
                                         of: Date()) ?? Date()
        return timeFormatter.string(from: date)
    }

    static func trigger(_ rule: SceneRule) -> String {
        if case .schedule(let schedule) = rule.trigger {
            return "At \(time(schedule)), \(schedule.weekdaySummary(calendar: .current).lowercased())"
        }
        return rule.triggerSummary
    }
}

// MARK: - Editing

/// A rule being edited, with a value for every kind of trigger so switching
/// the kind back and forth keeps what was entered.
struct RuleDraft: Identifiable {
    let id: UUID
    var sceneID: UUID?
    var isEnabled = true
    var kind: SceneTrigger.Kind = .headsetConnects
    var headset = HeadsetMatch.any
    var appBundleID = ""
    var appName = ""
    /// "restore", "keep" or a scene's UUID string.
    var onLeave = "restore"
    var time: Date = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
    var weekdays: Set<Int> = ScheduleTime.everyDay

    init(sceneID: UUID?) {
        id = UUID()
        self.sceneID = sceneID
    }

    init(_ rule: SceneRule) {
        id = rule.id
        sceneID = rule.sceneID
        isEnabled = rule.isEnabled
        kind = rule.trigger.kind
        switch rule.trigger {
        case .headsetConnects(let match):
            headset = match
        case .appActivates(let app):
            appBundleID = app.bundleID
            appName = app.appName
            switch app.onLeave {
            case .restorePrevious: onLeave = "restore"
            case .keepSettings: onLeave = "keep"
            case .applyScene(let id): onLeave = id.uuidString
            }
        case .schedule(let schedule):
            time = Calendar.current.date(bySettingHour: schedule.hour, minute: schedule.minute, second: 0,
                                         of: Date()) ?? time
            weekdays = schedule.weekdays.isEmpty ? ScheduleTime.everyDay : schedule.weekdays
        }
    }

    var rule: SceneRule? {
        guard let sceneID = sceneID else { return nil }
        let trigger: SceneTrigger
        switch kind {
        case .headsetConnects:
            trigger = .headsetConnects(headset)
        case .appActivates:
            guard !appBundleID.isEmpty else { return nil }
            let leave: AppLeaveAction
            switch onLeave {
            case "restore": leave = .restorePrevious
            case "keep": leave = .keepSettings
            default: leave = UUID(uuidString: onLeave).map(AppLeaveAction.applyScene) ?? .restorePrevious
            }
            trigger = .appActivates(AppTrigger(bundleID: appBundleID,
                                               appName: appName.isEmpty ? appBundleID : appName, onLeave: leave))
        case .schedule:
            guard !weekdays.isEmpty else { return nil }
            let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
            trigger = .schedule(ScheduleTime(hour: parts.hour ?? 9, minute: parts.minute ?? 0, weekdays: weekdays))
        }
        return SceneRule(id: id, sceneID: sceneID, isEnabled: isEnabled, trigger: trigger)
    }
}

private struct SceneRuleSheet: View {
    @State private var draft: RuleDraft
    let scenes: [SoundScene]
    /// The headset connected now, offered as a choice.
    let connectedHeadset: HeadsetMatch?
    let onSave: (SceneRule) -> Void

    @Environment(\.dismiss) private var dismiss

    init(draft: RuleDraft, scenes: [SoundScene], connectedHeadset: HeadsetMatch?,
         onSave: @escaping (SceneRule) -> Void) {
        _draft = State(initialValue: draft)
        self.scenes = scenes
        self.connectedHeadset = connectedHeadset
        self.onSave = onSave
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Scene", selection: $draft.sceneID) {
                        if draft.sceneID == nil || !scenes.contains(where: { $0.id == draft.sceneID }) {
                            Text("Choose…").tag(draft.sceneID)
                        }
                        ForEach(scenes) { scene in
                            Text(scene.name).tag(Optional(scene.id))
                        }
                    }
                    Picker("When", selection: $draft.kind) {
                        ForEach(SceneTrigger.Kind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                }
                switch draft.kind {
                case .headsetConnects: headsetSection
                case .appActivates: appSection
                case .schedule: scheduleSection
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    if let rule = draft.rule { onSave(rule) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.rule == nil)
            }
            .padding(16)
        }
        .frame(width: 480, height: 400)
    }

    // MARK: Headphones

    private var headsetSection: some View {
        Section {
            Picker("Headphones", selection: headsetChoice) {
                Text("Any Headphones").tag("")
                ForEach(headsetChoices, id: \.address) { choice in
                    Text(choice.name ?? choice.address ?? "").tag(choice.address ?? "")
                }
            }
        } footer: {
            Text("Applies the scene once each time the headphones connect.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    /// The headset in the rule and the one connected now.
    private var headsetChoices: [HeadsetMatch] {
        var list: [HeadsetMatch] = []
        if !draft.headset.isAny, draft.headset.address != nil { list.append(draft.headset) }
        if let current = connectedHeadset,
           !list.contains(where: { HeadsetMatch.normalizedAddress($0.address)
               == HeadsetMatch.normalizedAddress(current.address) }) {
            list.append(current)
        }
        return list
    }

    private var headsetChoice: Binding<String> {
        Binding(get: { draft.headset.isAny ? "" : (draft.headset.address ?? "") },
                set: { address in
                    draft.headset = headsetChoices.first { $0.address == address } ?? .any
                })
    }

    // MARK: App

    private var appSection: some View {
        Section {
            LabeledContent("App") {
                Menu(draft.appName.isEmpty ? "Choose…" : draft.appName) {
                    ForEach(Self.runningApps, id: \.bundleID) { app in
                        Button(app.name) {
                            draft.appBundleID = app.bundleID
                            draft.appName = app.name
                        }
                    }
                    if !Self.runningApps.isEmpty { Divider() }
                    Button("Other App…", action: chooseApp)
                }
                .fixedSize()
            }
            Picker("Afterwards", selection: $draft.onLeave) {
                Text("Go Back to the Previous Settings").tag("restore")
                Text("Keep the Settings").tag("keep")
                if !scenes.isEmpty { Divider() }
                ForEach(scenes) { scene in
                    Text("Apply “\(scene.name)”").tag(scene.id.uuidString)
                }
            }
        } footer: {
            Text("Applies the scene when the app comes to the front. “Afterwards” is what happens when you "
                 + "switch to another app, unless you changed the settings yourself in the meantime.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private struct AppChoice {
        let bundleID: String
        let name: String
    }

    /// Apps with a window that are running now.
    private static var runningApps: [AppChoice] {
        let own = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> AppChoice? in
                guard let id = app.bundleIdentifier, id != own, seen.insert(id).inserted else { return nil }
                return AppChoice(bundleID: id, name: app.localizedName ?? id)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
        draft.appBundleID = bundleID
        draft.appName = (FileManager.default.displayName(atPath: url.path) as NSString).deletingPathExtension
    }

    // MARK: Schedule

    private var scheduleSection: some View {
        Section {
            DatePicker("Time", selection: $draft.time, displayedComponents: .hourAndMinute)
            LabeledContent("Days") {
                HStack(spacing: 4) {
                    ForEach(ScheduleTime.orderedWeekdays(calendar: .current), id: \.self) { day in
                        Toggle(Calendar.current.veryShortWeekdaySymbols[day - 1], isOn: weekday(day))
                            .toggleStyle(.button)
                            .help(Calendar.current.weekdaySymbols[day - 1])
                    }
                }
            }
        } footer: {
            Text(draft.weekdays.isEmpty
                 ? "Choose at least one day."
                 : "Applies the scene at this time if headphones are connected. A time missed while the Mac "
                   + "was asleep is skipped.")
                .font(.subheadline)
                .foregroundStyle(draft.weekdays.isEmpty ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func weekday(_ day: Int) -> Binding<Bool> {
        Binding(get: { draft.weekdays.contains(day) },
                set: { on in
                    if on { draft.weekdays.insert(day) } else { draft.weekdays.remove(day) }
                })
    }
}
