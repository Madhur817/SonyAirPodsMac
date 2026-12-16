//
//  MainWindowView.swift
//  OpenSoundLink
//
//  The app window, laid out like System Settings: the connected device at
//  the top of the sidebar, sections with coloured icons under it (Scenes,
//  Sound, Voice, Controls, Connections, Settings, Activity, About), and
//  pages built from grouped forms. The popover stays small; everything
//  else lives here.
//

import SwiftUI

enum MainSection: String, CaseIterable, Identifiable {
    case device, scenes, sound, voice, controls, devices, settings, activity, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .device: return "My Device"
        case .scenes: return "Scenes"
        case .sound: return "Sound"
        case .voice: return "Voice"
        case .controls: return "Controls"
        case .devices: return "Connections"
        case .settings: return "Settings"
        case .activity: return "Activity"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .device: return "headphones"
        case .scenes: return "theatermasks.fill"
        case .sound: return "speaker.wave.2.fill"
        case .voice: return "bubble.left.and.bubble.right.fill"
        case .controls: return "hand.tap.fill"
        case .devices: return "laptopcomputer.and.iphone"
        case .settings: return "gearshape.fill"
        case .activity: return "waveform.path.ecg"
        case .about: return "info"
        }
    }

    /// The colour of the section's sidebar icon.
    var tint: Color {
        switch self {
        case .device: return .gray
        case .scenes: return .indigo
        case .sound: return .pink
        case .voice: return .orange
        case .controls: return .gray
        case .devices: return .blue
        case .settings: return .gray
        case .activity: return .green
        case .about: return .gray
        }
    }

    /// Sections about the app rather than the headset; always shown.
    static let appSections: [MainSection] = [.settings, .activity, .about]
}

/// Which section the window shows; the popover and menu can change it.
final class MainWindowRouter: ObservableObject {
    @Published var selection: MainSection? = .device
}

/// Sizes shared with MainWindowController.
enum MainWindowMetrics {
    /// The window's title bar with its (empty) unified toolbar. Pages draw
    /// their title in it, the way System Settings does.
    static let titleBarHeight: CGFloat = 52
}

struct MainWindowView: View {
    @ObservedObject var state: HeadsetState
    @ObservedObject var router: MainWindowRouter
    let manager: HeadsetController
    let updater: UpdateController
    let scenes: SceneStore

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 700, minHeight: 480)
        .onChange(of: availableSections) { sections in
            if let current = router.selection, !sections.contains(current) { router.selection = .device }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $router.selection) {
            SidebarDeviceRow(state: state)
                .tag(MainSection.device)
            if !deviceSections.isEmpty {
                Section {
                    ForEach(deviceSections) { section in
                        SidebarLabel(section: section).tag(section)
                    }
                }
            }
            Section {
                ForEach(MainSection.appSections) { section in
                    SidebarLabel(section: section).tag(section)
                }
            }
        }
        .listStyle(.sidebar)
    }

    /// Headset sections that have something to show for this model.
    private var deviceSections: [MainSection] {
        availableSections.filter { $0 != .device && !MainSection.appSections.contains($0) }
    }

    private var availableSections: [MainSection] {
        // Scenes can be edited without headphones; applying one needs them.
        var sections: [MainSection] = [.device, .scenes]
        guard state.isDeviceConnected else { return sections + MainSection.appSections }
        if !state.isSony {
            // Other brands: pages for what their snapshot has.
            let snapshot = state.snapshot
            func has(_ page: HeadsetSettingsPage) -> Bool { snapshot.extras.contains { $0.page == page } }
            if snapshot.equalizer != nil || snapshot.soundStyle != nil || has(.sound) { sections.append(.sound) }
            if has(.voice) { sections.append(.voice) }
            if has(.controls) || has(.device) || snapshot.wear != nil { sections.append(.controls) }
            return sections + MainSection.appSections
        }
        let status = state.status
        if state.supportsEqualizer != false || state.supportsDSEE != false || status.connectionPriority != nil {
            sections.append(.sound)
        }
        if state.supportsSpeakToChat != false || status.voiceGuidance != nil {
            sections.append(.voice)
        }
        if state.hasButtonControls || status.autoPause != nil || status.autoPowerOff != nil
            || status.canPowerOff || status.generalSettings.contains(where: { $0.isBoolean && $0.value != nil }) {
            sections.append(.controls)
        }
        if status.pairedDevices != nil || status.pairingMode != nil {
            sections.append(.devices)
        }
        return sections + MainSection.appSections
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        switch router.selection ?? .device {
        case .device: MyDevicePage(state: state, manager: manager)
        case .scenes: ScenesPage(state: state, scenes: scenes, manager: manager)
        case .sound: SoundPage(state: state, manager: manager)
        case .voice: VoicePage(state: state, manager: manager)
        case .controls: ControlsPage(state: state, manager: manager)
        case .devices: ConnectionsPage(state: state, manager: manager)
        case .settings: SettingsPage(state: state, manager: manager, updater: updater)
        case .activity: ActivityPage(log: DiagnosticLog.shared, manager: manager)
        case .about: AboutPage()
        }
    }
}

// MARK: - Sidebar rows

/// The headset at the top of the sidebar, like the Apple Account row in
/// System Settings. Selecting it shows My Device.
private struct SidebarDeviceRow: View {
    @ObservedObject var state: HeadsetState

    var body: some View {
        HStack(spacing: 10) {
            DeviceGlyph(form: state.deviceForm, size: 34)
                .opacity(state.isDeviceConnected ? 1 : 0.6)
            VStack(alignment: .leading, spacing: 1) {
                Text(state.isDeviceConnected ? state.displayName : "No Headphones")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        guard state.isDeviceConnected else { return "Not Connected" }
        if state.isConnecting { return "Connecting…" }
        if let battery = state.primaryBattery { return "\(state.statusText) · \(battery.level)%" }
        return state.statusText
    }
}

private struct SidebarLabel: View {
    let section: MainSection

    var body: some View {
        Label {
            Text(section.title)
        } icon: {
            SettingsIcon(symbol: section.symbol, tint: section.tint)
        }
    }
}

// MARK: - Page scaffolding

/// A page of the main window, with its title in the window's title bar.
struct Pane<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .frame(height: MainWindowMetrics.titleBarHeight)
                .accessibilityAddTraits(.isHeader)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
    }
}

/// A page made of grouped sections, like a System Settings pane.
struct FormPane<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        Pane(title) {
            Form {
                content
            }
            .formStyle(.grouped)
            .toggleStyle(.switch)
        }
    }
}

/// Shown on device pages while no headset is connected.
struct NotConnectedSection: View {
    var body: some View {
        Section {
            LabeledContent {
                Button("Bluetooth Settings…") { openBluetoothSettings() }
            } label: {
                RowLabel("Connect Your Headphones",
                         detail: "Connect your headphones in Bluetooth settings. Their controls appear here automatically.")
            }
        }
    }
}

func openBluetoothSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
        NSWorkspace.shared.open(url)
    }
}
