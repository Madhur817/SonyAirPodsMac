//
//  MyDevicePage.swift
//  SonyAirPodsMac
//
//  Overview: a 3D render of the device, its batteries, and cards for the
//  sound mode, equalizer, quick settings and Speak-to-Chat.
//

import SwiftUI

struct MyDevicePage: View {
    @ObservedObject var state: SonyHeadphoneState
    let manager: SonyBluetoothManager
    @ObservedObject var router: MainWindowRouter

    @AppStorage(DeviceFinish.storageKey) private var finishRaw = DeviceFinish.black.rawValue

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                hero
                if state.isDeviceConnected {
                    if let error = state.lastError, !state.isHandshakeComplete {
                        errorBanner(error)
                    }
                    cards
                } else {
                    NotConnectedCard()
                }
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 32)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
    }

    private var finish: DeviceFinish { DeviceFinish(rawValue: finishRaw) ?? .black }

    // MARK: Hero

    private var hero: some View {
        VStack(spacing: 10) {
            ZStack {
                DeviceGlow()
                    .frame(width: 400, height: 400)
                DeviceRenderView(form: state.deviceForm, finish: finish)
                    .frame(width: 340, height: 300)
                    .opacity(state.isDeviceConnected ? 1 : 0.55)
            }
            .frame(height: 320)
            .padding(.top, 12)

            Text(state.isDeviceConnected ? state.displayName : "Sony Headphones")
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            statusLine

            if state.isDeviceConnected {
                batteryLine
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var statusLine: some View {
        HStack(spacing: 8) {
            Circle().fill(statusColor).frame(width: 7, height: 7)
            Text(state.isDeviceConnected ? state.statusText : "Not connected")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            if state.isConnecting { ProgressView().controlSize(.small) }
            if let codec = state.status.codec, codec != .unsettled { CodecBadge(codec: codec) }
            if !state.isHandshakeComplete, state.isDeviceConnected, !state.isConnecting {
                Button("Reconnect") {
                    manager.ensureControlChannel()
                    manager.refreshStatus()
                }
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var batteryLine: some View {
        if state.deviceForm == .earbuds {
            HStack(spacing: 22) {
                BatteryLabel(label: "L", reading: state.leftBattery, size: 15)
                BatteryLabel(label: "R", reading: state.rightBattery, size: 15)
                BatteryLabel(label: "Case", reading: state.caseBattery, size: 15)
            }
        } else {
            BatteryLabel(label: nil, reading: state.battery, size: 16)
        }
    }

    private var statusColor: Color {
        if !state.isDeviceConnected { return .secondary }
        return state.isHandshakeComplete && state.isRFCOMMChannelOpen ? .green : .orange
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.system(size: 12))
            Spacer()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.12)))
    }

    // MARK: Cards

    private var cards: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(spacing: 18) {
                if state.soundControl != .none { soundControlCard }
                quickSettingsCard
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: 18) {
                if state.supportsEqualizer != false { equalizerCard }
                if state.supportsSpeakToChat != false { speakToChatCard }
                if let devices = state.pairedDevices, !devices.isEmpty { connectionsCard(devices) }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var soundControlCard: some View {
        Card(state.soundControl == .ambientOnly ? "Ambient Sound" : "Ambient Sound Control",
             subtitle: state.soundMode.displayName) {
            SoundModeRow(modes: state.soundControl.supportedModes, selection: state.soundMode) { mode in
                manager.setSoundMode(mode)
            }
            if state.soundMode == .ambientSound {
                AmbientLevelControl(state: state, manager: manager)
            }
        }
    }

    private var equalizerCard: some View {
        Card("Equalizer", subtitle: EqualizerPresetInfo.displayName(for: currentPresetID)) {
            CardLinkButton(title: "Edit", symbol: "slider.horizontal.3") { router.selection = .sound }
        } content: {
            EqualizerCurve(values: curveValues)
                .frame(height: 70)
            FlowLayout(spacing: 8) {
                ForEach(quickPresets, id: \.id) { preset in
                    ChipButton(title: preset.name, isSelected: preset.id == currentPresetID) {
                        manager.setEqualizerPreset(id: preset.id)
                    }
                }
            }
        }
        .opacity(state.supportsEqualizer == nil ? 0.7 : 1)
    }

    private var quickSettingsCard: some View {
        Card("Quick Settings") {
            CardLinkButton(title: "All Settings") { router.selection = .controls }
        } content: {
            RowStack {
                if state.supportsDSEE != false {
                    ToggleSettingRow(title: "DSEE", detail: "Restores detail in compressed music",
                                     symbol: "sparkles",
                                     isOn: Binding(get: { state.dseeEnabled }, set: { manager.setDSEE($0) }))
                }
                if let autoPause = state.status.autoPause {
                    RowDivider()
                    ToggleSettingRow(title: "Pause When Taken Off", symbol: "pause.circle",
                                     isOn: Binding(get: { autoPause }, set: { manager.setAutoPause($0) }))
                }
                if let touch = state.touchSensorEnabled {
                    RowDivider()
                    ToggleSettingRow(title: "Touch Sensor Control Panel", symbol: "hand.tap",
                                     isOn: Binding(get: { touch }, set: { manager.setTouchSensor($0) }))
                }
                ForEach(state.status.generalSettings.filter { $0.isBoolean && $0.value != nil }.prefix(2)) { setting in
                    RowDivider()
                    ToggleSettingRow(title: setting.title, symbol: setting.symbolName,
                                     isOn: Binding(get: { setting.value ?? false },
                                                   set: { manager.setGeneralSetting(slot: setting.slot, value: $0) }))
                }
            }
        }
    }

    private var speakToChatCard: some View {
        Card {
            ToggleSettingRow(title: "Speak-to-Chat",
                             detail: "Pauses music and lets sound in when you talk",
                             symbol: "bubble.left.and.bubble.right",
                             isOn: Binding(get: { state.speakToChatEnabled }, set: { manager.setSpeakToChat($0) }))
            if let options = state.status.speakToChatOptions {
                SpeakToChatOptionsView(options: options) { manager.setSpeakToChatOptions($0) }
                    .padding(.leading, 48)
            }
        }
        .opacity(state.supportsSpeakToChat == nil ? 0.7 : 1)
    }

    private func connectionsCard(_ devices: [PairedDevice]) -> some View {
        Card("Connections", subtitle: "\(devices.filter(\.isConnected).count) of \(devices.count) connected") {
            CardLinkButton(title: "Manage") { router.selection = .devices }
        } content: {
            VStack(spacing: 4) {
                ForEach(devices.filter(\.isConnected)) { device in
                    PairedDeviceRow(device: device, state: state, manager: manager)
                }
            }
        }
    }

    // MARK: EQ helpers

    private var currentPresetID: UInt8 {
        state.status.equalizerPresetID ?? state.equalizerPreset.rawValue
    }

    private var quickPresets: [EqualizerPresetInfo] {
        if let presets = state.status.equalizer?.presets, !presets.isEmpty {
            return Array(presets.prefix(8))
        }
        return SonyEQPreset.selectable.prefix(6).map { EqualizerPresetInfo(id: $0.rawValue, name: $0.displayName) }
    }

    private var curveValues: [Double] {
        if let bands = state.status.equalizerBands, let capability = state.status.equalizer,
           capability.stepCenter > 0, !bands.isEmpty {
            return bands.map { Double($0) / Double(capability.stepCenter) }
        }
        return EqualizerCurve.approximateShape(for: currentPresetID)
    }
}

// MARK: - Shared controls

/// Ambient level slider (sent when the drag ends) and Focus on Voice.
struct AmbientLevelControl: View {
    @ObservedObject var state: SonyHeadphoneState
    let manager: SonyBluetoothManager

    @State private var draft: Double = 20
    @State private var isDragging = false

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "ear")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Slider(value: $draft,
                       in: Double(SonyCommand.ambientLevelRange.lowerBound)...Double(SonyCommand.ambientLevelRange.upperBound),
                       step: 1,
                       onEditingChanged: { editing in
                           isDragging = editing
                           if !editing { manager.setAmbientLevel(Int(draft.rounded())) }
                       })
                    .tint(Theme.accent)
                    .accessibilityLabel("Ambient sound level")
                Text("\(Int(draft.rounded()))")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .frame(width: 24, alignment: .trailing)
            }
            Toggle(isOn: Binding(get: { state.focusOnVoice }, set: { manager.setFocusOnVoice($0) })) {
                Label("Focus on Voice", systemImage: "person.wave.2")
                    .font(.system(size: 12, weight: .medium))
            }
            .toggleStyle(.switch)
            .tint(Theme.accent)
        }
        .onAppear { draft = Double(state.ambientLevel) }
        .onChange(of: state.ambientLevel) { level in
            if !isDragging { draft = Double(level) }
        }
    }
}

