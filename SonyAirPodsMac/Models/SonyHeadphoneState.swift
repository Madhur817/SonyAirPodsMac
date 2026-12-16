//
//  SonyHeadphoneState.swift
//  SonyAirPodsMac
//
//  Single source of truth for the UI. Mutated only on the main thread
//  (IOBluetooth, CoreAudio listeners and Carbon hotkeys all deliver there).
//

import Foundation
import Combine

struct BatteryReading: Equatable {
    var level: Int
    var isCharging: Bool
}

enum DeviceForm: Equatable {
    case overEar
    case earbuds

    var symbolName: String {
        switch self {
        case .overEar: return "headphones"
        case .earbuds: return "earbuds"
        }
    }

    /// Sony's naming: WF-xxxx and LinkBuds are true-wireless earbuds.
    static func guess(fromName name: String) -> DeviceForm {
        let upper = name.uppercased()
        if upper.contains("WF-") || upper.contains("LINKBUDS") {
            // "LinkBuds Max" is an over-ear headset despite the name.
            return upper.contains("MAX") ? .overEar : .earbuds
        }
        return .overEar
    }
}

final class SonyHeadphoneState: ObservableObject {

    // MARK: Connection

    /// Baseband/A2DP link to a supported Sony device is up.
    @Published var isDeviceConnected = false
    /// The MDR RFCOMM control channel is open (Sony closes it when idle).
    @Published var isRFCOMMChannelOpen = false
    /// Init handshake finished and the protocol version is known.
    @Published var isHandshakeComplete = false
    /// RFCOMM open / handshake in progress.
    @Published var isConnecting = false

    @Published var deviceName = ""
    @Published var deviceAddress = ""
    @Published var deviceForm: DeviceForm = .overEar
    @Published var protocolVersion: SonyProtocolVersion?

    // MARK: Battery

    /// Over-ear headsets.
    @Published var battery: BatteryReading?
    /// True-wireless earbuds.
    @Published var leftBattery: BatteryReading?
    @Published var rightBattery: BatteryReading?
    @Published var caseBattery: BatteryReading?

    // MARK: Sound settings

    @Published var soundMode: SoundMode = .noiseCancelling
    @Published var ambientLevel: Int = 20
    @Published var focusOnVoice = false
    @Published var dseeEnabled = false
    @Published var speakToChatEnabled = false
    @Published var equalizerPreset: SonyEQPreset = .off

    /// What we know about features from the device's own replies. A feature
    /// whose state never arrived is shown, but marked as unconfirmed.
    @Published var supportsDSEE: Bool?
    @Published var supportsSpeakToChat: Bool?
    @Published var supportsEqualizer: Bool?

    // MARK: Audio routing

    /// CoreAudio's default output is this headset.
    @Published var isActiveAudioOutput = false

    // MARK: Diagnostics

    @Published var lastError: String?

    // MARK: Derived

    /// A single number for the menu bar / HUD ring: the headset battery, or
    /// the lower of the two earbuds.
    var primaryBattery: BatteryReading? {
        if let battery = battery { return battery }
        switch (leftBattery, rightBattery) {
        case let (l?, r?): return l.level <= r.level ? l : r
        case let (l?, nil): return l
        case let (nil, r?): return r
        default: return nil
        }
    }

    var statusText: String {
        if !isDeviceConnected { return "Not Connected" }
        if isConnecting { return "Connecting…" }
        if isHandshakeComplete && isRFCOMMChannelOpen { return "Connected" }
        return "Connected · Idle"
    }

    // MARK: Mutations

    func resetForNewDevice(name: String, address: String) {
        deviceName = name
        deviceAddress = address
        deviceForm = DeviceForm.guess(fromName: name)
        protocolVersion = nil
        battery = nil
        leftBattery = nil
        rightBattery = nil
        caseBattery = nil
        supportsDSEE = nil
        supportsSpeakToChat = nil
        supportsEqualizer = nil
        isHandshakeComplete = false
        isRFCOMMChannelOpen = false
        lastError = nil
    }

    func markDisconnected() {
        isDeviceConnected = false
        isRFCOMMChannelOpen = false
        isHandshakeComplete = false
        isConnecting = false
        isActiveAudioOutput = false
    }
}
