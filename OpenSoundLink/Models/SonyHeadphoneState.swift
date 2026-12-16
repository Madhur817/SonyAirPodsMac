//
//  SonyHeadphoneState.swift
//  OpenSoundLink
//
//  Single source of truth for the UI. Mutated only on the main thread
//  (IOBluetooth, CoreAudio listeners and Carbon hotkeys all deliver there).
//

import Foundation
import Combine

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
    /// Which sound modes this model has (WF-C510: no noise cancelling).
    @Published var soundControl: SoundControlSupport = .noiseCancellingAndAmbient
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

    // MARK: Button controls (nil = the model doesn't have it; hidden)

    @Published var buttonFunctions: ButtonAssignment?
    @Published var ambientButtonCycle: AmbientButtonCycle?
    @Published var touchSensorEnabled: Bool?

    // MARK: Multipoint

    /// Devices the headset is paired with (nil = no multipoint).
    @Published var pairedDevices: [PairedDevice]?
    @Published var isChangingConnection = false
    @Published var connectionError: String?
    /// This Mac's Bluetooth address, to mark it in the device list.
    @Published var localDeviceAddress: String?

    var hasButtonControls: Bool {
        buttonFunctions != nil || ambientButtonCycle != nil || touchSensorEnabled != nil
    }

    func isThisMac(_ device: PairedDevice) -> Bool {
        guard let local = localDeviceAddress else { return false }
        return PairedDevice.normalizedAddress(local) == PairedDevice.normalizedAddress(device.address)
    }

    // MARK: Audio routing

    /// CoreAudio's default output is this headset.
    @Published var isActiveAudioOutput = false

    // MARK: Diagnostics

    @Published var lastError: String?

    // MARK: Full status

    /// Everything the session knows, for the main window's settings pages
    /// (model, firmware, codec, EQ bands, device settings…).
    @Published var status = SonyDeviceStatus()

    /// Model name from the headset, or the Bluetooth name.
    var displayName: String {
        if let model = status.modelName, !model.isEmpty { return model }
        return deviceName.isEmpty ? "Sony Headphones" : deviceName
    }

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

    /// The EQ preset in use, by the headset's code.
    var equalizerPresetID: UInt8 { status.equalizerPresetID ?? equalizerPreset.rawValue }

    /// Presets to offer: the ones the headset listed (else Sony's usual set),
    /// always including the current one.
    var equalizerPresetChoices: [EqualizerPresetInfo] {
        var list = status.equalizer?.presets ?? []
        if list.isEmpty {
            list = SonyEQPreset.selectable.map { EqualizerPresetInfo(id: $0.rawValue, name: $0.displayName) }
        }
        let current = equalizerPresetID
        if !list.contains(where: { $0.id == current }) {
            list.append(EqualizerPresetInfo(id: current, name: EqualizerPresetInfo.displayName(for: current)))
        }
        return list
    }

    /// What an earbud button can be set to. Models without sound-mode control
    /// can't assign it to a button, unless the headset already has it there.
    func buttonFunctionChoices(including current: EarbudButtonFunction) -> [EarbudButtonFunction] {
        EarbudButtonFunction.allCases.filter {
            $0 != .ambientSoundControl || soundControl != .none || current == $0
        }
    }

    func buttonFunctionTitle(_ function: EarbudButtonFunction) -> String {
        if function == .ambientSoundControl, soundControl == .ambientOnly { return "Ambient Sound" }
        return function.title
    }

    // MARK: Adaptive sound, listening mode, playback, wearing
    // (all from `status`; nil = the headset didn't report it, so hidden)

    /// Automatic ambient sound on noise-adaptive headsets.
    var adaptiveAmbient: Bool? { status.adaptiveAmbient }

    var wearingStatusTitle: String? {
        status.wearingStatus.map { $0.title(for: deviceForm) }
    }

    /// "72 dB", or why there's no reading.
    var soundPressureText: String? {
        guard let reading = status.soundPressure else { return nil }
        return reading.level.map { "\($0) dB" } ?? reading.unavailableReason
    }

    /// The headset can show or change something that changes while you
    /// listen, so an open page should re-read it now and then.
    var hasLiveReadings: Bool {
        status.soundPressure != nil || status.playbackState != nil || status.volume != nil
    }

    // MARK: Mutations

    /// Mirrors the protocol session's status. Assigns only changed values so
    /// SwiftUI doesn't re-render for no-op updates.
    func apply(_ status: SonyDeviceStatus) {
        func set<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<SonyHeadphoneState, T>, _ value: T) {
            if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
        }
        set(\.deviceForm, status.form)
        set(\.protocolVersion, status.protocolVersion)
        set(\.isRFCOMMChannelOpen, status.isChannelOpen)
        set(\.isHandshakeComplete, status.isHandshakeComplete)
        set(\.isConnecting, status.isConnecting)
        set(\.battery, status.battery)
        set(\.leftBattery, status.leftBattery)
        set(\.rightBattery, status.rightBattery)
        set(\.caseBattery, status.caseBattery)
        set(\.soundControl, status.soundControl)
        set(\.soundMode, status.soundMode)
        set(\.ambientLevel, status.ambientLevel)
        set(\.focusOnVoice, status.focusOnVoice)
        set(\.dseeEnabled, status.dseeEnabled)
        set(\.speakToChatEnabled, status.speakToChatEnabled)
        set(\.equalizerPreset, status.equalizerPreset)
        set(\.supportsDSEE, status.supportsDSEE)
        set(\.supportsSpeakToChat, status.supportsSpeakToChat)
        set(\.supportsEqualizer, status.supportsEqualizer)
        set(\.buttonFunctions, status.buttonFunctions)
        set(\.ambientButtonCycle, status.ambientButtonCycle)
        set(\.touchSensorEnabled, status.touchSensorEnabled)
        set(\.pairedDevices, status.pairedDevices)
        set(\.isChangingConnection, status.isChangingConnection)
        set(\.connectionError, status.connectionError)
        set(\.lastError, status.lastError)
        set(\.status, status)
    }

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
        buttonFunctions = nil
        ambientButtonCycle = nil
        touchSensorEnabled = nil
        pairedDevices = nil
        isChangingConnection = false
        connectionError = nil
        isHandshakeComplete = false
        isRFCOMMChannelOpen = false
        lastError = nil
        status = SonyDeviceStatus()
        status.form = deviceForm
    }

    func markDisconnected() {
        isDeviceConnected = false
        isRFCOMMChannelOpen = false
        isHandshakeComplete = false
        isConnecting = false
        isActiveAudioOutput = false
    }
}
