//
//  MainWindowView.swift
//  OpenSoundLink
//
//  The full app window: a sidebar with the connected device and sections
//  (My Device, Scenes, Sound, Voice, Controls, Devices, Settings, Activity,
//  About).
//  The popover stays minimal; everything else lives here.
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
        case .scenes: return "theatermasks"
        case .sound: return "slider.vertical.3"
        case .voice: return "bubble.left.and.bubble.right"
        case .controls: return "hand.tap"
        case .devices: return "laptopcomputer.and.iphone"
        case .settings: return "gearshape"
        case .activity: return "waveform.path.ecg"
        case .about: return "info.circle"
        }
    }
}

/// Which section the window shows; the popover and menu can change it.
final class MainWindowRouter: ObservableObject {
    @Published var selection: MainSection? = .device
}

struct MainWindowView: View {
    @ObservedObject var state: SonyHeadphoneState
    @ObservedObject var router: MainWindowRouter
    let manager: SonyBluetoothManager
    let updater: UpdateController
    let scenes: SceneStore

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 240, max: 280)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DetailBackground())
        }
        .tint(Theme.accent)
        .frame(minWidth: 920, minHeight: 640)
        .onChange(of: availableSections) { sections in
            if let current = router.selection, !sections.contains(current) { router.selection = .device }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $router.selection) {
            Section {
                ForEach(primarySections) { section in
                    Label(section.title, systemImage: section.symbol).tag(section)
                }
            }
            Section {
                ForEach([MainSection.settings, .activity, .about]) { section in
                    Label(section.title, systemImage: section.symbol).tag(section)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            SidebarDeviceCard(state: state)
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 10)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill").font(.system(size: 10))
                Text("Local Bluetooth · No account")
                    .font(.system(size: 11))
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    /// Device sections that have something to show for this headset.
    private var primarySections: [MainSection] {
        availableSections.filter { ![.settings, .activity, .about].contains($0) }
    }

    private var availableSections: [MainSection] {
        var sections: [MainSection] = [.device, .scenes]
        guard state.isDeviceConnected else { return sections + [.settings, .activity, .about] }
        let status = state.status
        if state.supportsEqualizer != false || state.supportsDSEE != false || status.connectionPriority != nil {
            sections.append(.sound)
        }
        if state.supportsSpeakToChat != false || status.voiceGuidance != nil {
            sections.append(.voice)
        }
        if state.hasButtonControls || status.autoPause != nil || status.autoPowerOff != nil
            || status.generalSettings.contains(where: { $0.isBoolean }) {
            sections.append(.controls)
        }
        if status.pairedDevices != nil || status.pairingMode != nil {
            sections.append(.devices)
        }
        return sections + [.settings, .activity, .about]
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        switch router.selection ?? .device {
        case .device: MyDevicePage(state: state, manager: manager, router: router)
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

// MARK: - Sidebar device card

private struct SidebarDeviceCard: View {
    @ObservedObject var state: SonyHeadphoneState

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Theme.control)
                Image(systemName: state.deviceForm.symbolName)
                    .font(.system(size: 18, weight: .medium))
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(state.isDeviceConnected ? state.displayName : "No headphones")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle().fill(dotColor).frame(width: 6, height: 6)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        guard state.isDeviceConnected else { return "Not connected" }
        if state.isConnecting { return "Connecting…" }
        if let battery = state.primaryBattery { return "\(state.statusText) · \(battery.level)%" }
        return state.statusText
    }

    private var dotColor: Color {
        if !state.isDeviceConnected { return .secondary }
        return state.isHandshakeComplete && state.isRFCOMMChannelOpen ? .green : .orange
    }
}

// MARK: - Shared page scaffolding

/// Scrollable page with a large title.
struct PageScaffold<Content: View>: View {
    let title: String
    var subtitle: String?
    let content: Content

    init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 26, weight: .bold))
                    if let subtitle = subtitle {
                        Text(subtitle).font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
                .padding(.bottom, 4)
                content
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: 920, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

/// Shown on device pages while no headset is connected.
struct NotConnectedCard: View {
    var body: some View {
        Card {
            HStack(spacing: 14) {
                Image(systemName: "headphones")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text("No Sony headphones connected").font(.system(size: 14, weight: .semibold))
                    Text("Connect them in Bluetooth settings; controls appear here automatically.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Bluetooth Settings…") { openBluetoothSettings() }
            }
        }
    }
}

func openBluetoothSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
        NSWorkspace.shared.open(url)
    }
}

private struct DetailBackground: View {
    var body: some View {
        ZStack {
            VisualEffectBlur(material: .underWindowBackground, blendingMode: .behindWindow)
            LinearGradient(colors: [Theme.accent.opacity(0.07), .clear],
                           startPoint: .top, endPoint: .center)
        }
        .ignoresSafeArea()
    }
}
