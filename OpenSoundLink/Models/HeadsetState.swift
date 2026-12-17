//
//  HeadsetState.swift
//  OpenSoundLink
//
//  Single source of truth for the UI. Mutated only on the main thread
//  (IOBluetooth, CoreAudio listeners and Carbon hotkeys all deliver there).
//
//  Every brand fills the brand-neutral part: the connection, the batteries,
//  the form and `snapshot` (noise control, EQ presets, extras…). A Sony
//  headset also fills the Sony fields (sound mode, ambient level, DSEE,
//  `status`…), which the Sony controls read as before; for other brands they
//  stay at "not supported", so those controls hide themselves.
//

import Foundation
import Combine

final class HeadsetState: ObservableObject {

    // MARK: Brand

    /// Whose protocol the connected headset speaks.
    @Published var brand: HeadsetBrand = .sony
    /// Everything the brand-neutral UI shows, for any brand.
    @Published var snapshot = HeadsetSnapshot(brand: .sony, deviceName: "")

    var isSony: Bool { brand == .sony }

    // MARK: Connection

    /// Baseband/A2DP link to a supported device is up.
    @Published var isDeviceConnected = false
    /// The RFCOMM control channel is open (Sony closes it when idle).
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
        if let model = snapshot.modelName, !model.isEmpty { return model }
        return deviceName.isEmpty ? "Headphones" : deviceName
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
    var equalizerPresetChoices: [EqualizerPresetInfo] { status.equalizerPresetChoices }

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

    // MARK: Noise control, any brand

    /// The current sound mode's name and SF Symbol, for the HUD and the menu
    /// bar tooltip: Sony's names on a Sony headset, else the brand-neutral
    /// ones. nil when the headset has no modes (or hasn't reported one).
    var noiseModeDisplay: (title: String, symbolName: String)? {
        if isSony {
            return soundControl == .none ? nil : (soundMode.displayName, soundMode.symbolName)
        }
        guard let current = snapshot.noiseControl?.current else { return nil }
        return (current.title, current.mode.symbolName)
    }

    // MARK: Scenes

    /// What scenes save from and fit to: the Sony status for a Sony headset,
    /// else the brand-neutral snapshot.
    var sceneHeadset: SceneHeadset { isSony ? status : snapshot }

    /// The headset has reported its settings at least once on this
    /// connection (Sony: the protocol version is known).
    var hasReportedSettings: Bool {
        if isSony { return protocolVersion != nil }
        return snapshot.isHandshakeComplete || snapshot.noiseControl?.current != nil
            || snapshot.equalizer?.currentID != nil
    }

    // MARK: Adaptive sound, listening mode, playback, wearing
    // (all from `status`; nil = the headset didn't report it, so hidden)

    /// Automatic ambient sound on noise-adaptive headsets.
    var adaptiveAmbient: Bool? { status.adaptiveAmbient }

    var wearingStatusTitle: String? {
        if isSony { return status.wearingStatus.map { $0.title(for: deviceForm) } }
        guard let wear = snapshot.wear else { return nil }
        if let onHead = wear.onHead { return onHead ? "On Head" : "Not Worn" }
        switch (wear.leftInEar, wear.rightInEar) {
        case (true?, true?): return "In Both Ears"
        case (false?, true?): return "Left Earbud Out"
        case (true?, false?): return "Right Earbud Out"
        case (false?, false?): return "Not in Ears"
        default: return nil
        }
    }

    /// "72 dB", or why there's no reading.
    var soundPressureText: String? {
        guard let reading = status.soundPressure else { return nil }
        return reading.level.map { "\($0) dB" } ?? reading.unavailableReason
    }

