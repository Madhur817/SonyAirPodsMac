//
//  MyDevicePage.swift
//  OpenSoundLink
//
//  Overview of the connected headset, like a device page in System
//  Settings: a small picture with the batteries, then the sound mode,
//  sound settings, connected devices and the device's details.
//

import SwiftUI

struct MyDevicePage: View {
    @ObservedObject var state: HeadsetState
    let manager: HeadsetController

    var body: some View {
        FormPane(state.isDeviceConnected ? state.displayName : MainSection.device.title) {
            Section {
                DeviceHeader(state: state)
                if state.isDeviceConnected, !state.isHandshakeComplete, !state.isConnecting {
                    problemRow
                }
            }
            if state.isDeviceConnected {
                if !state.isSony { otherBrandSections }
                if state.soundControl != .none { soundModeSection }
                if state.status.playbackState != nil || state.status.volume != nil {
                    NowPlayingSection(state: state, manager: manager)
                }
                if hasSoundSettings { soundSection }
                if state.supportsSpeakToChat != false { speakToChatSection }
                if let devices = state.pairedDevices?.filter(\.isConnected), !devices.isEmpty {
                    Section("Connected Devices") {
                        ForEach(devices) { device in
                            PairedDeviceRow(device: device, state: state, manager: manager)
                        }
                    }
                }
                detailsSection
            } else {
                NotConnectedSection()
            }
        }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            if state.hasLiveReadings { manager.refreshLiveReadings() }
        }
    }

    // MARK: Sections

    private var problemRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(state.lastError ?? "The control channel is closed, so settings can't be changed right now.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Reconnect") {
                manager.ensureControlChannel()
                manager.refreshStatus()
            }
        }
    }

    private var soundModeSection: some View {
        Section("Sound Mode") {
            SoundModePills(modes: state.soundControl.supportedModes, selection: state.soundMode,
                           adaptiveAmbient: state.adaptiveAmbient,
                           onSelect: { manager.setSoundMode($0) },
                           onSelectAmbient: { manager.selectAmbientSound(adaptive: $0) })
            .padding(.vertical, 2)
            if state.soundMode == .ambientSound {
                if state.adaptiveAmbient == true, let sensitivity = state.status.adaptiveSensitivity {
                    Picker(selection: Binding(get: { sensitivity }, set: { manager.setAdaptiveSensitivity($0) })) {
                        ForEach(AdaptiveSensitivity.allCases) { Text($0.title).tag($0) }
                    } label: {
                        RowLabel("Adaptive Sensitivity", detail: "How quickly ambient sound follows your surroundings")
                    }
                }
                AmbientLevelRow(state: state, manager: manager)
                Toggle(isOn: Binding(get: { state.focusOnVoice }, set: { manager.setFocusOnVoice($0) })) {
                    RowLabel("Focus on Voice", detail: "Lets voices through more clearly than other sounds")
                }
            }
        }
    }

    /// Noise control and the EQ preset of a brand other than Sony.
    @ViewBuilder
    private var otherBrandSections: some View {
        if let control = state.snapshot.noiseControl {
            Section("Sound Mode") {
                NoiseControlPills(control: control) { manager.setNoiseControl($0) }
                    .padding(.vertical, 2)
                NoiseLevelPicker(control: control) { manager.setNoiseControl($0) }
            }
        }
        if let equalizer = state.snapshot.equalizer {
            Section("Sound") {
                HeadsetEqualizerPicker(equalizer: equalizer) { manager.setEqualizerPreset(id: $0) }
            }
        }
    }

    private var hasSoundSettings: Bool {
        state.supportsEqualizer != false || state.supportsDSEE != false
    }

    private var soundSection: some View {
        Section("Sound") {
            if state.supportsEqualizer != false {
                EqualizerPresetPicker(state: state, manager: manager)
                    .opacity(state.supportsEqualizer == nil ? 0.6 : 1)
            }
            if state.supportsDSEE != false {
                Toggle(isOn: Binding(get: { state.dseeEnabled }, set: { manager.setDSEE($0) })) {
                    RowLabel("DSEE", detail: "Restores detail in compressed music")
                }
                .opacity(state.supportsDSEE == nil ? 0.6 : 1)
            }
        }
    }

    private var speakToChatSection: some View {
        Section {
            Toggle(isOn: Binding(get: { state.speakToChatEnabled }, set: { manager.setSpeakToChat($0) })) {
                RowLabel("Speak-to-Chat", detail: "Pauses music and lets sound in when you start talking")
            }
            .opacity(state.supportsSpeakToChat == nil ? 0.6 : 1)
        }
    }

    private var detailsSection: some View {
        Section("About") {
            if let model = state.status.modelName, !model.isEmpty {
                LabeledContent("Model", value: model)
            }
            if !state.deviceName.isEmpty, state.deviceName != state.status.modelName {
                LabeledContent("Name", value: state.deviceName)
            }
            if let firmware = state.status.firmwareVersion, !firmware.isEmpty {
                LabeledContent("Firmware", value: firmware)
            }
            if let codec = state.status.codec, codec != .unsettled {
                LabeledContent("Codec", value: codec.title)
            }
            if !state.deviceAddress.isEmpty {
                LabeledContent("Bluetooth Address") {
                    Text(state.deviceAddress).textSelection(.enabled)
                }
            }
        }
    }
}

