//
//  SettingsPages.swift
//  OpenSoundLink
//
//  Sound, Voice, Controls, Connections, Settings, Activity and About pages.
//  Every control appears only when the headset reported that setting.
//

import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Sound

struct SoundPage: View {
    @ObservedObject var state: SonyHeadphoneState
    let manager: SonyBluetoothManager

    @State private var draftBands: [Double] = []
    @State private var draftClearBass: Double = 0
    @State private var editingBand = false

    var body: some View {
        PageScaffold("Sound", subtitle: "Equalizer and sound quality") {
            if !state.isDeviceConnected {
                NotConnectedCard()
            } else {
                if state.supportsEqualizer != false { equalizerCard }
                qualityCard
            }
        }
        .onAppear(perform: syncDrafts)
        .onChange(of: state.status.equalizerBands) { _ in if !editingBand { syncDrafts() } }
        .onChange(of: state.status.clearBass) { _ in if !editingBand { syncDrafts() } }
    }

    private var presetID: UInt8 { state.status.equalizerPresetID ?? state.equalizerPreset.rawValue }

    private var presets: [EqualizerPresetInfo] {
        if let list = state.status.equalizer?.presets, !list.isEmpty { return list }
        return SonyEQPreset.selectable.map { EqualizerPresetInfo(id: $0.rawValue, name: $0.displayName) }
    }

    private var equalizerCard: some View {
        Card("Equalizer", subtitle: EqualizerPresetInfo.displayName(for: presetID)) {
            if let capability = state.status.equalizer, capability.bandCount > 0 {
                Button("Flat") {
                    let flat = Array(repeating: 0, count: capability.bandCount)
                    draftBands = flat.map(Double.init)
                    manager.setEqualizerBands(flat, clearBass: capability.hasClearBass ? 0 : nil)
                }
                .controlSize(.small)
            }
        } content: {
            FlowLayout(spacing: 8) {
                ForEach(presets, id: \.id) { preset in
                    ChipButton(title: preset.name, isSelected: preset.id == presetID) {
                        manager.setEqualizerPreset(id: preset.id)
                    }
                }
            }
            if let capability = state.status.equalizer, capability.bandCount > 0,
               draftBands.count == capability.bandCount {
                bandEditor(capability)
            } else {
                EqualizerCurve(values: EqualizerCurve.approximateShape(for: presetID))
                    .frame(height: 80)
            }
        }
        .opacity(state.supportsEqualizer == nil ? 0.7 : 1)
    }