    /// Media keys and volume, when the headset reports playback state (nil
    /// otherwise, so the Now Playing controls are hidden). Sony: from its
    /// status (an unknown state still shows the keys, as before); other
    /// brands: from their snapshot, only once the driver reports playback.
    var nowPlaying: NowPlayingInfo? {
        if isSony {
            guard let playback = status.playbackState else { return nil }
            return NowPlayingInfo(isPlaying: playback == .playing,
                                  volume: status.volume.map { HeadsetLevel(value: $0, range: SonyCommand.playbackVolumeRange) })
        }
        guard let playback = snapshot.playback, !snapshot.playbackControls.isEmpty else { return nil }
        return NowPlayingInfo(isPlaying: playback == .playing, volume: snapshot.volume)
    }

    /// The volume, for My Device, which shows it even without playback
    /// state on Sony (as before). Other brands: only with playback.
    var playbackVolume: HeadsetLevel? {
        if isSony { return status.volume.map { HeadsetLevel(value: $0, range: SonyCommand.playbackVolumeRange) } }
        return nowPlaying?.volume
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
        func set<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<HeadsetState, T>, _ value: T) {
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
        set(\.snapshot, status.headsetSnapshot(deviceName: deviceName))
    }

    /// Mirrors a brand-neutral driver (every brand but Sony). The Sony
    /// fields stay at "not supported", so the Sony controls stay hidden.
    func apply(_ snapshot: HeadsetSnapshot) {
        func set<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<HeadsetState, T>, _ value: T) {
            if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
        }
        func reading(_ battery: HeadsetBattery?) -> BatteryReading? {
            battery.map { BatteryReading(level: $0.level, isCharging: $0.isCharging) }
        }
        let form: DeviceForm = snapshot.form == .overEar ? .overEar : .earbuds
        set(\.deviceForm, form)
        set(\.isRFCOMMChannelOpen, snapshot.isChannelOpen)
        set(\.isHandshakeComplete, snapshot.isHandshakeComplete)
        set(\.isConnecting, snapshot.isConnecting)
        set(\.battery, reading(snapshot.batteries.single))
        set(\.leftBattery, reading(snapshot.batteries.left))
        set(\.rightBattery, reading(snapshot.batteries.right))
        set(\.caseBattery, reading(snapshot.batteries.chargingCase))
        set(\.lastError, snapshot.lastError)
        var status = HeadsetState.statusWithoutSonyControls
        status.form = form
        status.modelName = snapshot.modelName
        status.firmwareVersion = snapshot.firmwareVersion
        status.isChannelOpen = snapshot.isChannelOpen
        status.isHandshakeComplete = snapshot.isHandshakeComplete
        status.isConnecting = snapshot.isConnecting
        status.lastError = snapshot.lastError
        set(\.status, status)
        set(\.snapshot, snapshot)
    }

    /// A Sony status with every Sony control marked missing, for other brands.
    private static var statusWithoutSonyControls: SonyDeviceStatus {
        var status = SonyDeviceStatus()
        status.soundControl = .none
        status.supportsDSEE = false
        status.supportsSpeakToChat = false
        status.supportsEqualizer = false
        return status
    }

    func resetForNewDevice(name: String, address: String, brand: HeadsetBrand = .sony) {
        self.brand = brand
        deviceName = name
        deviceAddress = address
        deviceForm = brand == .sony ? DeviceForm.guess(fromName: name) : .earbuds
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
        if brand == .sony {
            status = SonyDeviceStatus()
            status.form = deviceForm
            snapshot = status.headsetSnapshot(deviceName: name)
        } else {
            soundControl = .none
            supportsDSEE = false
            supportsSpeakToChat = false
            supportsEqualizer = false
            status = HeadsetState.statusWithoutSonyControls
            status.form = deviceForm
            snapshot = HeadsetSnapshot(brand: brand, deviceName: name)
        }
    }

    func markDisconnected() {
        isDeviceConnected = false
        isRFCOMMChannelOpen = false
        isHandshakeComplete = false
        isConnecting = false
        isActiveAudioOutput = false
    }
}

/// What the Now Playing controls show: play or pause, and the volume if the
/// headset reports it.
struct NowPlayingInfo: Equatable {
    var isPlaying: Bool
    var volume: HeadsetLevel?
}
