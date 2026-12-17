//
//  MenuBarPopoverView.swift
//  OpenSoundLink
//
//  Control Center–style popover, like the AirPods controls: device header
//  with battery rings, sound-mode pills, ambient level, EQ preset, DSEE,
//  Speak-to-Chat, Now Playing (while the headset reports playback), scenes
//  (once there are any), button controls and the multipoint device list.
//  Settings… opens the main window for everything else.
//

import SwiftUI
import AppKit

struct MenuBarPopoverView: View {
    @ObservedObject var state: HeadsetState
    let manager: HeadsetController
    @ObservedObject var updater: UpdateController
    @ObservedObject var scenes: SceneStore
    var onOpenMainWindow: () -> Void = {}
    /// Opens Settings, where the Updates section offers the new version.
    var onOpenUpdates: () -> Void = {}
    var onQuit: () -> Void = { NSApp.terminate(nil) }

    /// Slider value while dragging; sent to the headset when the drag ends.
    @State private var draftAmbientLevel: Double = 20
    @State private var isDraggingAmbient = false

    static let width: CGFloat = 320

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if state.isDeviceConnected {
                if state.isSony {
                    if state.soundControl != .none {
                        soundModeSection
                    }
                    if state.soundMode == .ambientSound, state.soundControl != .none {
                        ambientSection
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    settingsSection
                } else {
                    if let control = state.snapshot.noiseControl {
                        noiseControlSection(control)
                    }
                    if hasGenericSettings {
                        genericSettingsSection
                    }
                }
                if let playback = state.nowPlaying {
                    nowPlayingSection(playback)
                }
                if !scenes.scenes.isEmpty {
                    scenesSection
                }
                if state.hasButtonControls {
                    controlsSection
                }
                if let devices = state.pairedDevices, !devices.isEmpty {
                    devicesSection(devices)
                }
            } else {
                disconnectedSection
            }

            if let update = availableUpdate {
                updateRow(update)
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

    /// The ring, the name and status, and the batteries. A name too long for
    /// one line beside the batteries is drawn a little smaller; if it still
    /// doesn't fit, it gets the full width (two lines at most) and the status
    /// and batteries go under it.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            headerRow(nameSize: 14)
            headerRow(nameSize: 13)
            headerRow(nameSize: 12)
            stackedHeader
        }
    }

    private var headerName: String {
        state.isDeviceConnected ? state.displayName : "Headphones"
    }

    private var headerRing: some View {
        BatteryRing(reading: state.primaryBattery,
                    symbolName: state.deviceForm.symbolName,
                    diameter: 44, lineWidth: 4)
            .opacity(state.isDeviceConnected ? 1 : 0.4)
    }

