//
//  MenuBarPopoverView.swift
//  OpenSoundLink
//
//  Deliberately minimal: device + battery, sound mode, ambient level, the
//  three most-used toggles and, once there are any, a row of scene chips.
//  Everything else is in the main window ("Settings" at the bottom opens it).
//

import SwiftUI
import AppKit

struct MenuBarPopoverView: View {
    @ObservedObject var state: SonyHeadphoneState
    let manager: SonyBluetoothManager
    @ObservedObject var updater: UpdateController
    @ObservedObject var scenes: SceneStore
    var onOpenMainWindow: () -> Void = {}
    /// Opens Settings, where the Updates card offers the new version.
    var onOpenUpdates: () -> Void = {}
    var onQuit: () -> Void = { NSApp.terminate(nil) }

    static let width: CGFloat = 320

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if state.isDeviceConnected {
                if let error = state.lastError, !state.isHandshakeComplete, !state.isConnecting {
                    problemRow(error)
                }
                if state.soundControl != .none {
                    SoundModeRow(modes: state.soundControl.supportedModes, selection: state.soundMode,
                                 diameter: 44) { manager.setSoundMode($0) }
                    if state.soundMode == .ambientSound {
                        AmbientLevelControl(state: state, manager: manager)
                            .transition(.opacity)
                    }
                }
                if hasQuickSettings {
                    Divider()
                    quickSettings
                }
                if !scenes.scenes.isEmpty {
                    Divider()
                    sceneChips
                }
            } else {
                disconnected
            }

            Divider()
            footer
        }
        .padding(16)
        .frame(width: Self.width)
        .background(VisualEffectBlur(material: .popover, blendingMode: .behindWindow))
        .tint(Theme.accent)
        .animation(.easeInOut(duration: 0.18), value: state.soundMode)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Theme.control)
                Image(systemName: state.deviceForm.symbolName)
                    .font(.system(size: 20, weight: .medium))
            }
            .frame(width: 46, height: 46)
            .opacity(state.isDeviceConnected ? 1 : 0.5)

            VStack(alignment: .leading, spacing: 4) {
                Text(state.isDeviceConnected ? state.displayName : "Sony Headphones")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                if state.isDeviceConnected && state.isHandshakeComplete {
                    batteryLine
                } else {
                    HStack(spacing: 5) {
                        if state.isConnecting { ProgressView().controlSize(.mini) }
                        Text(state.isDeviceConnected ? state.statusText : "Not connected")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var batteryLine: some View {
        HStack(spacing: 10) {
            if state.deviceForm == .earbuds {
                BatteryLabel(label: "L", reading: state.leftBattery, size: 11)
                BatteryLabel(label: "R", reading: state.rightBattery, size: 11)
                if state.caseBattery != nil {
                    BatteryLabel(label: "Case", reading: state.caseBattery, size: 11)
                }
            } else {
                BatteryLabel(label: nil, reading: state.battery, size: 12)
            }
            if let codec = state.status.codec, codec != .unsettled {
                CodecBadge(codec: codec)
            }
        }
    }

    private func problemRow(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Retry") {
                manager.ensureControlChannel()
                manager.refreshStatus()
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    }

    // MARK: Quick settings

    private var hasQuickSettings: Bool {
        state.supportsEqualizer != false || state.supportsDSEE != false || state.supportsSpeakToChat != false
    }

    private var quickSettings: some View {
        VStack(spacing: 10) {
            if state.supportsEqualizer != false {
                HStack {
                    Label("Equalizer", systemImage: "slider.vertical.3")
                        .font(.system(size: 13))
                    Spacer()
                    Picker("Equalizer", selection: Binding(get: { presetID },
                                                           set: { manager.setEqualizerPreset(id: $0) })) {
                        ForEach(presets, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .opacity(state.supportsEqualizer == nil ? 0.6 : 1)
            }
            if state.supportsDSEE != false {
                quickToggle("DSEE", symbol: "sparkles",
                            isOn: Binding(get: { state.dseeEnabled }, set: { manager.setDSEE($0) }))
                    .opacity(state.supportsDSEE == nil ? 0.6 : 1)
            }
            if state.supportsSpeakToChat != false {
                quickToggle("Speak-to-Chat", symbol: "bubble.left.and.bubble.right",
                            isOn: Binding(get: { state.speakToChatEnabled }, set: { manager.setSpeakToChat($0) }))
                    .opacity(state.supportsSpeakToChat == nil ? 0.6 : 1)
            }
        }
    }

    private func quickToggle(_ title: String, symbol: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Label(title, systemImage: symbol).font(.system(size: 13))
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    private var presetID: UInt8 { state.status.equalizerPresetID ?? state.equalizerPreset.rawValue }

    private var presets: [EqualizerPresetInfo] {
        var list: [EqualizerPresetInfo]
        if let reported = state.status.equalizer?.presets, !reported.isEmpty {
            list = reported
        } else {
            list = SonyEQPreset.selectable.map { EqualizerPresetInfo(id: $0.rawValue, name: $0.displayName) }
        }
        if !list.contains(where: { $0.id == presetID }) {
            list.append(EqualizerPresetInfo(id: presetID, name: EqualizerPresetInfo.displayName(for: presetID)))
        }
        return list
    }

    // MARK: Scenes

    /// One tap applies a scene; they're edited in the main window.
    private var sceneChips: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "theatermasks")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(height: 30) // centred on the first row of chips
                .accessibilityHidden(true)
            FlowLayout(spacing: 6) {
                ForEach(scenes.scenes) { scene in
                    let canApply = !scene.settingsToApply(for: state.status).isEmpty
                    ChipButton(title: scene.name, isSelected: scene.isActive(on: state.status)) {
                        manager.applyScene(scene)
                    }
                    .disabled(!canApply)
                    .opacity(canApply ? 1 : 0.45)
                    .help(canApply ? scene.summary : "Nothing in this scene applies to these headphones")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Scenes")
    }

    // MARK: Disconnected

    private var disconnected: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Connect your Sony headphones in Bluetooth settings. Controls appear here automatically.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Bluetooth Settings…") { openBluetoothSettings() }
                .controlSize(.small)
        }
    }

    // MARK: Footer

    private var availableUpdate: AvailableUpdate? {
        if case .available(let update) = updater.phase { return update }
        return nil
    }

    private var footer: some View {
        HStack {
            Button(action: onOpenMainWindow) {
                Label("Settings", systemImage: "gearshape")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(",")
            Spacer()
            if let update = availableUpdate {
                Button(action: onOpenUpdates) {
                    Label("Update to \(update.version.description)", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.accent)
                .help("A new version is available")
                Spacer()
            }
            Button(action: onQuit) {
                Label("Quit", systemImage: "power")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("q")
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }
}