/// Voice detection sensitivity and when Speak-to-Chat ends.
struct SpeakToChatOptionsView: View {
    let options: SpeakToChatOptions
    let onChange: (SpeakToChatOptions) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("VOICE DETECTION")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Picker("Voice detection", selection: Binding(get: { options.sensitivity }, set: { value in
                    var updated = options
                    updated.sensitivity = value
                    onChange(updated)
                })) {
                    ForEach(ChatSensitivity.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("ENDS AFTER")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Picker("Ends after", selection: Binding(get: { options.timeout }, set: { value in
                    var updated = options
                    updated.timeout = value
                    onChange(updated)
                })) {
                    ForEach(ChatTimeout.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            Spacer(minLength: 0)
        }
    }
}

/// One multipoint device with its actions.
struct PairedDeviceRow: View {
    let device: PairedDevice
    @ObservedObject var state: SonyHeadphoneState
    let manager: SonyBluetoothManager
    var allowsForget = false

    var body: some View {
        let isThisMac = state.isThisMac(device)
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Theme.control)
                Image(systemName: Self.symbol(for: device, isThisMac: isThisMac))
                    .font(.system(size: 13))
                    .foregroundStyle(device.isConnected ? Theme.accent : Color.secondary)
            }
            .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(isThisMac ? "\(device.name) (This Mac)" : device.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(device.isPlaying ? "Playing" : device.isConnected ? "Connected" : "Not connected")
                    .font(.system(size: 11))
                    .foregroundStyle(device.isPlaying ? Theme.accent : Color.secondary)
            }
            Spacer(minLength: 0)
            if device.isPlaying {
                Image(systemName: "speaker.wave.2.fill")
                    .foregroundStyle(Theme.accent)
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
                if allowsForget && !isThisMac {
                    Divider()
                    Button("Forget This Device…") { manager.forgetPairedDevice(device.address) }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(state.isChangingConnection)
            .accessibilityLabel("Actions for \(device.name)")
        }
        .padding(.vertical, 4)
    }

    /// A best guess from the name; the headset doesn't say what it is.
    static func symbol(for device: PairedDevice, isThisMac: Bool) -> String {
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
}