    private func headerRow(nameSize: CGFloat) -> some View {
        HStack(spacing: 12) {
            headerRing
            VStack(alignment: .leading, spacing: 2) {
                Text(headerName)
                    .font(.system(size: nameSize, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                statusLine
            }
            // A flexible frame, not a Spacer: ViewThatFits measures the ideal
            // width, which is then the name's own.
            .frame(maxWidth: .infinity, alignment: .leading)
            batteryDetail
        }
    }

    private var stackedHeader: some View {
        HStack(spacing: 12) {
            headerRing
            VStack(alignment: .leading, spacing: 4) {
                Text(headerName)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .bottom, spacing: 6) {
                    statusLine
                    Spacer(minLength: 0)
                    batteryDetail
                }
            }
        }
    }

    private var statusLine: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)
            Text(state.statusText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if state.isConnecting {
                ProgressView().controlSize(.mini)
            }
        }
    }

    @ViewBuilder
    private var batteryDetail: some View {
        if state.deviceForm == .earbuds, state.isDeviceConnected {
            HStack(spacing: 8) {
                EarbudBatteryCell(label: "L", symbolName: "earbuds", reading: state.leftBattery)
                EarbudBatteryCell(label: "R", symbolName: "earbuds", reading: state.rightBattery)
                EarbudBatteryCell(label: "Case", symbolName: "earbuds.case", reading: state.caseBattery)
            }
            .fixedSize()
        } else if let battery = state.battery, state.isDeviceConnected {
            HStack(spacing: 3) {
                if battery.isCharging {
                    Image(systemName: "bolt.fill").foregroundStyle(.green)
                }
                Text("\(battery.level)%")
                    .monospacedDigit()
            }
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .fixedSize()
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
            SoundModePills(modes: state.soundControl.supportedModes, selection: state.soundMode,
                           adaptiveAmbient: state.status.adaptiveAmbient,
                           onSelect: { manager.setSoundMode($0) },
                           onSelectAmbient: { manager.selectAmbientSound(adaptive: $0) })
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

    // MARK: Other brands

    private func noiseControlSection(_ control: HeadsetNoiseControlState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Sound Mode")
            NoiseControlPills(control: control) { manager.setNoiseControl($0) }
            NoiseLevelPicker(control: control) { manager.setNoiseControl($0) }
                .controlSize(.small)
        }
    }

    private var hasGenericSettings: Bool {
        state.snapshot.equalizer != nil || state.snapshot.extras.contains { $0.page == .sound }
    }

    /// The EQ preset and the brand's sound settings.
    private var genericSettingsSection: some View {
        VStack(spacing: 8) {
            if let equalizer = state.snapshot.equalizer {
                HStack {
                    Label("Equalizer", systemImage: "slider.vertical.3")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    HeadsetEqualizerPicker(equalizer: equalizer) { manager.setEqualizerPreset(id: $0) }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                        .controlSize(.small)
                }
            }
            ForEach(state.snapshot.extras.filter { $0.page == .sound }) { setting in
                if case .toggle(let on) = setting.value {
                    // Label leading, switch trailing, like the Sony rows.
                    HStack {
                        Text(setting.title)
                            .font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 8)
                        Toggle(setting.title, isOn: Binding(get: { on }, set: {
                            manager.set(settingID: setting.id, value: .toggle($0))
                        }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                    }
                } else {
                    HeadsetSettingRow(setting: setting) { manager.set(settingID: setting.id, value: $0) }
                        .font(.system(size: 12, weight: .medium))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
            }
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
                    Picker("Equalizer", selection: Binding(get: { state.equalizerPresetID },
                                                           set: { manager.setEqualizerPreset(id: $0) })) {
                        ForEach(state.equalizerPresetChoices) { preset in
                            Text(preset.name).tag(preset.id)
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
                settingRow(title: "DSEE", symbol: "waveform.badge.plus",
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

    /// Label leading, switch trailing, like the card's other rows.
    private func settingRow(title: String, symbol: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }

    // MARK: Now Playing

    /// Media keys and volume for whatever device is playing, like the Now
    /// Playing module in Control Center. Shown only while the headset
    /// reports playback state.
    private func nowPlayingSection(_ playback: NowPlayingInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionTitle("Now Playing")
                Spacer()
                PlaybackTransportButtons(isPlaying: playback.isPlaying, compact: true) { manager.sendMediaKey($0) }
            }
            if let volume = playback.volume {
                HeadsetVolumeSlider(level: volume, showsTicks: false) { manager.setVolume($0) }
                    .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    // MARK: Scenes

    /// One click applies a scene; they're edited in the main window.
    private var scenesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Scenes")
            ForEach(scenes.scenes) { scene in
                sceneRow(scene)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private func sceneRow(_ scene: SoundScene) -> some View {
        let isActive = state.sceneHeadset.isActive(scene)
        let canApply = state.sceneHeadset.canApply(scene)
        return Button {
            manager.applyScene(scene)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                    .frame(width: 20)
                Text(scene.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canApply)
        .opacity(canApply ? 1 : 0.45)
        .help(canApply ? scene.summary(on: state.sceneHeadset) : "Nothing in this scene applies to these headphones")
        .accessibilityLabel("Apply scene \(scene.name)")
        .accessibilityAddTraits(isActive ? .isSelected : [])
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
                ForEach(state.buttonFunctionChoices(including: selection)) { function in
                    Text(state.buttonFunctionTitle(function)).tag(function)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .controlSize(.small)
        }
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
            Image(systemName: PairedDeviceRow.symbol(for: device, isThisMac: isThisMac))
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

    // MARK: Disconnected

    private var disconnectedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Connect your headphones in Bluetooth settings. Controls appear here automatically.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Bluetooth Settings…") { openBluetoothSettings() }
                .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    // MARK: Update

    private var availableUpdate: AvailableUpdate? {
        if case .available(let update) = updater.phase { return update }
        return nil
    }

    private func updateRow(_ update: AvailableUpdate) -> some View {
        Button(action: onOpenUpdates) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Update Available")
                        .font(.system(size: 12, weight: .medium))
                    Text("\(AppInfo.name) \(update.version.description)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .background(cardBackground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open Settings to install the update")
        .accessibilityLabel("Update available: \(AppInfo.name) \(update.version.description)")
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if let error = state.lastError, state.isDeviceConnected {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            } else if let hint = hotkeyHint {
                HStack(spacing: 4) {
                    Text("⌥⌘A")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08)))
                    Text(hint)
                        .font(.system(size: 10))
                        .lineLimit(1)
                }
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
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
            Button("Settings…", action: onOpenMainWindow)
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .keyboardShortcut(",")
            Button("Quit", action: onQuit)
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .keyboardShortcut("q")
        }
    }

    // MARK: Helpers

    /// What ⌥⌘A does on this headset, or nil if nothing.
    private var hotkeyHint: String? {
        if state.isSony {
            guard state.soundControl != .none else { return nil }
            return state.soundControl == .ambientOnly ? "toggles Ambient Sound" : "cycles sound modes"
        }
        guard let modes = state.snapshot.noiseControl?.modes, modes.count > 1 else { return nil }
        return "cycles sound modes"
    }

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