    private func bandEditor(_ capability: EqualizerCapability) -> some View {
        let range = Double(capability.bandRange.lowerBound)...Double(capability.bandRange.upperBound)
        let labels = capability.bandLabels
        return VStack(spacing: 10) {
            ZStack {
                EqualizerCurve(values: draftBands.map { $0 / max(range.upperBound, 1) })
                    .frame(height: 150)
                    .opacity(0.55)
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
            Text("Drag a band to adjust; changes are sent when you let go.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private func bandColumn(value: Binding<Double>, range: ClosedRange<Double>, label: String,
                            capability: EqualizerCapability) -> some View {
        VStack(spacing: 6) {
            Text(value.wrappedValue > 0 ? "+\(Int(value.wrappedValue))" : "\(Int(value.wrappedValue))")
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            VerticalBandSlider(value: value, range: range) { editing in
                editingBand = editing
                if !editing { commitBands(capability) }
            }
            .frame(width: 28, height: 150)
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

    private var qualityCard: some View {
        Card("Sound Quality") {
            RowStack {
                if state.supportsDSEE != false {
                    ToggleSettingRow(title: "DSEE", detail: "Upscales compressed music in real time",
                                     symbol: "sparkles",
                                     isOn: Binding(get: { state.dseeEnabled }, set: { manager.setDSEE($0) }))
                }
                if let priority = state.status.connectionPriority {
                    RowDivider()
                    SettingRow("Bluetooth Connection", detail: priority == .soundQuality
                               ? "Higher bit rate when the signal allows" : "Fewer dropouts in busy places",
                               symbol: "antenna.radiowaves.left.and.right") {
                        Picker("Bluetooth connection", selection: Binding(get: { priority },
                                                                         set: { manager.setConnectionPriority($0) })) {
                            Text("Sound Quality").tag(ConnectionPriority.soundQuality)
                            Text("Stable Connection").tag(ConnectionPriority.stableConnection)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                }
                if let codec = state.status.codec, codec != .unsettled {
                    RowDivider()
                    SettingRow("Codec", detail: "Chosen by macOS and the headset", symbol: "waveform") {
                        CodecBadge(codec: codec)
                    }
                }
            }
        }
    }
}

// MARK: - Voice

struct VoicePage: View {
    @ObservedObject var state: SonyHeadphoneState
    let manager: SonyBluetoothManager

    var body: some View {
        PageScaffold("Voice", subtitle: "Talking to people and hearing the headset") {
            if !state.isDeviceConnected {
                NotConnectedCard()
            } else {
                if state.supportsSpeakToChat != false {
                    Card("Speak-to-Chat") {
                        ToggleSettingRow(title: "Speak-to-Chat",
                                         detail: "Pauses music and lets sound in when you start talking",
                                         symbol: "bubble.left.and.bubble.right",
                                         isOn: Binding(get: { state.speakToChatEnabled },
                                                       set: { manager.setSpeakToChat($0) }))
                        if let options = state.status.speakToChatOptions {
                            SpeakToChatOptionsView(options: options) { manager.setSpeakToChatOptions($0) }
                                .padding(.leading, 48)
                        }
                    }
                }
                if let guidance = state.status.voiceGuidance {
                    Card("Voice Guidance") {
                        ToggleSettingRow(title: "Voice Guidance",
                                         detail: "Spoken notices for power, battery and connections",
                                         symbol: "speaker.wave.2",
                                         isOn: Binding(get: { guidance }, set: { manager.setVoiceGuidance($0) }))
                        if let volume = state.status.voiceGuidanceVolume {
                            HStack(spacing: 10) {
                                Text("Volume").font(.system(size: 12)).foregroundStyle(.secondary)
                                Slider(value: Binding(get: { Double(volume) },
                                                      set: { manager.setVoiceGuidanceVolume(Int($0.rounded())) }),
                                       in: -2...2, step: 1)
                                    .tint(Theme.accent)
                                    .frame(maxWidth: 260)
                                Text(volume > 0 ? "+\(volume)" : "\(volume)")
                                    .font(.system(size: 12, weight: .semibold))
                                    .monospacedDigit()
                            }
                            .padding(.leading, 48)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Controls

struct ControlsPage: View {
    @ObservedObject var state: SonyHeadphoneState
    let manager: SonyBluetoothManager

    var body: some View {
        PageScaffold("Controls", subtitle: "Buttons, wearing and power") {
            if !state.isDeviceConnected {
                NotConnectedCard()
            } else {
                if state.hasButtonControls { buttonsCard }
                wearingCard
                let toggles = state.status.generalSettings.filter { $0.isBoolean && $0.value != nil }
                if !toggles.isEmpty {
                    Card("More Settings") {
                        RowStack {
                            ForEach(Array(toggles.enumerated()), id: \.element.id) { index, setting in
                                if index > 0 { RowDivider() }
                                ToggleSettingRow(title: setting.title, detail: setting.detail,
                                                 symbol: setting.symbolName,
                                                 isOn: Binding(get: { setting.value ?? false },
                                                               set: { manager.setGeneralSetting(slot: setting.slot, value: $0) }))
                            }
                        }
                    }
                }
            }
        }
    }

    private var buttonsCard: some View {
        Card("Buttons", subtitle: "What a tap on each earbud does") {
            RowStack {
                if let buttons = state.buttonFunctions {
                    buttonRow("Left", symbol: "l.circle", selection: buttons.left) {
                        manager.setButtonFunctions(ButtonAssignment(left: $0, right: buttons.right))
                    }
                    RowDivider()
                    buttonRow("Right", symbol: "r.circle", selection: buttons.right) {
                        manager.setButtonFunctions(ButtonAssignment(left: buttons.left, right: $0))
                    }
                }
                if let cycle = state.ambientButtonCycle {
                    RowDivider()
                    SettingRow("Sound Mode Button", detail: "Modes the button steps through",
                               symbol: "arrow.triangle.2.circlepath") {
                        Picker("Sound mode button", selection: Binding(get: { cycle },
                                                                       set: { manager.setAmbientButtonCycle($0) })) {
                            ForEach(AmbientButtonCycle.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                if let touch = state.touchSensorEnabled {
                    RowDivider()
                    ToggleSettingRow(title: "Touch Controls", symbol: "hand.tap",
                                     isOn: Binding(get: { touch }, set: { manager.setTouchSensor($0) }))
                }
            }
        }
    }

    private func buttonRow(_ side: String, symbol: String, selection: EarbudButtonFunction,
                           onChange: @escaping (EarbudButtonFunction) -> Void) -> some View {
        SettingRow("\(side) Earbud", symbol: symbol) {
            Picker("\(side) earbud", selection: Binding(get: { selection }, set: onChange)) {
                ForEach(EarbudButtonFunction.allCases.filter {
                    $0 != .ambientSoundControl || state.soundControl != .none || selection == $0
                }) { function in
                    Text(function == .ambientSoundControl && state.soundControl == .ambientOnly
                         ? "Ambient Sound" : function.title).tag(function)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    @ViewBuilder
    private var wearingCard: some View {
        let status = state.status
        if status.autoPause != nil || status.autoPowerOff != nil || status.canPowerOff {
            Card("Wearing & Power") {
                RowStack {
                    if let autoPause = status.autoPause {
                        ToggleSettingRow(title: "Pause When Taken Off",
                                         detail: "Resumes when you put them back on",
                                         symbol: "pause.circle",
                                         isOn: Binding(get: { autoPause }, set: { manager.setAutoPause($0) }))
                    }
                    if let current = status.autoPowerOff {
                        RowDivider()
                        SettingRow("Automatic Power Off", symbol: "power") {
                            Picker("Automatic power off", selection: Binding(get: { current },
                                                                             set: { manager.setAutoPowerOff($0) })) {
                                ForEach(autoPowerOffOptions(current: current), id: \.self) { id in
                                    Text(AutoPowerOff.title(for: id)).tag(id)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                    if status.canPowerOff {
                        RowDivider()
                        PowerOffRow(manager: manager)
                    }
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
    let manager: SonyBluetoothManager
    @State private var confirming = false

    var body: some View {
        SettingRow("Turn Off Headphones", symbol: "power.circle") {
            Button("Turn Off…") { confirming = true }
                .controlSize(.small)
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
    @ObservedObject var state: SonyHeadphoneState
    let manager: SonyBluetoothManager
    @AppStorage("pinPlaybackToThisMac") private var pinToThisMac = false

    var body: some View {
        PageScaffold("Connections", subtitle: "Devices these headphones are paired with") {
            if !state.isDeviceConnected {
                NotConnectedCard()
            } else {
                if let devices = state.pairedDevices {
                    Card("Paired Devices") {
                        if state.isChangingConnection { ProgressView().controlSize(.small) }
                    } content: {
                        if devices.isEmpty {
                            Text("No paired devices reported.").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        VStack(spacing: 2) {
                            ForEach(devices) { device in
                                PairedDeviceRow(device: device, state: state, manager: manager, allowsForget: true)
                            }
                        }
                        if let error = state.connectionError {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                        }
                    }
                    Card {
                        ToggleSettingRow(title: "Keep Audio on This Mac",
                                         detail: "If another device takes over playback, switch back to this Mac",
                                         symbol: "pin",
                                         isOn: Binding(get: { pinToThisMac }, set: { value in
                                             pinToThisMac = value
                                             manager.pinPlaybackToThisMac = value
                                         }))
                    }
                }
                if let pairing = state.status.pairingMode {
                    Card {
                        ToggleSettingRow(title: "Pair a New Device",
                                         detail: "Makes the headphones discoverable for a few minutes",
                                         symbol: "plus.circle",
                                         isOn: Binding(get: { pairing }, set: { manager.setPairingMode($0) }))
                    }
                }
            }
        }
    }
}

// MARK: - Settings

struct SettingsPage: View {
    @ObservedObject var state: SonyHeadphoneState
    let manager: SonyBluetoothManager
    @ObservedObject var updater: UpdateController

    @AppStorage(AppSettings.hideMenuBarIconWhenDisconnected) private var hideWhenDisconnected = true
    @AppStorage(DeviceFinish.storageKey) private var finishRaw = DeviceFinish.black.rawValue
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        PageScaffold("Settings") {
            Card("Menu Bar") {
                RowStack {
                    ToggleSettingRow(title: "Show Only When Connected",
                                     detail: "Hide the menu bar icon while no headphones are connected. Open the app again to get here.",
                                     symbol: "menubar.rectangle",
                                     isOn: $hideWhenDisconnected)
                    RowDivider()
                    SettingRow("Sound Mode Shortcut", detail: "Works in any app", symbol: "keyboard") {
                        Text("⌥⌘A")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.control))
                    }
                }
            }
            Card("General") {
                RowStack {
                    ToggleSettingRow(title: "Open at Login", symbol: "power",
                                     isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
                    if let loginError = loginError {
                        Text(loginError)
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                            .padding(.leading, 48)
                    }
                    RowDivider()
                    SettingRow("Model Colour", detail: "Colour of the 3D model on My Device",
                               symbol: "paintpalette") {
                        Picker("Model colour", selection: $finishRaw) {
                            ForEach(DeviceFinish.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }
            Card("Updates", subtitle: updater.versionDescription) {
                UpdatesSettingsSection(controller: updater, showsHeader: false, showsCardBackground: false)
            }
            Card("Troubleshooting") {
                RowStack {
                    SettingRow("Reconnect", detail: "Reopen the control channel to the headphones",
                               symbol: "arrow.clockwise") {
                        Button("Reconnect") {
                            manager.ensureControlChannel()
                            manager.refreshStatus()
                        }
                        .controlSize(.small)
                        .disabled(!state.isDeviceConnected)
                    }
                    RowDivider()
                    SettingRow("Diagnostics", detail: "Connection details and the recent packet trace",
                               symbol: "doc.on.clipboard") {
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(manager.diagnosticsReport(), forType: .string)
                        }
                        .controlSize(.small)
                    }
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
    let manager: SonyBluetoothManager
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Activity").font(.system(size: 26, weight: .bold))
                    Text("Everything sent to and received from the headphones (TX = Mac → headset).")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                TextField("Filter", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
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
                    .padding(12)
                }
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                .onAppear { proxy.scrollTo(visibleLines.count - 1, anchor: .bottom) }
                .onChange(of: log.lines.count) { _ in
                    if filter.isEmpty { proxy.scrollTo(visibleLines.count - 1, anchor: .bottom) }
                }
            }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 28)
    }

    private var visibleLines: [String] {
        guard !filter.isEmpty else { return log.lines }
        return log.lines.filter { $0.localizedCaseInsensitiveContains(filter) }
    }

    private func color(for line: String) -> Color {
        if line.contains(" TX ") { return Theme.accent }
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
        PageScaffold("About") {
            Card {
                HStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.6)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                        Image(systemName: "headphones")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(Theme.accentText)
                    }
                    .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppInfo.name).font(.system(size: 18, weight: .bold))
                        Text(version).font(.system(size: 12)).foregroundStyle(.secondary)
                        Text("Free and open source under the GNU GPL v3. No account, no analytics: it talks to your headphones over Bluetooth, and to GitHub only to check for updates.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Card("Thanks") {
                VStack(alignment: .leading, spacing: 8) {
                    credit("Open Sound Connect", "Feature set and protocol notes (MIT)")
                    credit("Gadgetbridge", "Sony protocol research")
                    credit("SonyHeadphonesClient (Plutoberth)", "Protocol reference (MIT)")
                    credit("libmdr", "Protocol reference")
                }
            }
            Text("Not affiliated with or endorsed by Sony. Sony and product names are trademarks of their owners.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private func credit(_ name: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).font(.system(size: 12, weight: .semibold))
            Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
}
