//
//  ScenesPage.swift
//  OpenSoundLink
//
//  Scenes: the headset's sound settings saved under a name and applied in
//  one click (also from the menu bar popover), and the rules that apply them
//  automatically (SceneRulesSection). What a scene saves and sends is
//  decided in SoundScene.swift.
//

import SwiftUI

struct ScenesPage: View {
    @ObservedObject var state: HeadsetState
    @ObservedObject var scenes: SceneStore
    let manager: HeadsetController

    @EnvironmentObject private var automation: AutomationController
    @State private var sheet: SceneSheet?
    @State private var sceneToDelete: SoundScene?

    private static let emptyMessage = "No scenes yet. Set the sound mode, equalizer, DSEE and Speak-to-Chat "
        + "the way you like them, then save them as a scene. Scenes also appear in the menu bar."

    var body: some View {
        FormPane("Scenes") {
            if state.isDeviceConnected {
                Section {
                    LabeledContent {
                        Button("Save…") { sheet = .save }
                            .disabled(!canSave)
                    } label: {
                        RowLabel("Save Current Settings as a Scene", detail: saveDetail)
                    }
                }
            } else {
                NotConnectedSection()
            }
            Section("Saved Scenes") {
                if scenes.scenes.isEmpty {
                    Text(Self.emptyMessage)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(scenes.scenes) { scene in
                    row(for: scene)
                }
            }
            SceneRulesSection(automation: automation, scenes: scenes, state: state)
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .save:
                SceneNameSheet(title: "Save as a Scene",
                               detail: state.sceneHeadset.capturedScene(id: UUID(), name: "").summary,
                               confirmTitle: "Save",
                               initialName: scenes.suggestedName,
                               isEnabled: canSave) { name in
                    scenes.saveScene(named: name, from: state.sceneHeadset)
                }
            case .rename(let scene):
                SceneNameSheet(title: "Rename Scene", detail: nil, confirmTitle: "Rename",
                               initialName: scene.name, isEnabled: true) { name in
                    scenes.renameScene(scene.id, to: name)
                }
            }
        }
        .confirmationDialog("Delete “\(sceneToDelete?.name ?? "")”?",
                            isPresented: Binding(get: { sceneToDelete != nil },
                                                 set: { if !$0 { sceneToDelete = nil } }),
                            presenting: sceneToDelete) { scene in
            Button("Delete", role: .destructive) { scenes.deleteScene(scene.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The headphones keep their current settings.")
        }
    }

    private func row(for scene: SoundScene) -> some View {
        let connected = state.isDeviceConnected
        let headset = state.sceneHeadset
        return SceneRow(scene: scene,
                        summary: scene.summary(on: connected ? headset : nil),
                        isActive: connected && headset.isActive(scene),
                        unavailable: connected ? headset.unavailableSummary(of: scene) : nil,
                        canApply: connected && headset.canApply(scene),
                        canUpdate: canSave,
                        onApply: { manager.applyScene(scene) },
                        onUpdate: { scenes.updateScene(scene.id, from: state.sceneHeadset) },
                        onRename: { sheet = .rename(scene) },
                        onDelete: { sceneToDelete = scene })
    }

    /// Saving needs a headset that has reported at least one setting.
    private var canSave: Bool {
        state.isDeviceConnected && state.hasReportedSettings && SoundScene.canCapture(state.sceneHeadset)
    }

    /// What a new scene would keep, or why saving is off.
    private var saveDetail: String {
        if canSave { return state.sceneHeadset.capturedScene(id: UUID(), name: "").summary }
        if !state.hasReportedSettings { return "Reading the headphones' settings…" }
        return "These headphones don't report any setting a scene can save."
    }
}

// MARK: - Row

private struct SceneRow: View {
    let scene: SoundScene
    /// What the scene sets, with the connected headset's EQ preset names.
    let summary: String
    let isActive: Bool
    /// What these headphones lack, or nil.
    let unavailable: String?
    let canApply: Bool
    let canUpdate: Bool
    let onApply: () -> Void
    let onUpdate: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isActive ? "checkmark.circle.fill" : "theatermasks")
                .font(.system(size: 15))
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(scene.name)
                    .lineLimit(1)
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let unavailable = unavailable {
                    Text("Not on these headphones: \(unavailable)")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            Spacer(minLength: 8)
            Button("Apply", action: onApply)
                .disabled(!canApply)
                .help(canApply ? summary : "Nothing in this scene applies to these headphones")
                .accessibilityLabel("Apply \(scene.name)")
            Menu {
                Button("Update from Current Settings", action: onUpdate)
                    .disabled(!canUpdate)
                Button("Rename…", action: onRename)
                Divider()
                Button("Delete…", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Actions for \(scene.name)")
        }
    }
}

// MARK: - Name sheet

private enum SceneSheet: Identifiable {
    case save
    case rename(SoundScene)

    var id: String {
        switch self {
        case .save: return "save"
        case .rename(let scene): return "rename-\(scene.id.uuidString)"
        }
    }
}

/// Asks for a scene's name.
private struct SceneNameSheet: View {
    let title: String
    /// What's being saved, under the title.
    let detail: String?
    let confirmTitle: String
    let isEnabled: Bool
    let onConfirm: (String) -> Void

    @State private var name: String
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(title: String, detail: String?, confirmTitle: String, initialName: String, isEnabled: Bool,
         onConfirm: @escaping (String) -> Void) {
        self.title = title
        self.detail = detail
        self.confirmTitle = confirmTitle
        self.isEnabled = isEnabled
        self.onConfirm = onConfirm
        _name = State(initialValue: initialName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 15, weight: .semibold))
                if let detail = detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(confirm)
                .onChange(of: name) { value in
                    if value.count > SoundScene.maxNameLength { name = String(value.prefix(SoundScene.maxNameLength)) }
                }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(confirmTitle, action: confirm)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canConfirm)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { isFocused = true }
    }

    private var canConfirm: Bool { isEnabled && SoundScene.normalizedName(name) != nil }

    private func confirm() {
        guard canConfirm else { return }
        onConfirm(name)
        dismiss()
    }
}
