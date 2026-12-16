//
//  MenuBarPopoverView.swift
//  SonyAirPodsMac
//
//  Control Center–style popover: device header, sound-mode pills, ambient
//  level, EQ preset, DSEE, Speak-to-Chat, button controls and the
//  multipoint device list.
//

import SwiftUI
import AppKit

struct MenuBarPopoverView: View {
    @ObservedObject var state: SonyHeadphoneState
    let manager: SonyBluetoothManager
    var onQuit: () -> Void = { NSApp.terminate(nil) }

    /// Slider value while dragging; sent to the headset when the drag ends.
    @State private var draftAmbientLevel: Double = 20
    @State private var isDraggingAmbient = false

    static let width: CGFloat = 320

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if state.isDeviceConnected {
                if state.soundControl != .none {
                    soundModeSection
                }
                if state.soundMode == .ambientSound, state.soundControl != .none {
                    ambientSection
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                settingsSection
                if state.hasButtonControls {
                    controlsSection
                }
                if let devices = state.pairedDevices, !devices.isEmpty {
                    devicesSection(devices)
                }
            } else {
                disconnectedSection
            }

            Divider().padding(.horizontal, 2)
            footer
        }
        .padding(14)
        .frame(width: Self.width)
        .background(VisualEffectBlur(material: .popover, blendingMode: .behindWindow))
        .animation(.easeInOut(duration: 0.2), value: state.soundMode)
        .onAppear { draftAmbientLevel = Double(state.ambientLevel) }
        .onChange(of: state.ambientLevel) { newValue in
            if !isDraggingAmbient { draftAmbientLevel = Double(newValue) }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            BatteryRing(reading: state.primaryBattery,
                        symbolName: state.deviceForm.symbolName,
                        diameter: 44, lineWidth: 4)
                .opacity(state.isDeviceConnected ? 1 : 0.4)

            VStack(alignment: .leading, spacing: 2) {
                Text(state.isDeviceConnected ? state.deviceName : "Sony Headphones")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 6, height: 6)
                    Text(state.statusText)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    if state.isConnecting {
                        ProgressView().controlSize(.mini)
                    }
                }
            }

            Spacer(minLength: 0)

            batteryDetail
        }
    }

    @ViewBuilder
    private var batteryDetail: some View {
        if state.deviceForm == .earbuds, state.isDeviceConnected {
            HStack(spacing: 10) {
                EarbudBatteryCell(label: "L", symbolName: "earbuds", reading: state.leftBattery)
                EarbudBatteryCell(label: "R", symbolName: "earbuds", reading: state.rightBattery)
                EarbudBatteryCell(label: "Case", symbolName: "earbuds.case", reading: state.caseBattery)
            }
        } else if let battery = state.battery, state.isDeviceConnected {
            HStack(spacing: 3) {
                if battery.isCharging {
                    Image(systemName: "bolt.fill").foregroundStyle(.green)
                }
                Text("\(battery.level)%")
                    .monospacedDigit()
            }
            .font(.system(size: 15, weight: .semibold, design: .rounded))
        }
    }

    private var statusColor: Color {
        if !state.isDeviceConnected { return .secondary }
        if state.isHandshakeComplete && state.isRFCOMMChannelOpen { return .green }
        return .orange
    }

    // MARK: Sound mode

    private var soundModeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Sound Mode")
            HStack(spacing: 8) {
                ForEach(state.soundControl.supportedModes) { mode in
                    ModePill(mode: mode, isSelected: state.soundMode == mode) {
                        manager.setSoundMode(mode)
                    }
                }
            }
        }
    }

    private var ambientSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("Ambient Level")
                Spacer()
                Text("\(Int(draftAmbientLevel.rounded()))")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Slider(value: $draftAmbientLevel,
                       in: Double(SonyCommand.ambientLevelRange.lowerBound)...Double(SonyCommand.ambientLevelRange.upperBound),
                       step: 1,
                       onEditingChanged: { editing in
                           isDraggingAmbient = editing
                           if !editing { manager.setAmbientLevel(Int(draftAmbientLevel.rounded())) }
                       })
                .controlSize(.small)
                .accessibilityLabel("Ambient sound level")
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            settingRow(title: "Focus on Voice", symbol: "person.wave.2",
                       isOn: Binding(get: { state.focusOnVoice },
                                     set: { manager.setFocusOnVoice($0) }))
        }
        .padding(10)
        .background(cardBackground)
    }

    // MARK: Settings

    private var settingsSection: some View {
        VStack(spacing: 8) {
            if state.supportsEqualizer != false {
            HStack {
                Label("Equalizer", systemImage: "slider.vertical.3")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Picker("Equalizer", selection: Binding(get: { state.equalizerPreset },
                                                       set: { manager.setEqualizer($0) })) {
                    ForEach(SonyEQPreset.selectable) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                    if !SonyEQPreset.selectable.contains(state.equalizerPreset) {
                        Text(state.equalizerPreset.displayName).tag(state.equalizerPreset)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .controlSize(.small)
            }
            .opacity(state.supportsEqualizer == nil ? 0.6 : 1)
            }

            if state.supportsDSEE != false {
                settingRow(title: "DSEE Extreme", symbol: "waveform.badge.plus",
                           isOn: Binding(get: { state.dseeEnabled }, set: { manager.setDSEE($0) }))
                    .opacity(state.supportsDSEE == nil ? 0.6 : 1)
            }

            if state.supportsSpeakToChat != false {
                settingRow(title: "Speak-to-Chat", symbol: "bubble.left.and.bubble.right",
                           isOn: Binding(get: { state.speakToChatEnabled }, set: { manager.setSpeakToChat($0) }))
                    .opacity(state.supportsSpeakToChat == nil ? 0.6 : 1)
            }

            if state.supportsEqualizer == false, state.supportsDSEE == false, state.supportsSpeakToChat == false {
                Text("No adjustable sound settings on this model.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .background(cardBackground)
    }

    private func settingRow(title: String, symbol: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
    }

    // MARK: Button controls

    private var controlsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Controls")
            if let buttons = state.buttonFunctions {
                buttonPicker(title: "Left", symbol: "l.circle", selection: buttons.left) { function in
                    manager.setButtonFunctions(ButtonAssignment(left: function, right: buttons.right))
                }
                buttonPicker(title: "Right", symbol: "r.circle", selection: buttons.right) { function in
                    manager.setButtonFunctions(ButtonAssignment(left: buttons.left, right: function))
                }
            }
            if let cycle = state.ambientButtonCycle {
                HStack {
                    Label("Sound Mode Button", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Picker("Sound Mode Button", selection: Binding(get: { cycle },
                                                                   set: { manager.setAmbientButtonCycle($0) })) {
                        ForEach(AmbientButtonCycle.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .controlSize(.small)
                }
            }
            if let touch = state.touchSensorEnabled {
                settingRow(title: "Touch Controls", symbol: "hand.tap",
                           isOn: Binding(get: { touch }, set: { manager.setTouchSensor($0) }))
            }
        }
        .padding(10)
        .background(cardBackground)
    }

    private func buttonPicker(title: String, symbol: String, selection: EarbudButtonFunction,
                              onChange: @escaping (EarbudButtonFunction) -> Void) -> some View {
        HStack {
            Label("\(title) Earbud", systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
            Spacer()
            Picker("\(title) Earbud", selection: Binding(get: { selection }, set: onChange)) {
                ForEach(buttonOptions(including: selection)) { function in
                    Text(buttonTitle(function)).tag(function)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .controlSize(.small)
        }
    }

    /// Models without sound-mode control can't assign it to a button.
    private func buttonOptions(including current: EarbudButtonFunction) -> [EarbudButtonFunction] {
        EarbudButtonFunction.allCases.filter {
            $0 != .ambientSoundControl || state.soundControl != .none || current == $0
        }
    }

    private func buttonTitle(_ function: EarbudButtonFunction) -> String {
        if function == .ambientSoundControl, state.soundControl == .ambientOnly { return "Ambient Sound" }
        return function.title
    }

    // MARK: Multipoint devices

    private func devicesSection(_ devices: [PairedDevice]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("Devices")
                Spacer()
                if state.isChangingConnection {
                    ProgressView().controlSize(.mini)
                }
            }
            ForEach(devices) { device in
                deviceRow(device)
            }
            if let error = state.connectionError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(cardBackground)
    }

    private func deviceRow(_ device: PairedDevice) -> some View {
        let isThisMac = state.isThisMac(device)
        return HStack(spacing: 8) {
            Image(systemName: deviceSymbol(device, isThisMac: isThisMac))
                .font(.system(size: 13))
                .frame(width: 20)
                .foregroundStyle(device.isConnected ? Color.primary : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(isThisMac ? "\(device.name) (This Mac)" : device.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(device.isPlaying ? "Playing" : device.isConnected ? "Connected" : "Not Connected")
                    .font(.system(size: 10))
                    .foregroundStyle(device.isPlaying ? Color.accentColor : Color.secondary)
            }
            Spacer(minLength: 0)
            if device.isPlaying {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
            Menu {
                if device.isConnected && !device.isPlaying {
                    Button("Play Audio from This Device") { manager.switchPlaybackSource(to: device.address) }
                }
                if device.isConnected {
                    Button(isThisMac ? "Disconnect This Mac" : "Disconnect") {
                        manager.disconnectPairedDevice(device.address)
                    }
                } else {
                    Button("Connect") { manager.connectPairedDevice(device.address) }
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(state.isChangingConnection)
            .accessibilityLabel("Actions for \(device.name)")
        }
    }

    /// A best guess from the device's name; the headset doesn't say what it is.
    private func deviceSymbol(_ device: PairedDevice, isThisMac: Bool) -> String {
        if isThisMac { return "laptopcomputer" }
        let name = device.name.lowercased()
        if ["iphone", "pixel", "galaxy", "phone", "oneplus", "xiaomi", "redmi", "moto"].contains(where: name.contains) {
            return "iphone"
        }
        if ["ipad", "tab"].contains(where: name.contains) { return "ipad" }
        if ["mac", "book", "laptop", "pc", "desktop", "windows"].contains(where: name.contains) {
            return "laptopcomputer"
        }
        if ["tv", "bravia"].contains(where: name.contains) { return "tv" }
        return "dot.radiowaves.left.and.right"
    }

    // MARK: Disconnected

    private var disconnectedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Connect your Sony headphones in Bluetooth settings. Controls appear here automatically.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Bluetooth Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
                    NSWorkspace.shared.open(url)
                }
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if let error = state.lastError, state.isDeviceConnected {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            } else {
                HStack(spacing: 4) {
                    Text("⌥⌘A")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08)))
                    Text(state.soundControl == .ambientOnly ? "toggles Ambient Sound" : "cycles sound modes")
                        .font(.system(size: 10))
                }
                .foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Copy Diagnostics") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(manager.diagnosticsReport(), forType: .string)
                }
                Button("Reconnect Control Channel") {
                    manager.ensureControlChannel()
                    manager.refreshStatus()
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More")
            Button("Quit", action: onQuit)
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .keyboardShortcut("q")
        }
    }

    // MARK: Helpers

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.primary.opacity(0.05))
    }
}

/// Rounded Control Center–style toggle pill.
private struct ModePill: View {
    let mode: SoundMode
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.1))
                    Image(systemName: mode.symbolName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                }
                .frame(width: 40, height: 40)
                Text(mode.shortName)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(isSelected ? 0.08 : 0.04))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
