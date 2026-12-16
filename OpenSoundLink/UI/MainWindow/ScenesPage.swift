//
//  ScenesPage.swift
//  OpenSoundLink
//
//  Scenes: the headset's sound settings saved under a name and applied in
//  one click (also from chips in the menu bar popover). What a scene saves
//  and sends is decided in SoundScene.swift.
//

import SwiftUI

struct ScenesPage: View {
    @ObservedObject var state: SonyHeadphoneState
    @ObservedObject var scenes: SceneStore
    let manager: SonyBluetoothManager

    @State private var sheet: SceneSheet?
    @State private var sceneToDelete: SoundScene?

    private static let emptyMessage = "No scenes yet. Set the sound mode, equalizer, DSEE and Speak-to-Chat "
        + "the way you like them, then save them as a scene. Scenes also appear in the menu bar."

    var body: some View {
        PageScaffold("Scenes", subtitle: "Sound settings saved under a name, applied in one click") {
            if !state.isDeviceConnected {
                NotConnectedCard()
            }
            savedScenesCard
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .save:
                SceneNameSheet(title: "Save as a Scene",
                               detail: SoundScene(name: "", capturing: state.status).summary,
                               confirmTitle: "Save",
                               initialName: scenes.suggestedName,
                               isEnabled: canSave) { name in
                    scenes.saveScene(named: name, from: state.status)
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

    private var savedScenesCard: some View {
        Card("Saved Scenes") {
            Button("Save Current Settings as a Scene…") { sheet = .save }
                .controlSize(.small)
                .disabled(!canSave)
        } content: {
            if scenes.scenes.isEmpty {
                Text(Self.emptyMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                RowStack {
                    ForEach(Array(scenes.scenes.enumerated()), id: \.element.id) { index, scene in
                        if index > 0 { RowDivider() }
                        row(for: scene)
                    }
                }
            }
            if let note = saveNote {
                Label(note, systemImage: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func row(for scene: SoundScene) -> some View {
        let connected = state.isDeviceConnected
        return SceneRow(scene: scene,
                        isActive: connected && scene.isActive(on: state.status),
                        unavailable: connected ? scene.unavailableSummary(for: state.status) : nil,
                        canApply: connected && !scene.settingsToApply(for: state.status).isEmpty,
                        canUpdate: canSave,
                        onApply: { manager.applyScene(scene) },
                        onUpdate: { scenes.updateScene(scene.id, from: state.status) },
                        onRename: { sheet = .rename(scene) },
                        onDelete: { sceneToDelete = scene })
    }

    /// Saving needs a headset that has reported at least one setting.
    private var canSave: Bool {
        state.isDeviceConnected && state.protocolVersion != nil && SoundScene.canCapture(state.status)
    }

    /// Why saving is off while headphones are connected.
    private var saveNote: String? {
        guard state.isDeviceConnected, !canSave else { return nil }
        if state.protocolVersion == nil { return "Reading the headphones' settings…" }
        return "These headphones don't report any setting a scene can save."
    }
}

// MARK: - Row

private struct SceneRow: View {
    let scene: SoundScene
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
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(isActive ? Theme.accent : Theme.control)
                Image(systemName: isActive ? "checkmark" : "theatermasks")
                    .font(.system(size: 13, weight: isActive ? .bold : .medium))
                    .foregroundStyle(isActive ? Theme.accentText : Theme.accent)
            }
            .frame(width: 34, height: 34)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(scene.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(scene.summary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let unavailable = unavailable {
                    Text("Not on these headphones: \(unavailable)")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            Spacer(minLength: 8)
            Button("Apply", action: onApply)
                .controlSize(.small)
                .disabled(!canApply)
                .help(canApply ? scene.summary : "Nothing in this scene applies to these headphones")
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
        .padding(.vertical, 6)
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