// MARK: - Header

/// The device's picture, name, connection state and batteries.
private struct DeviceHeader: View {
    @ObservedObject var state: HeadsetState

    var body: some View {
        HStack(spacing: 14) {
            DeviceGlyph(form: state.deviceForm, size: 56)
                .opacity(state.isDeviceConnected ? 1 : 0.6)
            VStack(alignment: .leading, spacing: 4) {
                Text(state.isDeviceConnected ? state.displayName : "No Headphones Connected")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                    Text(headerStatus)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if state.isConnecting {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            Spacer(minLength: 12)
            if state.isDeviceConnected {
                batteries
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var batteries: some View {
        if state.deviceForm == .earbuds {
            HStack(spacing: 14) {
                EarbudBatteryCell(label: "Left", symbolName: nil, reading: state.leftBattery, diameter: 36)
                EarbudBatteryCell(label: "Right", symbolName: nil, reading: state.rightBattery, diameter: 36)
                EarbudBatteryCell(label: "Case", symbolName: nil, reading: state.caseBattery, diameter: 36)
            }
            .fixedSize()
        } else {
            EarbudBatteryCell(label: "Battery", symbolName: nil, reading: state.battery, diameter: 36)
                .fixedSize()
        }
    }

    private var statusColor: Color {
        if !state.isDeviceConnected { return .secondary }
        return state.isHandshakeComplete && state.isRFCOMMChannelOpen ? .green : .orange
    }

    /// "Connected · In Both Ears" when the headset reports how it's worn.
    private var headerStatus: String {
        guard state.isDeviceConnected, let wearing = state.wearingStatusTitle else { return state.statusText }
        return state.statusText + " · " + wearing
    }
}

// MARK: - Now Playing

/// Media keys and volume through the headset, for whatever device is playing.
private struct NowPlayingSection: View {
    @ObservedObject var state: HeadsetState
    let manager: HeadsetController

    @State private var draftVolume: Double = 0
    @State private var isDragging = false

    var body: some View {
        Section("Now Playing") {
            if let playback = state.status.playbackState {
                HStack(spacing: 18) {
                    Spacer()
                    transportButton("backward.fill", label: "Previous Track") {
                        manager.sendPlaybackControl(.previousTrack)
                    }
                    transportButton(playback == .playing ? "pause.fill" : "play.fill",
                                    label: playback == .playing ? "Pause" : "Play", large: true) {
                        manager.sendPlaybackControl(playback == .playing ? .pause : .play)
                    }
                    transportButton("forward.fill", label: "Next Track") {
                        manager.sendPlaybackControl(.nextTrack)
                    }
                    Spacer()
                }
                .padding(.vertical, 2)
            }
            if let volume = state.status.volume {
                LabeledContent {
                    HStack(spacing: 8) {
                        Image(systemName: "speaker.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Slider(value: $draftVolume, in: range, step: 1, onEditingChanged: { editing in
                            isDragging = editing
                            if !editing { manager.setVolume(Int(draftVolume.rounded())) }
                        })
                        .accessibilityLabel("Headphone volume")
                        Image(systemName: "speaker.wave.3.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: 300)
                } label: {
                    Text("Volume")
                }
                .onAppear { draftVolume = Double(volume) }
                .onChange(of: volume) { value in
                    if !isDragging { draftVolume = Double(value) }
                }
            }
        }
    }

    private var range: ClosedRange<Double> {
        Double(SonyCommand.playbackVolumeRange.lowerBound)...Double(SonyCommand.playbackVolumeRange.upperBound)
    }

    private func transportButton(_ symbol: String, label: String, large: Bool = false,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: large ? 20 : 15, weight: .semibold))
                .frame(width: large ? 36 : 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }
}

// MARK: - Shared rows

/// The equalizer preset as a pop-up menu.
struct EqualizerPresetPicker: View {
    @ObservedObject var state: HeadsetState
    let manager: HeadsetController
    var title = "Equalizer"

    var body: some View {
        Picker(title, selection: Binding(get: { state.equalizerPresetID },
                                         set: { manager.setEqualizerPreset(id: $0) })) {
            ForEach(state.equalizerPresetChoices) { preset in
                Text(preset.name).tag(preset.id)
            }
        }
    }
}

/// The ambient level slider. The level is sent when the drag ends.
struct AmbientLevelRow: View {
    @ObservedObject var state: HeadsetState
    let manager: HeadsetController

    @State private var draft: Double = 20
    @State private var isDragging = false

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Slider(value: $draft, in: range, step: 1, onEditingChanged: { editing in
                    isDragging = editing
                    if !editing { manager.setAmbientLevel(Int(draft.rounded())) }
                })
                .accessibilityLabel("Ambient sound level")
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("\(Int(draft.rounded()))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 22, alignment: .trailing)
            }
            .frame(maxWidth: 300)
        } label: {
            Text("Ambient Level")
        }
        .onAppear { draft = Double(state.ambientLevel) }
        .onChange(of: state.ambientLevel) { level in
            if !isDragging { draft = Double(level) }
        }
    }

    private var range: ClosedRange<Double> {
        Double(SonyCommand.ambientLevelRange.lowerBound)...Double(SonyCommand.ambientLevelRange.upperBound)
    }
}

/// Voice detection sensitivity and when Speak-to-Chat ends, as two rows.
struct SpeakToChatOptionRows: View {
    let options: SpeakToChatOptions
    let onChange: (SpeakToChatOptions) -> Void

    var body: some View {
        Picker("Voice Detection", selection: Binding(get: { options.sensitivity }, set: { value in
            var updated = options
            updated.sensitivity = value
            onChange(updated)
        })) {
            ForEach(ChatSensitivity.allCases) { Text($0.title).tag($0) }
        }
        Picker("Ends After", selection: Binding(get: { options.timeout }, set: { value in
            var updated = options
            updated.timeout = value
            onChange(updated)
        })) {
            ForEach(ChatTimeout.allCases) { Text($0.title).tag($0) }
        }
    }
}

/// One multipoint device with its actions, like a row in Bluetooth settings.
struct PairedDeviceRow: View {
    let device: PairedDevice
    @ObservedObject var state: HeadsetState
    let manager: HeadsetController
    var allowsForget = false

    var body: some View {
        let isThisMac = state.isThisMac(device)
        HStack(spacing: 10) {
            Image(systemName: Self.symbol(for: device, isThisMac: isThisMac))
                .font(.system(size: 13))
                .foregroundStyle(device.isConnected ? Color.primary : Color.secondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.primary.opacity(0.07)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(isThisMac ? "\(device.name) (This Mac)" : device.name)
                    .lineLimit(1)
                Text(device.isPlaying ? "Playing" : device.isConnected ? "Connected" : "Not Connected")
                    .font(.subheadline)
                    .foregroundStyle(device.isPlaying ? Color.accentColor : Color.secondary)
            }
            Spacer(minLength: 8)
            if device.isPlaying {
                Image(systemName: "speaker.wave.2.fill")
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
