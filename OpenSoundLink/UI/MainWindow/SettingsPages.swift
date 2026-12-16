//
//  SettingsPages.swift
//  OpenSoundLink
//
//  Sound, Voice, Controls, Connections, Settings, Activity and About pages,
//  as grouped forms like System Settings. Every control appears only when
//  the headset reported that setting.
//

import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Sound

struct SoundPage: View {
    @ObservedObject var state: HeadsetState
    let manager: HeadsetController

    @State private var draftBands: [Double] = []
    @State private var draftClearBass: Double = 0
    @State private var editingBand = false

    var body: some View {
        FormPane("Sound") {
            if !state.isDeviceConnected {
                NotConnectedSection()
            } else {
                if !state.isSony {
                    if let style = state.snapshot.soundStyle {
                        Section {
                            HeadsetChoicePicker(title: "Listening Mode", choice: style) { manager.setSoundStyle(id: $0) }
                            if let error = style.error {
                                Text(error).font(.callout).foregroundStyle(.orange)
                            }
                        }
                    }
                    if let equalizer = state.snapshot.equalizer {
                        Section("Equalizer") {
                            HeadsetEqualizerPicker(equalizer: equalizer, onSelect: { manager.setEqualizerPreset(id: $0) },
                                                   title: "Preset")
                        }
                    }
                    HeadsetExtrasSection(state: state, manager: manager, page: .sound)
                }
                if let modes = state.status.listeningModes { listeningSection(modes) }
                if state.supportsEqualizer != false { equalizerSection }
                if hasQualitySettings { qualitySection }
                if let optimizer = state.status.ncOptimizer { NCOptimizerSection(optimizer: optimizer, manager: manager) }
                if let pressure = state.soundPressureText {
                    Section {
                        LabeledContent {
                            Text(pressure).monospacedDigit()
                        } label: {
                            RowLabel("Sound Pressure", detail: "The headphones' estimate of how loud you're listening")
                        }
                    } header: {
                        Text("Safe Listening")
                    }
                }
            }
        }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            if state.status.soundPressure != nil { manager.refreshLiveReadings() }
        }
        .onAppear(perform: syncDrafts)
        .onChange(of: state.status.equalizerBands) { _ in if !editingBand { syncDrafts() } }
        .onChange(of: state.status.clearBass) { _ in if !editingBand { syncDrafts() } }
    }

    // MARK: Listening mode

    private func listeningSection(_ modes: [ListeningMode]) -> some View {
        Section {
            Picker(selection: Binding(get: { state.status.listeningMode ?? .standard },
                                      set: { manager.setListeningMode($0) })) {
                ForEach(modes) { mode in
                    Text(state.status.unavailableListeningModes.contains(mode) ? "\(mode.title) (Unavailable)" : mode.title)
                        .tag(mode)
                }
            } label: {
                RowLabel("Listening Mode", detail: listeningDetail)
            }
            .disabled(state.status.listeningMode == nil)
            if state.status.listeningMode == .backgroundMusic, let room = state.status.backgroundMusicRoom {
                Picker("Room", selection: Binding(get: { room }, set: { manager.setBackgroundMusicRoom($0) })) {
                    ForEach(BGMRoomSize.allCases) { Text($0.title).tag($0) }
                }
            }
            if let error = state.status.listeningModeError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Listening Mode")
        }
    }

    private var listeningDetail: String {
        switch state.status.listeningMode {
        case .backgroundMusic?: return "Music sounds like it's playing in a room around you"
        case .cinema?: return "Wider, surround-like sound for films"
        default: return "The music as it was recorded"
        }
    }

    // MARK: Equalizer

    /// The headset's band layout, once it has described its equalizer.
    private var editableCapability: EqualizerCapability? {
        guard let capability = state.status.equalizer, capability.bandCount > 0,
              draftBands.count == capability.bandCount else { return nil }
        return capability
    }

    private var equalizerSection: some View {
        Section {
            EqualizerPresetPicker(state: state, manager: manager, title: "Preset")
            if let capability = editableCapability {
                bandEditor(capability)
                LabeledContent {
                    Button("Reset to Flat") {
                        let flat = Array(repeating: 0, count: capability.bandCount)
                        draftBands = flat.map(Double.init)
                        draftClearBass = 0
                        manager.setEqualizerBands(flat, clearBass: capability.hasClearBass ? 0 : nil)
                    }
                } label: {
                    RowLabel("Custom Bands", detail: "Drag a band to adjust it; the change is sent when you let go.")
                }
            } else {
                EqualizerCurve(values: EqualizerCurve.approximateShape(for: state.equalizerPresetID))
                    .frame(height: 70)
                    .padding(.vertical, 6)
            }
        } header: {
            Text("Equalizer")
        }
    }

    private func bandEditor(_ capability: EqualizerCapability) -> some View {
        let range = Double(capability.bandRange.lowerBound)...Double(capability.bandRange.upperBound)
        let labels = capability.bandLabels
        return ZStack {
            EqualizerCurve(values: draftBands.map { $0 / max(range.upperBound, 1) })
                .frame(height: 150)
                .opacity(0.5)
            HStack(spacing: 0) {
                if capability.hasClearBass {
                    bandColumn(value: $draftClearBass, range: range, label: "Clear Bass", capability: capability)
                    Divider().frame(height: 150).padding(.horizontal, 6)
                }
                ForEach(draftBands.indices, id: \.self) { index in
                    bandColumn(value: Binding(get: { draftBands.indices.contains(index) ? draftBands[index] : 0 },
                                              set: { if draftBands.indices.contains(index) { draftBands[index] = $0 } }),
                               range: range,
                               label: labels.indices.contains(index) ? labels[index] : "\(index + 1)",
                               capability: capability)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func bandColumn(value: Binding<Double>, range: ClosedRange<Double>, label: String,
                            capability: EqualizerCapability) -> some View {
        VStack(spacing: 6) {
            Text(value.wrappedValue > 0 ? "+\(Int(value.wrappedValue))" : "\(Int(value.wrappedValue))")
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            VerticalBandSlider(value: value, range: range) { editing in
                editingBand = editing
                if !editing { commitBands(capability) }
            }
            .frame(width: 28, height: 150)
            .accessibilityLabel(label)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    private func commitBands(_ capability: EqualizerCapability) {
        manager.setEqualizerBands(draftBands.map { Int($0.rounded()) },
                                  clearBass: capability.hasClearBass ? Int(draftClearBass.rounded()) : nil)
    }

    private func syncDrafts() {
        draftBands = (state.status.equalizerBands ?? []).map(Double.init)
        draftClearBass = Double(state.status.clearBass ?? 0)
    }

    // MARK: Quality

    private var hasQualitySettings: Bool {
        state.supportsDSEE != false || state.status.connectionPriority != nil
            || (state.status.codec.map { $0 != .unsettled } ?? false)
    }

    private var qualitySection: some View {
        Section("Sound Quality") {
            if state.supportsDSEE != false {
                Toggle(isOn: Binding(get: { state.dseeEnabled }, set: { manager.setDSEE($0) })) {
                    RowLabel("DSEE", detail: "Upscales compressed music in real time")
                }
            }
            if let priority = state.status.connectionPriority {
                Picker(selection: Binding(get: { priority }, set: { manager.setConnectionPriority($0) })) {
                    Text("Sound Quality").tag(ConnectionPriority.soundQuality)
                    Text("Stable Connection").tag(ConnectionPriority.stableConnection)
                } label: {
                    RowLabel("Bluetooth Connection",
                             detail: priority == .soundQuality
                                 ? "Higher bit rate when the signal allows"
                                 : "Fewer dropouts in busy places")
                }
            }
            if let codec = state.status.codec, codec != .unsettled {
                LabeledContent {
                    Text(codec.title)
                } label: {
                    RowLabel("Codec", detail: "Chosen by macOS and the headset")
                }
            }
        }
    }
}

/// Sony's NC Optimizer: measures fit and air pressure, then tunes noise
/// cancelling to them.
private struct NCOptimizerSection: View {
    let optimizer: NCOptimizerState
    let manager: HeadsetController

    var body: some View {
        Section {
            LabeledContent {
                if optimizer.phase.isRunning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { manager.cancelNCOptimizer() }
                    }
                } else {
                    Button("Optimize") { manager.startNCOptimizer() }
                }
            } label: {
                RowLabel("NC Optimizer", detail: detail)
            }
        } header: {
            Text("Noise Cancelling")
        } footer: {
            if optimizer.phase.isRunning {
                Text("Keep wearing the headphones and stay still until it's done.")
            }
        }
    }

    private var detail: String {
        if optimizer.phase.isRunning || optimizer.phase == .finished { return optimizer.phase.title }
        if let pressure = optimizer.pressure {
            return String(format: "Last optimized at %.1f atm", pressure)
        }
        return "Tunes noise cancelling to your fit and the air pressure"
    }
}

// MARK: - Voice

struct VoicePage: View {
    @ObservedObject var state: HeadsetState
    let manager: HeadsetController

    var body: some View {
        FormPane("Voice") {
            if !state.isDeviceConnected {
                NotConnectedSection()
            } else {
                if !state.isSony {
                    HeadsetExtrasSection(state: state, manager: manager, page: .voice)
                }
                if state.supportsSpeakToChat != false {
                    Section {
                        Toggle(isOn: Binding(get: { state.speakToChatEnabled },
                                             set: { manager.setSpeakToChat($0) })) {
                            RowLabel("Speak-to-Chat", detail: "Pauses music and lets sound in when you start talking")
                        }
                        if let options = state.status.speakToChatOptions {
                            SpeakToChatOptionRows(options: options) { manager.setSpeakToChatOptions($0) }
                        }
                    }
                }
                if let guidance = state.status.voiceGuidance {
                    Section {
                        Toggle(isOn: Binding(get: { guidance }, set: { manager.setVoiceGuidance($0) })) {
                            RowLabel("Voice Guidance", detail: "Spoken notices for power, battery and connections")
                        }
                        if let volume = state.status.voiceGuidanceVolume {
                            LabeledContent("Volume") {
                                HStack(spacing: 8) {
                                    Slider(value: Binding(get: { Double(volume) },
                                                          set: { manager.setVoiceGuidanceVolume(Int($0.rounded())) }),
                                           in: -2...2, step: 1)
                                        .accessibilityLabel("Voice guidance volume")
                                    Text(volume > 0 ? "+\(volume)" : "\(volume)")
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .frame(width: 24, alignment: .trailing)
                                }
                                .frame(maxWidth: 260)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Controls

struct ControlsPage: View {
    @ObservedObject var state: HeadsetState
    let manager: HeadsetController

    var body: some View {
        FormPane("Controls") {
            if !state.isDeviceConnected {
                NotConnectedSection()
            } else {
                if !state.isSony {
                    if let wearing = state.wearingStatusTitle {
                        Section("Wearing") {
                            LabeledContent {
                                Text(wearing)
                            } label: {
                                RowLabel("Wearing Status", detail: "From the earbuds' sensors")
                            }
                        }
                    }
                    HeadsetExtrasSection(state: state, manager: manager, page: .controls)
                    HeadsetExtrasSection(state: state, manager: manager, page: .device, title: "Device")
                }
                if state.hasButtonControls { buttonsSection }
                wearingSection
                let toggles = state.status.generalSettings.filter { $0.isBoolean && $0.value != nil }
                if !toggles.isEmpty {
                    Section("More Settings") {
                        ForEach(toggles) { setting in
                            Toggle(isOn: Binding(get: { setting.value ?? false },
                                                 set: { manager.setGeneralSetting(slot: setting.slot, value: $0) })) {
                                RowLabel(setting.title, detail: setting.detail)
                            }
                        }
                    }
                }
            }
        }
    }

    private var buttonsSection: some View {
        Section("Buttons") {
            if let buttons = state.buttonFunctions {
                buttonPicker("Left Earbud", selection: buttons.left) {
                    manager.setButtonFunctions(ButtonAssignment(left: $0, right: buttons.right))
                }
                buttonPicker("Right Earbud", selection: buttons.right) {
                    manager.setButtonFunctions(ButtonAssignment(left: buttons.left, right: $0))
                }
            }
            if let cycle = state.ambientButtonCycle {
                Picker(selection: Binding(get: { cycle }, set: { manager.setAmbientButtonCycle($0) })) {
                    ForEach(AmbientButtonCycle.allCases) { Text($0.title).tag($0) }
                } label: {
                    RowLabel("Sound Mode Button", detail: "The modes the button steps through")
                }
            }
            if let touch = state.touchSensorEnabled {
                Toggle("Touch Controls", isOn: Binding(get: { touch }, set: { manager.setTouchSensor($0) }))
            }
        }
    }

    private func buttonPicker(_ title: String, selection: EarbudButtonFunction,
                              onChange: @escaping (EarbudButtonFunction) -> Void) -> some View {
        Picker(title, selection: Binding(get: { selection }, set: onChange)) {
            ForEach(state.buttonFunctionChoices(including: selection)) { function in
                Text(state.buttonFunctionTitle(function)).tag(function)
            }
        }
    }

    @ViewBuilder
    private var wearingSection: some View {
        let status = state.status
        if status.autoPause != nil || status.autoPowerOff != nil || status.canPowerOff || status.wearingStatus != nil {
            Section("Wearing & Power") {
                if let wearing = state.wearingStatusTitle {
                    LabeledContent {
                        Text(wearing)
                    } label: {
                        RowLabel("Wearing Status", detail: "From the headphones' sensors")
                    }
                }
                if let autoPause = status.autoPause {
                    Toggle(isOn: Binding(get: { autoPause }, set: { manager.setAutoPause($0) })) {
                        RowLabel("Pause When Taken Off", detail: "Resumes when you put them back on")
                    }
                }
                if let current = status.autoPowerOff {
                    Picker("Automatic Power Off", selection: Binding(get: { current },
                                                                     set: { manager.setAutoPowerOff($0) })) {
                        ForEach(autoPowerOffOptions(current: current), id: \.self) { id in
                            Text(AutoPowerOff.title(for: id)).tag(id)
                        }
                    }
                }
                if status.canPowerOff {
                    PowerOffRow(manager: manager)
                }
            }
        }
    }

    private func autoPowerOffOptions(current: UInt8) -> [UInt8] {
        var options = state.status.autoPowerOffOptions
        if options.isEmpty {
            options = state.status.protocolVersion == .v1 ? [current] : AutoPowerOff.v2Options
        }
        if !options.contains(current) { options.insert(current, at: 0) }
        return options
    }
}

private struct PowerOffRow: View {
    let manager: HeadsetController
    @State private var confirming = false

    var body: some View {
        LabeledContent("Turn Off Headphones") {
            Button("Turn Off…") { confirming = true }
        }
        .confirmationDialog("Turn off the headphones?", isPresented: $confirming) {
            Button("Turn Off", role: .destructive) { manager.powerOff() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Turn them back on with their power button.")
        }
    }
}

// MARK: - Connections (multipoint)

struct ConnectionsPage: View {
    @ObservedObject var state: HeadsetState
    let manager: HeadsetController
    @AppStorage("pinPlaybackToThisMac") private var pinToThisMac = false

    var body: some View {
        FormPane("Connections") {
            if !state.isDeviceConnected {
                NotConnectedSection()
            } else {
                if let devices = state.pairedDevices {
                    Section {
                        if devices.isEmpty {
                            Text("The headphones didn't report any paired devices.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(devices) { device in
                            PairedDeviceRow(device: device, state: state, manager: manager, allowsForget: true)
                        }
                    } header: {
                        HStack {
                            Text("Paired Devices")
                            Spacer()
                            if state.isChangingConnection {
                                ProgressView().controlSize(.small)
                            }
                        }
                    } footer: {
                        if let error = state.connectionError {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                    Section {
                        Toggle(isOn: Binding(get: { pinToThisMac }, set: { value in
                            pinToThisMac = value
                            manager.pinPlaybackToThisMac = value
                        })) {
                            RowLabel("Keep Audio on This Mac",
                                     detail: "If another device takes over playback, switch back to this Mac")
                        }
                    }
                }
                if let pairing = state.status.pairingMode {
                    Section {
                        Toggle(isOn: Binding(get: { pairing }, set: { manager.setPairingMode($0) })) {
                            RowLabel("Pair a New Device", detail: "Makes the headphones discoverable for a few minutes")
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Settings

struct SettingsPage: View {
    @ObservedObject var state: HeadsetState
    let manager: HeadsetController
    @ObservedObject var updater: UpdateController

    @AppStorage(AppSettings.hideMenuBarIconWhenDisconnected) private var hideWhenDisconnected = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        FormPane("Settings") {
            Section("Menu Bar") {
                Toggle(isOn: $hideWhenDisconnected) {
                    RowLabel("Show Only When Connected",
                             detail: "Hides the menu bar icon while no headphones are connected. Open the app again to get back here.")
                }
                LabeledContent {
                    Text("⌥⌘A")
                        .foregroundStyle(.secondary)
                } label: {
                    RowLabel("Sound Mode Shortcut",
                             detail: state.soundControl == .ambientOnly
                                 ? "Turns Ambient Sound on or off from any app"
                                 : "Steps through the sound modes from any app")
                }
                LabeledContent {
                    Text("⌃⌥⌘S")
                        .foregroundStyle(.secondary)
                } label: {
                    RowLabel("Scene Shortcut", detail: "Steps through your saved scenes from any app")
                }
            }
            Section("General") {
                Toggle("Open at Login", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
                if let loginError = loginError {
                    Text(loginError)
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
            }
            Section("Updates") {
                UpdatesSettingsSection(controller: updater)
            }
            Section("Troubleshooting") {
                LabeledContent {
                    Button("Reconnect") {
                        manager.ensureControlChannel()
                        manager.refreshStatus()
                    }
                    .disabled(!state.isDeviceConnected)
                } label: {
                    RowLabel("Control Channel", detail: "Reopens the connection the settings travel over")
                }
                LabeledContent {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(manager.diagnosticsReport(), forType: .string)
                    }
                } label: {
                    RowLabel("Diagnostics", detail: "Copies connection details and the recent packet trace")
                }
            }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Couldn't change this: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

enum AppSettings {
    static let hideMenuBarIconWhenDisconnected = "hideMenuBarIconWhenDisconnected"
    static let hasShownWelcome = "hasShownMainWindowOnce"
    static let migratedLegacySettings = "migratedLegacySettings"
}

// MARK: - Activity

struct ActivityPage: View {
    @ObservedObject var log: DiagnosticLog
    let manager: HeadsetController
    @State private var filter = ""

    var body: some View {
        Pane("Activity") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Everything sent to and received from the headphones (TX = Mac → headset).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("Filter", text: $filter)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                    Spacer()
                    Button("Copy Report") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(manager.diagnosticsReport(), forType: .string)
                    }
                    Button("Save…", action: save)
                    Button("Clear") { log.clear() }
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(visibleLines.enumerated()), id: \.offset) { index, line in
                                Text(line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(color(for: line))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(index)
                            }
                        }
                        .padding(10)
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor))
                    )
                    .onAppear { proxy.scrollTo(visibleLines.count - 1, anchor: .bottom) }
                    .onChange(of: log.lines.count) { _ in
                        if filter.isEmpty { proxy.scrollTo(visibleLines.count - 1, anchor: .bottom) }
                    }
                }
            }
            .padding(20)
        }
    }

    private var visibleLines: [String] {
        guard !filter.isEmpty else { return log.lines }
        return log.lines.filter { $0.localizedCaseInsensitiveContains(filter) }
    }

    private func color(for line: String) -> Color {
        if line.contains(" TX ") { return .accentColor }
        if line.contains(" RX ") { return .primary }
        if line.localizedCaseInsensitiveContains("fail") || line.localizedCaseInsensitiveContains("timed out") {
            return .orange
        }
        return .secondary
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(AppInfo.name)-diagnostics.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? manager.diagnosticsReport().write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - About

struct AboutPage: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        FormPane("About") {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 64, height: 64)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(AppInfo.name).font(.system(size: 15, weight: .semibold))
                        Text(version)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 4)
                Text("Free and open source under the GNU GPL v3. No account and no analytics: it talks to your headphones over Bluetooth, and to GitHub only to check for updates.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
