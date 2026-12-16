//
//  SonyDeviceSession.swift
//  OpenSoundLink
//
//  Everything that happens on the MDR control channel, independent of
//  IOBluetooth: Init handshake, status queries, queued user intents (silent
//  reconnect), ANC payload-layout learning, battery handling and stale-reply
//  protection.
//
//  Foundation-only so it runs against a simulated headset in unit tests.
//  It is the Sony `HeadsetDriver` (SonyDeviceSession+HeadsetDriver.swift):
//  the app's RFCOMM transport opens the channel (SonyTransport) and
//  HeadsetController mirrors `status` into the UI.
//
//  Not thread-safe: use from the main thread.
//

import Foundation

// MARK: - Shared value types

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

    /// First guess from Sony's naming (WF-xxxx and LinkBuds are earbuds).
    /// Corrected as soon as the device answers a battery query.
    static func guess(fromName name: String) -> DeviceForm {
        let upper = name.uppercased()
        if upper.contains("WF-") || upper.contains("LINKBUDS") {
            // "LinkBuds Max" is an over-ear headset despite the name.
            return upper.contains("MAX") ? .overEar : .earbuds
        }
        return .overEar
    }
}

/// Everything the UI shows about the headset's control channel.
struct SonyDeviceStatus: Equatable {
    var form: DeviceForm = .overEar
    var soundControl: SoundControlSupport = .noiseCancellingAndAmbient
    var protocolVersion: SonyProtocolVersion?

    var isChannelOpen = false
    var isHandshakeComplete = false
    var isConnecting = false

    /// Over-ear headsets.
    var battery: BatteryReading?
    /// True-wireless earbuds. nil = no reading (yet), or the bud is not
    /// reporting (Sony reports 0 for a bud that is out of range).
    var leftBattery: BatteryReading?
    var rightBattery: BatteryReading?
    var caseBattery: BatteryReading?

    var soundMode: SoundMode = .noiseCancelling
    var ambientLevel = 20
    var focusOnVoice = false
    var dseeEnabled = false
    var speakToChatEnabled = false
    var equalizerPreset: SonyEQPreset = .off

    /// nil until known: true once the device answers the query, false if it
    /// stays silent after the status queries settle.
    var supportsDSEE: Bool?
    var supportsSpeakToChat: Bool?
    var supportsEqualizer: Bool?

    // Button controls. nil = the headset hasn't answered (or doesn't have it),
    // so the UI hides the control.
    var buttonFunctions: ButtonAssignment?
    var ambientButtonCycle: AmbientButtonCycle?
    var touchSensorEnabled: Bool?

    /// Multipoint: devices the headset is paired with. nil = not supported or
    /// not answered yet.
    var pairedDevices: [PairedDevice]?
    /// A connect / disconnect / switch request is waiting for the headset.
    var isChangingConnection = false
    /// Why the last connect / disconnect / switch request failed.
    var connectionError: String?
    /// The headset is discoverable for pairing a new device (nil = unknown).
    var pairingMode: Bool?

    // Identity, from the headset itself.
    var modelName: String?
    var firmwareVersion: String?
    var codec: AudioCodec?
    /// Sony "support function" codes (nil = the headset didn't list them).
    var supportedFunctions: [UInt8]?

    // Equalizer details. `equalizer` is nil until the headset describes it.
    var equalizer: EqualizerCapability?
    var equalizerPresetID: UInt8?
    var equalizerBands: [Int]?
    var clearBass: Int?

    // Sound quality / Speak-to-Chat options (nil = not reported).
    var connectionPriority: ConnectionPriority?
    var speakToChatOptions: SpeakToChatOptions?

    // Device settings (nil = not reported, so hidden).
    var autoPowerOff: UInt8?
    var autoPowerOffOptions: [UInt8] = []
    var autoPause: Bool?
    var voiceGuidance: Bool?
    var voiceGuidanceVolume: Int?
    var generalSettings: [GeneralSetting] = []
    var canPowerOff = false

    // Adaptive sound, NC Optimizer, listening modes, playback, safe listening,
    // wearing. nil = the headset didn't report it, so the UI hides it.
    /// Automatic ambient sound (noise-adaptive headsets, ANC sub-command 0x19).
    var adaptiveAmbient: Bool?
    var adaptiveSensitivity: AdaptiveSensitivity?
    var ncOptimizer: NCOptimizerState?
    /// Modes this headset offers, `.standard` first.
    var listeningModes: [ListeningMode]?
    var listeningMode: ListeningMode?
    var backgroundMusicRoom: BGMRoomSize?
    /// Modes the headset says can't be switched on right now.
    var unavailableListeningModes: Set<ListeningMode> = []
    /// Why the last listening-mode change was refused.
    var listeningModeError: String?
    var playbackState: PlaybackState?
    /// 0…30.
    var volume: Int?
    var soundPressure: SoundPressureReading?
    var wearingStatus: WearingStatus?

    var lastError: String?
}

/// The RFCOMM control channel, as seen by the session: the brand-neutral
/// `HeadsetTransport` (isOpen, write, openChannel).
typealias SonyTransport = HeadsetTransport

/// Something the user asked for, resolved to bytes at send time because the
/// payload depends on what the handshake learns.
enum SonyIntent {
    case applySoundMode
    case setUpscaling(Bool)
    case setSpeakToChat(Bool)
    case setEqualizerPreset(UInt8)
    case setEqualizerBands([Int], clearBass: Int?)
    /// A scene's equalizer: the preset, then its band levels. One intent, so
    /// a queued scene doesn't lose the preset to the bands (same key).
    case setEqualizerPresetAndBands(UInt8, bands: [Int], clearBass: Int?)
    case setConnectionPriority(ConnectionPriority)
    case setSpeakToChatOptions(SpeakToChatOptions)
    case setAutoPowerOff(UInt8)
    case setAutoPause(Bool)
    case setVoiceGuidance(Bool)
    case setVoiceGuidanceVolume(Int)
    case setGeneralSetting(slot: UInt8, value: Bool)
    case setPairingMode(Bool)
    case powerOff
    case setButtonFunctions(ButtonAssignment)
    case setAmbientButtonCycle(AmbientButtonCycle)
    case setTouchSensor(Bool)
    case peripheral(PeripheralAction, address: String)
    case switchPlaybackSource(address: String)
    case ncOptimizer(start: Bool)
    case setListeningMode(ListeningMode, room: BGMRoomSize)
    case setVolume(Int)
    case playbackControl(PlaybackControl)
    case refreshStatus

    /// Intents with the same key replace each other while queued.
    var coalescingKey: String {
        switch self {
        case .applySoundMode: return "soundMode"
        case .setUpscaling: return "upscaling"
        case .setSpeakToChat: return "speakToChat"
        case .setEqualizerPreset, .setEqualizerBands, .setEqualizerPresetAndBands: return "equalizer"
        case .setConnectionPriority: return "connectionPriority"
        case .setSpeakToChatOptions: return "speakToChatOptions"
        case .setAutoPowerOff: return "autoPowerOff"
        case .setAutoPause: return "autoPause"
        case .setVoiceGuidance: return "voiceGuidance"
        case .setVoiceGuidanceVolume: return "voiceGuidanceVolume"
        case .setGeneralSetting(let slot, _): return "general-\(slot)"
        case .setPairingMode: return "pairingMode"
        case .powerOff: return "powerOff"
        case .setButtonFunctions: return "buttons"
        case .setAmbientButtonCycle: return "ambientButton"
        case .setTouchSensor: return "touchSensor"
        case .peripheral(_, let address): return "peripheral-\(PairedDevice.normalizedAddress(address))"
        case .switchPlaybackSource: return "switchSource"
        case .ncOptimizer: return "ncOptimizer"
        case .setListeningMode: return "listeningMode"
        case .setVolume: return "volume"
        case .playbackControl(let control):
            return control == .play || control == .pause ? "playPause" : "track"
        case .refreshStatus: return "refresh"
        }
    }
}

// MARK: - Session

final class SonyDeviceSession {

    struct Timing {
        /// Wait for the Init reply before assuming a protocol version.
        var handshakeTimeout: TimeInterval = 2.5
        /// Wait for the first ANC reply before sending a deferred mode change.
        var layoutTimeout: TimeInterval = 1.5
        /// After this long without an answer, a queried feature counts as
        /// unsupported and its control is hidden.
        var featureProbeTimeout: TimeInterval = 4.0
        /// Announce the connection (HUD) at the latest after this long.
        var readyTimeout: TimeInterval = 2.0
        var ackTimeout: TimeInterval = 1.0
        /// Give up waiting for the result of a connect / switch request.
        var peripheralTimeout: TimeInterval = 10.0
        /// Wait this long for the headset's function list before falling
        /// back to probing every feature.
        var discoveryTimeout: TimeInterval = 1.5
        /// Pin to this Mac: don't switch back more often than this.
        var pinCooldown: TimeInterval = 5.0
        /// Stop showing "Connecting…" if the transport never reports back.
        var openTimeout: TimeInterval = 60.0
        /// Pause between the channel opening and Init. Some headsets (e.g.
        /// WH-1000XM4) ignore a frame sent the instant the channel opens,
        /// which costs a full ACK timeout. 0 = send at once.
        var settleDelay: TimeInterval = 0
        /// Re-read the battery this often while connected; this also keeps
        /// the control channel from idling. 0 = never.
        var refreshInterval: TimeInterval = 0
        /// Wait this long for a listening mode's availability before
        /// switching it on with the last known answer.
        var listeningCheckTimeout: TimeInterval = 1.5

        /// What the app uses on real hardware.
        static var live: Timing {
            var timing = Timing()
            timing.settleDelay = 0.35
            timing.refreshInterval = 60
            return timing
        }
    }

    // MARK: Outputs

    /// Called after every change to `status`.
    var onStatusChange: ((SonyDeviceStatus) -> Void)?
    /// Called once per session (one per Bluetooth connection), when the
    /// handshake is done and the battery and sound mode are known, or
    /// `readyTimeout` after the handshake. Never before the channel is open,
    /// and not again when the channel silently reopens.
    var onReady: (() -> Void)?
    /// Human-readable trace lines for diagnostics.
    var log: ((String) -> Void)?

    /// The brand-neutral view of `status` changed (`HeadsetDriver`).
    var onSnapshotChange: ((HeadsetSnapshot) -> Void)?

    private(set) var status: SonyDeviceStatus {
        didSet {
            guard status != oldValue else { return }
            onStatusChange?(status)
            if let onSnapshotChange = onSnapshotChange { onSnapshotChange(snapshot) }
        }
    }

    /// The Bluetooth name the session was created with.
    let deviceName: String

    /// ANC payload layout learned from the device (nil = not known yet).
    private(set) var ancLayout: SonyANCLayout?

    /// Protocol suggested by the SDP service the channel was opened on.
    /// Used only if the device never answers Init.
    var versionHint: SonyProtocolVersion?

    // MARK: Private state

    private weak var transport: SonyTransport?
    private let engine: SonyProtocolEngine
    private let scheduler: MDRScheduler
    private let timing: Timing

    private var isOpening = false
    private var pendingIntents: [SonyIntent] = []

    /// Battery replies settle what kind of device this is; until then we ask
    /// for every battery type.
    private var formConfirmed = false

    /// A sound-mode change waiting for the first ANC reply, because the
    /// payload layout differs between models and isn't known yet.
    private var soundModeAwaitingLayout = false
    /// Sound-mode SET commands sent but not yet ACKed. ANC state that arrives
    /// meanwhile predates the user's change and must not overwrite it.
    private var unacknowledgedSoundModeSets = 0

    private var handshakeTimer: MDRCancellable?
    private var settleTimer: MDRCancellable?
    private var refreshTimer: MDRCancellable?
    private var layoutTimer: MDRCancellable?
    private var peripheralTimer: MDRCancellable?
    /// Byte for "sound mode" in button assignments (0x00, or 0x35 on models
    /// with wind-noise reduction), learned from the headset's reply.
    private var buttonAmbientCode: UInt8 = 0x00
    /// Byte 3 of the ambient-button-cycle command, learned from the reply.
    private var ambientButtonVariant: UInt8 = 0x35
    /// Which paired-device list form the headset answered (nil = unknown).
    private var pairedListKind: PairedDeviceListKind?
    private var lastIntentWasSourceSwitch = false

    // Capability discovery (once per session: the function list doesn't change).
    private var functionsT1: [UInt8]?
    private var functionsT2: [UInt8]?
    /// v2 headsets say in their Init reply whether they have command table 2.
    private var hasTable2 = true
    private var discoveryDone = false
    private var isDiscovering = false
    private var discoveryTimer: MDRCancellable?
    private var equalizerType: UInt8?
    private var autoPowerOffWearingVariant = false
    /// Band steps that arrived before the equalizer description.
    private var pendingEqualizerSteps: [UInt8]?
    private var lastPinSwitch: Date?
    private var openWatchdog: MDRCancellable?
    private var featureProbeTimer: MDRCancellable?
    private var readyTimer: MDRCancellable?
    private var hasAnnouncedReady = false

    // Features from the function list (only asked for when listed).
    /// Functions list 0x6D but not 0x6B: the ANC layout is sub-command 0x19.
    private var prefersNoiseAdaptiveLayout = false
    private var hasNCOptimizer = false
    private var hasPlaybackController = false
    /// Audio inquired type of Background Music (03, or 09 with error codes).
    private var backgroundMusicType: UInt8?
    private var hasCinema = false
    /// Safe Listening inquired type (00…03).
    private var safeListeningType: UInt8?
    private var hasWearingStatus = false
    // Listening-mode state as the headset reports it.
    private var backgroundMusicOn: Bool?
    private var cinemaOn: Bool?
    private var listeningAvailability: [UInt8: Bool] = [:]
    /// A mode waiting for its availability answer before it's switched on.
    private var pendingListeningChange: (mode: ListeningMode, room: BGMRoomSize)?
    private var listeningCheckTimer: MDRCancellable?

    // MARK: Init

    init(deviceName: String,
         transport: SonyTransport,
         scheduler: MDRScheduler = MainQueueScheduler(),
         timing: Timing = Timing()) {
        self.deviceName = deviceName
        self.transport = transport
        self.scheduler = scheduler
        self.timing = timing
        self.engine = SonyProtocolEngine(
            configuration: .init(ackTimeout: timing.ackTimeout, maxRetransmissions: 2),
            scheduler: scheduler
        )
        var initial = SonyDeviceStatus()
        initial.form = DeviceForm.guess(fromName: deviceName)
        initial.soundControl = SoundControlSupport.forModel(named: deviceName)
        if !initial.soundControl.supportedModes.contains(initial.soundMode) {
            initial.soundMode = .off
        }
        self.status = initial

        engine.transmit = { [weak self] bytes in
            guard let self = self, let transport = self.transport else { return false }
            let ok = transport.write(bytes)
            self.trace("TX \(Self.hex(bytes))\(ok ? "" : "  (write failed)")")
            return ok
        }
        engine.onFrame = { [weak self] frame in
            self?.handle(frame)
            self?.checkReady()
        }
        engine.onFramingError = { [weak self] error in self?.trace("dropped malformed frame: \(error)") }
        engine.onCommandAcknowledged = { [weak self] payload in self?.commandFinished(payload) }
        engine.onCommandDropped = { [weak self] payload in
            self?.trace("no ACK after retries, dropped: \(Self.hex(payload))")
            self?.commandFinished(payload)
        }

    }

    deinit {
        cancelTimers()
        readyTimer?.cancel()
    }

    // MARK: Transport events

    func transportDidOpen() {
        isOpening = false
        openWatchdog?.cancel()
        status.isChannelOpen = true
        status.isConnecting = true
        engine.reset()
        unacknowledgedSoundModeSets = 0
        settleTimer?.cancel()
        settleTimer = nil
        if timing.settleDelay > 0 {
            trace("channel open; sending Init in \(Int(timing.settleDelay * 1000)) ms")
            settleTimer = scheduler.schedule(after: timing.settleDelay) { [weak self] in
                guard let self = self, self.status.isChannelOpen, !self.status.isHandshakeComplete else { return }
                self.settleTimer = nil
                self.sendInit()
            }
        } else {
            trace("channel open; sending Init")
            sendInit()
        }
    }

    private func sendInit() {
        engine.send(SonyCommand.initRequest())
        handshakeTimer?.cancel()
        handshakeTimer = scheduler.schedule(after: timing.handshakeTimeout) { [weak self] in
            guard let self = self, !self.status.isHandshakeComplete else { return }
            let version = self.status.protocolVersion ?? self.versionHint ?? .v1
            self.trace("no Init reply; assuming protocol \(version.rawValue)")
            self.completeHandshake(version: version)
        }
    }

    func transportDidFailToOpen(_ message: String) {
        isOpening = false
        openWatchdog?.cancel()
        trace("channel open failed: \(message)")
        status.isConnecting = false
        status.lastError = message
        pendingIntents.removeAll()
    }

    /// Sony closes idle control channels while audio stays connected. The
    /// next interaction reopens it; nothing the user asked for is lost.
    func transportDidClose() {
        trace("channel closed by headset")
        isOpening = false
        handshakeTimer?.cancel()
        handshakeTimer = nil
        settleTimer?.cancel()
        settleTimer = nil
        refreshTimer?.cancel()
        refreshTimer = nil
        featureProbeTimer?.cancel()
        featureProbeTimer = nil
        peripheralTimer?.cancel()
        peripheralTimer = nil
        discoveryTimer?.cancel()
        discoveryTimer = nil
        isDiscovering = false
        listeningCheckTimer?.cancel()
        listeningCheckTimer = nil
        if let pending = pendingListeningChange {
            pendingListeningChange = nil
            enqueue(.setListeningMode(pending.mode, room: pending.room))
        }
        status.isChangingConnection = false
        lastIntentWasSourceSwitch = false
        engine.reset()
        unacknowledgedSoundModeSets = 0
        if soundModeAwaitingLayout {
            soundModeAwaitingLayout = false
            layoutTimer?.cancel()
            layoutTimer = nil
            enqueue(.applySoundMode)
        }
        status.isChannelOpen = false
        status.isHandshakeComplete = false
        status.isConnecting = false
    }

    func receive(_ bytes: [UInt8]) {
        trace("RX \(Self.hex(bytes))")
        engine.receive(bytes)
    }

    // MARK: User intents

    /// Opens the control channel if it's closed. Safe to call repeatedly.
    func ensureChannelOpen() {
        guard let transport = transport, !transport.isOpen, !isOpening else { return }
        isOpening = true
        status.isConnecting = true
        openWatchdog?.cancel()
        openWatchdog = scheduler.schedule(after: timing.openTimeout) { [weak self] in
            guard let self = self, self.isOpening else { return }
            self.transportDidFailToOpen("The headset didn't open its control channel. Try Reconnect.")
        }
        transport.openChannel()
    }

    func refreshStatus() { perform(.refreshStatus) }

    func setSoundMode(_ mode: SoundMode) {
        guard status.soundControl.supportedModes.contains(mode) else {
            trace("user: sound mode \(mode.rawValue) not supported by this model; ignored")
            return
        }
        trace("user: sound mode -> \(mode.rawValue)")
        status.soundMode = mode
        perform(.applySoundMode)
    }

    /// Next supported mode, or nil if the model has no sound-mode control.
    @discardableResult
    func cycleSoundMode() -> SoundMode? {
        guard let next = status.soundMode.next(in: status.soundControl.supportedModes) else { return nil }
        setSoundMode(next)
        return next
    }

    func setAmbientLevel(_ level: Int) {
        status.ambientLevel = min(max(level, SonyCommand.ambientLevelRange.lowerBound),
                                  SonyCommand.ambientLevelRange.upperBound)
        if status.soundMode == .ambientSound { perform(.applySoundMode) }
    }

    func setFocusOnVoice(_ enabled: Bool) {
        status.focusOnVoice = enabled
        if status.soundMode == .ambientSound { perform(.applySoundMode) }
    }

    func setDSEE(_ enabled: Bool) {
        status.dseeEnabled = enabled
        perform(.setUpscaling(enabled))
    }

    func setSpeakToChat(_ enabled: Bool) {
        status.speakToChatEnabled = enabled
        perform(.setSpeakToChat(enabled))
    }

    func setEqualizer(_ preset: SonyEQPreset) {
        setEqualizerPreset(id: preset.rawValue)
    }

    /// Any preset the headset reported, including ones `SonyEQPreset` lacks.
    func setEqualizerPreset(id: UInt8) {
        if let known = SonyEQPreset(rawValue: id) { status.equalizerPreset = known }
        status.equalizerPresetID = id
        perform(.setEqualizerPreset(id))
    }

    /// Custom band levels (dB steps, −center…center) and Clear Bass.
    func setEqualizerBands(_ bands: [Int], clearBass: Int?) {
        guard let capability = status.equalizer, bands.count == capability.bandCount else { return }
        let range = capability.bandRange
        status.equalizerBands = bands.map { min(max($0, range.lowerBound), range.upperBound) }
        if capability.hasClearBass { status.clearBass = clearBass.map { min(max($0, range.lowerBound), range.upperBound) } }
        perform(.setEqualizerBands(status.equalizerBands ?? bands, clearBass: status.clearBass))
    }

    func setConnectionPriority(_ value: ConnectionPriority) {
        guard status.connectionPriority != nil else { return }
        status.connectionPriority = value
        perform(.setConnectionPriority(value))
    }

    func setSpeakToChatOptions(_ options: SpeakToChatOptions) {
        guard status.speakToChatOptions != nil else { return }
        status.speakToChatOptions = options
        perform(.setSpeakToChatOptions(options))
    }

    // MARK: Adaptive sound (noise-adaptive headsets)

    /// Ambient Sound, with or without automatic ambient sound (the
    /// "Adaptive" pill). On headsets without it this is plain Ambient Sound.
    func selectAmbientSound(adaptive: Bool) {
        guard status.soundControl.supportedModes.contains(.ambientSound) else { return }
        trace("user: ambient sound, adaptive \(adaptive)")
        status.soundMode = .ambientSound
        if status.adaptiveAmbient != nil { status.adaptiveAmbient = adaptive }
        perform(.applySoundMode)
    }

    func setAdaptiveSensitivity(_ sensitivity: AdaptiveSensitivity) {
        guard status.adaptiveSensitivity != nil else { return }
        status.adaptiveSensitivity = sensitivity
        perform(.applySoundMode)
    }

    // MARK: NC Optimizer (v1)

    func startNCOptimizer() {
        guard var optimizer = status.ncOptimizer, !optimizer.phase.isRunning else { return }
        trace("user: start NC Optimizer")
        optimizer.phase = .measuringWearing
        status.ncOptimizer = optimizer
        perform(.ncOptimizer(start: true))
    }

    func cancelNCOptimizer() {
        guard var optimizer = status.ncOptimizer, optimizer.phase.isRunning else { return }
        trace("user: cancel NC Optimizer")
        optimizer.phase = .idle
        status.ncOptimizer = optimizer
        perform(.ncOptimizer(start: false))
    }

    // MARK: Listening mode (v2)

    func setListeningMode(_ mode: ListeningMode) {
        guard let modes = status.listeningModes, modes.contains(mode) else { return }
        trace("user: listening mode -> \(mode.rawValue)")
        status.listeningModeError = nil
        status.listeningMode = mode
        perform(.setListeningMode(mode, room: status.backgroundMusicRoom ?? .small))
    }

    func setBackgroundMusicRoom(_ room: BGMRoomSize) {
        guard status.listeningModes?.contains(.backgroundMusic) == true else { return }
        status.backgroundMusicRoom = room
        guard status.listeningMode == .backgroundMusic else { return }
        status.listeningModeError = nil
        perform(.setListeningMode(.backgroundMusic, room: room))
    }

    // MARK: Playback

    func setVolume(_ volume: Int) {
        guard status.volume != nil else { return }
        let range = SonyCommand.playbackVolumeRange
        status.volume = min(max(volume, range.lowerBound), range.upperBound)
        perform(.setVolume(status.volume ?? volume))
    }

    /// Play / pause / next / previous on the device that is playing.
    func sendPlaybackControl(_ control: PlaybackControl) {
        guard status.playbackState != nil else { return }
        trace("user: playback \(control)")
        switch control {
        case .play: status.playbackState = .playing
        case .pause: status.playbackState = .paused
        case .nextTrack, .previousTrack: break
        }
        perform(.playbackControl(control))
    }

    /// Re-reads what changes while listening (sound pressure, playback,
    /// volume). Only while the channel is open; doesn't reopen it.
    func refreshLiveReadings() {
        guard status.isHandshakeComplete, transport?.isOpen == true,
              let version = status.protocolVersion else { return }
        sendLiveQueries(version: version)
    }

    // MARK: Scenes

    /// Applies every setting of `scene` this headset has (see
    /// `SoundScene.settingsToApply(for:)`) and leaves the rest alone. The
    /// sound mode, ambient level and Focus on Voice go out as one ANC
    /// command, the equalizer preset and its band levels as one intent.
    /// While the channel is closed the changes wait in the queue like any
    /// other and are sent after the next handshake.
    func apply(_ scene: SoundScene) {
        let settings = scene.settingsToApply(for: status)
        if let missing = scene.unavailableSummary(for: status) {
            trace("scene \"\(scene.name)\": this headset has no \(missing); skipped")
        }
        guard !settings.isEmpty else { return }
        trace("user: scene \"\(scene.name)\" (\(scene.summary))")

        var updated = status
        var appliesSoundMode = false
        var preset: UInt8?
        var bands: (levels: [Int], clearBass: Int?)?
        var upscaling: Bool?
        var speakToChat: Bool?
        for setting in settings {
            switch setting {
            case .soundMode(let mode):
                updated.soundMode = mode
                appliesSoundMode = true
            // Like setAmbientLevel(_:): these only go out in Ambient Sound.
            case .ambientLevel(let level):
                updated.ambientLevel = level
                if updated.soundMode == .ambientSound { appliesSoundMode = true }
            case .focusOnVoice(let enabled):
                updated.focusOnVoice = enabled
                if updated.soundMode == .ambientSound { appliesSoundMode = true }
            case .equalizerPreset(let id):
                preset = id
                updated.equalizerPresetID = id
                if let known = SonyEQPreset(rawValue: id) { updated.equalizerPreset = known }
            case let .equalizerBands(levels, clearBass):
                bands = (levels, clearBass)
                updated.equalizerBands = levels
                if clearBass != nil { updated.clearBass = clearBass }
            case .dsee(let enabled):
                upscaling = enabled
                updated.dseeEnabled = enabled
            case .speakToChat(let enabled):
                speakToChat = enabled
                updated.speakToChatEnabled = enabled
            }
        }
        status = updated

        if appliesSoundMode { perform(.applySoundMode) }
        if let preset = preset {
            if let bands = bands {
                perform(.setEqualizerPresetAndBands(preset, bands: bands.levels, clearBass: bands.clearBass))
            } else {
                perform(.setEqualizerPreset(preset))
            }
        }
        if let enabled = upscaling { perform(.setUpscaling(enabled)) }
        if let enabled = speakToChat { perform(.setSpeakToChat(enabled)) }
    }

    // MARK: Device settings

    func setAutoPowerOff(_ id: UInt8) {
        guard status.autoPowerOff != nil else { return }
        status.autoPowerOff = id
        perform(.setAutoPowerOff(id))
    }

    func setAutoPause(_ enabled: Bool) {
        guard status.autoPause != nil else { return }
        status.autoPause = enabled
        perform(.setAutoPause(enabled))
    }

    func setVoiceGuidance(_ enabled: Bool) {
        guard status.voiceGuidance != nil else { return }
        status.voiceGuidance = enabled
        perform(.setVoiceGuidance(enabled))
    }

    func setVoiceGuidanceVolume(_ value: Int) {
        guard status.voiceGuidanceVolume != nil else { return }
        let range = SonyCommand.voiceGuidanceVolumeRange
        status.voiceGuidanceVolume = min(max(value, range.lowerBound), range.upperBound)
        perform(.setVoiceGuidanceVolume(status.voiceGuidanceVolume ?? value))
    }

    func setGeneralSetting(slot: UInt8, value: Bool) {
        guard let index = status.generalSettings.firstIndex(where: { $0.slot == slot }),
              status.generalSettings[index].isBoolean else { return }
        status.generalSettings[index].value = value
        perform(.setGeneralSetting(slot: slot, value: value))
    }

    /// Makes the headset discoverable so a new phone or computer can pair.
    func setPairingMode(_ enabled: Bool) {
        guard status.pairingMode != nil else { return }
        status.pairingMode = enabled
        perform(.setPairingMode(enabled))
    }

    /// Turns the headset off.
    func powerOff() {
        guard status.canPowerOff else { return }
        trace("user: power off")
        perform(.powerOff)
    }

    /// Pin to this Mac: when another device takes over audio, switch back.
    var pinPlaybackToLocalDevice = false {
        didSet { if pinPlaybackToLocalDevice { enforcePin() } }
    }

    // MARK: Button controls

    func setButtonFunctions(_ assignment: ButtonAssignment) {
        guard status.buttonFunctions != nil else { return }
        trace("user: buttons L=\(assignment.left.rawValue) R=\(assignment.right.rawValue)")
        status.buttonFunctions = assignment
        perform(.setButtonFunctions(assignment))
    }

    func setAmbientButtonCycle(_ cycle: AmbientButtonCycle) {
        guard status.ambientButtonCycle != nil else { return }
        status.ambientButtonCycle = cycle
        perform(.setAmbientButtonCycle(cycle))
    }

    func setTouchSensor(_ enabled: Bool) {
        guard status.touchSensorEnabled != nil else { return }
        status.touchSensorEnabled = enabled
        perform(.setTouchSensor(enabled))
    }

    // MARK: Multipoint

    /// This Mac's Bluetooth address, to mark it in the paired-device list.
    var localAddress: String?

    func isLocalDevice(_ device: PairedDevice) -> Bool {
        guard let local = localAddress else { return false }
        return PairedDevice.normalizedAddress(local) == PairedDevice.normalizedAddress(device.address)
    }

    func connectPairedDevice(_ address: String) { peripheral(.connect, address) }
    func disconnectPairedDevice(_ address: String) { peripheral(.disconnect, address) }
    func forgetPairedDevice(_ address: String) { peripheral(.unpair, address) }

    func switchPlaybackSource(to address: String) {
        guard status.pairedDevices != nil else { return }
        trace("user: play audio from \(address)")
        status.connectionError = nil
        status.isChangingConnection = true
        perform(.switchPlaybackSource(address: address))
    }

    private func peripheral(_ action: PeripheralAction, _ address: String) {
        guard status.pairedDevices != nil else { return }
        trace("user: \(action) \(address)")
        status.connectionError = nil
        status.isChangingConnection = true
        perform(.peripheral(action, address: address))
    }

    var diagnosticsSummary: String {
        "Protocol: \(status.protocolVersion?.rawValue ?? "unknown")"
            + "  ANC layout: \(ancLayout.map { "\($0)" } ?? "unknown")"
            + "  form: \(status.form)\(formConfirmed ? "" : " (guessed)")"
            + "  sound control: \(status.soundControl)"
            + "\nChannel open: \(status.isChannelOpen)  handshake: \(status.isHandshakeComplete)"
            + "  queued intents: \(pendingIntents.map { $0.coalescingKey })"
            + "\nModel: \(status.modelName ?? "?")  firmware: \(status.firmwareVersion ?? "?")"
            + "  codec: \(status.codec?.title ?? "?")  table2: \(hasTable2)"
            + "\nFunctions: \(status.supportedFunctions.map { Self.hex($0) } ?? "not listed")"
            + "  EQ type: \(equalizerType.map { String(format: "%02X", $0) } ?? "-")"
            + "\nExtras: adaptive \(prefersNoiseAdaptiveLayout)  optimizer \(hasNCOptimizer)"
            + "  playback \(hasPlaybackController)"
            + "  listening \(listeningModeTypes.map { String(format: "%02X", $0) })"
            + "  safe listening \(safeListeningType.map { String(format: "%02X", $0) } ?? "-")"
            + "  wearing \(hasWearingStatus)"
    }

    // MARK: Dispatch

    private func perform(_ intent: SonyIntent) {
        if status.isHandshakeComplete, transport?.isOpen == true, let version = status.protocolVersion {
            send(intent, version: version)
        } else {
            enqueue(intent)
            ensureChannelOpen()
        }
    }

    private func enqueue(_ intent: SonyIntent) {
        pendingIntents.removeAll { $0.coalescingKey == intent.coalescingKey }
        pendingIntents.append(intent)
    }

    private func send(_ intent: SonyIntent, version: SonyProtocolVersion) {
        switch intent {
        case .applySoundMode:
            guard let layout = ancLayout else {
                deferSoundModeUntilLayoutKnown()
                return
            }
            unacknowledgedSoundModeSets += 1
            engine.send(SonyCommand.setSoundMode(status.soundMode,
                                                 focusOnVoice: status.focusOnVoice,
                                                 ambientLevel: status.ambientLevel,
                                                 layout: layout,
                                                 adaptive: status.adaptiveAmbient ?? false,
                                                 adaptiveSensitivity: status.adaptiveSensitivity ?? .standard))
        case .setUpscaling(let enabled):
            engine.send(SonyCommand.setUpscaling(enabled, version: version))
        case .setSpeakToChat(let enabled):
            engine.send(SonyCommand.setSpeakToChat(enabled, version: version))
        case .setEqualizerPreset(let id):
            let type = equalizerType ?? SonyCommand.defaultEqualizerType(version: version)
            engine.send(SonyCommand.setEqualizerPreset(id: id, type: type))
        case let .setEqualizerBands(bands, clearBass):
            guard let capability = status.equalizer else { return }
            engine.send(SonyCommand.setEqualizerBands(bands, clearBass: clearBass, capability: capability,
                                                      presetID: status.equalizerPresetID ?? SonyEQPreset.manual.rawValue,
                                                      version: version))
        case let .setEqualizerPresetAndBands(id, bands, clearBass):
            // v1 writes band levels to its editable preset without selecting
            // it, so the preset always goes first.
            let type = equalizerType ?? SonyCommand.defaultEqualizerType(version: version)
            engine.send(SonyCommand.setEqualizerPreset(id: id, type: type))
            guard let capability = status.equalizer, bands.count == capability.bandCount else { return }
            engine.send(SonyCommand.setEqualizerBands(bands, clearBass: clearBass, capability: capability,
                                                      presetID: id, version: version))
        case .setConnectionPriority(let value):
            engine.send(SonyCommand.setConnectionPriority(value, version: version))
        case .setSpeakToChatOptions(let options):
            engine.send(SonyCommand.setSpeakToChatOptions(options, version: version))
        case .setAutoPowerOff(let id):
            engine.send(SonyCommand.setAutoPowerOff(id, version: version, wearingVariant: autoPowerOffWearingVariant))
        case .setAutoPause(let enabled):
            engine.send(SonyCommand.setAutoPause(enabled, version: version))
        case .setVoiceGuidance(let enabled):
            engine.send(SonyCommand.setVoiceGuidance(enabled, version: version), type: .command2)
        case .setVoiceGuidanceVolume(let value):
            engine.send(SonyCommand.setVoiceGuidanceVolume(value), type: .command2)
        case let .setGeneralSetting(slot, value):
            engine.send(SonyCommand.setGeneralSetting(slot: slot, value: value, version: version))
        case .setPairingMode(let enabled):
            guard let kind = pairedListKind else { return }
            engine.send(SonyCommand.setPairingMode(enabled, kind: kind), type: .command2)
        case .powerOff:
            engine.send(SonyCommand.powerOff(version: version))
        case .setButtonFunctions(let assignment):
            engine.send(SonyCommand.setButtonFunctions(assignment, ambientCode: buttonAmbientCode,
                                                       version: version))
        case .setAmbientButtonCycle(let cycle):
            engine.send(SonyCommand.setAmbientButtonCycle(cycle, variant: ambientButtonVariant))
        case .setTouchSensor(let enabled):
            engine.send(SonyCommand.setTouchSensor(enabled))
        case let .peripheral(action, address):
            guard let payload = SonyCommand.peripheralAction(action, address: address,
                                                             kind: pairedListKind ?? .classic) else {
                status.isChangingConnection = false
                return
            }
            engine.send(payload, type: .command2)
            schedulePeripheralTimeout()
        case .switchPlaybackSource(let address):
            guard let payload = SonyCommand.switchPlaybackSource(to: address) else {
                status.isChangingConnection = false
                return
            }
            lastIntentWasSourceSwitch = true
            engine.send(payload, type: .command2)
            schedulePeripheralTimeout()
        case .ncOptimizer(let start):
            guard version == .v1 else { return }
            engine.send(SonyCommand.setNCOptimizer(start: start))
        case let .setListeningMode(mode, room):
            beginListeningChange(to: mode, room: room)
        case .setVolume(let volume):
            engine.send(SonyCommand.setVolume(volume, version: version))
        case .playbackControl(let control):
            engine.send(SonyCommand.playbackControl(control))
        case .refreshStatus:
            sendStatusQueries(version: version)
        }
    }

    private func deferSoundModeUntilLayoutKnown() {
        guard !soundModeAwaitingLayout else { return }
        trace("deferring sound mode until the ANC layout is known")
        soundModeAwaitingLayout = true
        layoutTimer?.cancel()
        layoutTimer = scheduler.schedule(after: timing.layoutTimeout) { [weak self] in
            guard let self = self, self.soundModeAwaitingLayout,
                  let version = self.status.protocolVersion else { return }
            self.soundModeAwaitingLayout = false
            self.ancLayout = .defaultLayout(for: version, soundControl: self.status.soundControl,
                                            noiseAdaptive: self.prefersNoiseAdaptiveLayout)
            self.trace("no ANC reply; using default layout \(self.ancLayout.map { "\($0)" } ?? "")")
            self.send(.applySoundMode, version: version)
        }
    }

    private func commandFinished(_ payload: [UInt8]) {
        if payload.first == MDRPayload.ancSet, unacknowledgedSoundModeSets > 0 {
            unacknowledgedSoundModeSets -= 1
        }
    }

    // MARK: Handshake & status

    private func completeHandshake(version: SonyProtocolVersion) {
        handshakeTimer?.cancel()
        handshakeTimer = nil
        if status.protocolVersion != nil && status.protocolVersion != version { ancLayout = nil }
        trace("handshake complete: protocol \(version.rawValue), queued \(pendingIntents.map { $0.coalescingKey })")
        status.protocolVersion = version
        status.isHandshakeComplete = true
        status.isConnecting = false
        status.lastError = nil
        if !hasAnnouncedReady, readyTimer == nil {
            // Announce at the latest this long after the handshake, even if
            // the battery or sound mode never arrives.
            readyTimer = scheduler.schedule(after: timing.readyTimeout) { [weak self] in
                guard let self = self, self.status.isHandshakeComplete, self.status.isChannelOpen else { return }
                self.announceReady()
            }
        }

        guard discoveryDone else {
            startDiscovery(version: version)
            return
        }
        finishHandshake(version: version)
    }

    // MARK: Capability discovery

    private func startDiscovery(version: SonyProtocolVersion) {
        guard !isDiscovering else { return }
        isDiscovering = true
        trace("asking for the headset's function list")
        engine.send(SonyCommand.supportFunctionsRequest())
        if version == .v2, hasTable2 {
            engine.send(SonyCommand.supportFunctionsRequest(), type: .command2)
        }
        engine.send(SonyCommand.deviceInfoRequest(0x01))
        engine.send(SonyCommand.deviceInfoRequest(0x02))
        discoveryTimer?.cancel()
        discoveryTimer = scheduler.schedule(after: timing.discoveryTimeout) { [weak self] in
            guard let self = self, self.isDiscovering else { return }
            self.trace("function list incomplete; probing features instead")
            self.finishDiscovery()
        }
    }

    private func discoveryReplyArrived() {
        guard isDiscovering, functionsT1 != nil else { return }
        let needsTable2 = status.protocolVersion == .v2 && hasTable2
        if !needsTable2 || functionsT2 != nil { finishDiscovery() }
    }

    private func finishDiscovery() {
        discoveryTimer?.cancel()
        discoveryTimer = nil
        isDiscovering = false
        discoveryDone = true
        guard let version = status.protocolVersion, status.isHandshakeComplete else { return }
        finishHandshake(version: version)
    }

    /// Settles what the headset has from its function lists.
    private func applyFunctionLists(version: SonyProtocolVersion) {
        guard let list = functionsT1 else { return }
        status.supportedFunctions = list + (functionsT2 ?? [])
        let v1 = version == .v1

        // Sound-mode control.
        if v1 {
            if !list.contains(where: { (0x61...0x63).contains($0) }) { setSoundControl(.none) }
        } else if !list.contains(where: { SonyFunction.V2.soundControl.contains($0) }) {
            setSoundControl(.none)
        } else if list.contains(SonyFunction.V2.ambientLevelOnly),
                  !list.contains(where: { SonyFunction.V2.ncAndAmbient.contains($0) }) {
            // The exact sub-command (0x22 or 0x21) comes from the ANC reply.
            setSoundControl(.ambientOnly)
            if ancLayout?.isAmbientOnly == false { ancLayout = nil }
        }

        // Earbuds or headphones.
        let lrBattery = v1 ? [SonyFunction.V1.leftRightBattery]
                           : [SonyFunction.V2.leftRightBattery, SonyFunction.V2.leftRightBatteryThreshold]
        if list.contains(where: lrBattery.contains) { confirmEarbuds() }

        // Features the headset doesn't list are hidden right away.
        if !list.contains(SonyFunction.V1.upscaling) { status.supportsDSEE = false }
        if !list.contains(v1 ? SonyFunction.V1.speakToChat : SonyFunction.V2.speakToChat) {
            status.supportsSpeakToChat = false
        }
        if v1 {
            if list.contains(SonyFunction.V1.presetEQ) { equalizerType = 0x01 }
            else if list.contains(SonyFunction.V1.presetEQFixed) { equalizerType = 0x03 }
        } else {
            equalizerType = SonyFunction.V2.presetEQ.first { list.contains($0.function) }?.type
        }
        if equalizerType == nil { status.supportsEqualizer = false }
        autoPowerOffWearingVariant = !v1 && !list.contains(SonyFunction.V2.autoPowerOff)
            && list.contains(SonyFunction.V2.autoPowerOffWearing)
        status.canPowerOff = list.contains(v1 ? SonyFunction.V1.powerOff : SonyFunction.V2.powerOff)

        // Multipoint list form.
        if v1 {
            if list.contains(SonyFunction.V1.pairingManagement) { pairedListKind = .classicV1 }
        } else if let t2 = functionsT2 {
            if t2.contains(where: SonyFunction.V2.pairingWithClassOfDevice.contains) { pairedListKind = .withClassOfDevice }
            else if t2.contains(SonyFunction.V2.pairingClassic) { pairedListKind = .classic }
        }
        applyExtraFunctions(list, version: version)
        trace("functions: \(Self.hex(list))\(functionsT2.map { " | T2 " + Self.hex($0) } ?? "")")
    }

    /// Adaptive sound, NC Optimizer, listening modes, playback, safe listening
    /// and wearing status: asked for only when the headset lists them.
    private func applyExtraFunctions(_ list: [UInt8], version: SonyProtocolVersion) {
        switch version {
        case .v1:
            hasNCOptimizer = list.contains(SonyFunction.V1.ncOptimizer)
            hasPlaybackController = list.contains(SonyFunction.V1.playbackController)
        case .v2:
            prefersNoiseAdaptiveLayout = list.contains(SonyFunction.V2.ncAmbientNoiseAdaptation)
                && !list.contains(SonyFunction.V2.ncDualAmbientLevel)
            hasPlaybackController = list.contains(where: SonyFunction.V2.playbackController.contains)
            if list.contains(SonyFunction.V2.listeningOption) {
                if list.contains(SonyFunction.V2.backgroundMusicWithErrorCode) {
                    backgroundMusicType = MDRPayload.backgroundMusicWithErrorCodeType
                } else if list.contains(SonyFunction.V2.backgroundMusic) {
                    backgroundMusicType = MDRPayload.backgroundMusicType
                }
                hasCinema = list.contains(SonyFunction.V2.upmixCinema)
            }
            if let t2 = functionsT2, hasTable2 {
                safeListeningType = SonyFunction.V2.safeListening.first(where: t2.contains).map { $0 - 0x50 }
                hasWearingStatus = t2.contains(SonyFunction.V2.wearingStatusChecker)
                    || list.contains(SonyFunction.V2.wearingStatusDetector)
                    || list.contains(SonyFunction.V2.autoPause)
            }
        }
        if hasNCOptimizer, status.ncOptimizer == nil { status.ncOptimizer = NCOptimizerState() }
        var modes: [ListeningMode] = []
        if backgroundMusicType != nil { modes.append(.backgroundMusic) }
        if hasCinema { modes.append(.cinema) }
        if !modes.isEmpty, status.listeningModes == nil { status.listeningModes = [.standard] + modes }
    }

    private func setSoundControl(_ support: SoundControlSupport) {
        guard status.soundControl != support else { return }
        trace("sound control from function list: \(support)")
        status.soundControl = support
        if !support.supportedModes.contains(status.soundMode) { status.soundMode = .off }
    }

    /// nil = function list unknown (probe); otherwise whether it lists any of `codes`.
    private func lists(_ codes: UInt8...) -> Bool {
        guard let list = functionsT1 else { return true }
        return codes.contains(where: list.contains)
    }

    private func listsTable2(_ codes: [UInt8]) -> Bool {
        switch status.protocolVersion {
        case .v2?:
            guard hasTable2 else { return false }
            guard let t2 = functionsT2 else { return functionsT1 == nil }
            return codes.contains(where: t2.contains)
        default:
            return true
        }
    }

    private func finishHandshake(version: SonyProtocolVersion) {
        let queued = pendingIntents
        pendingIntents.removeAll()
        // Status first so the UI fills in, then the user's queued changes.
        let hasRefresh = queued.contains { $0.coalescingKey == SonyIntent.refreshStatus.coalescingKey }
        if !hasRefresh { sendStatusQueries(version: version) }
        for intent in queued { send(intent, version: version) }
        scheduleRefresh()
    }

    /// Keeps the battery fresh and the control channel busy enough that the
    /// headset doesn't drop it while idle.
    private func scheduleRefresh() {
        refreshTimer?.cancel()
        refreshTimer = nil
        guard timing.refreshInterval > 0 else { return }
        refreshTimer = scheduler.schedule(after: timing.refreshInterval) { [weak self] in
            guard let self = self, self.status.isHandshakeComplete, self.transport?.isOpen == true,
                  let version = self.status.protocolVersion else { return }
            self.sendBatteryQueries(version: version)
            self.sendLiveQueries(version: version)
            self.scheduleRefresh()
        }
    }

    private func sendStatusQueries(version: SonyProtocolVersion) {
        let v1 = version == .v1
        sendBatteryQueries(version: version)

        // ANC.
        if status.soundControl != .none { sendSoundModeQueries(version: version) }

        // Sound settings.
        if lists(SonyFunction.V1.upscaling) { engine.send(SonyCommand.upscalingRequest(version: version)) }
        if lists(v1 ? SonyFunction.V1.speakToChat : SonyFunction.V2.speakToChat) {
            engine.send(SonyCommand.speakToChatRequest(version: version))
            engine.send(SonyCommand.speakToChatOptionsRequest(version: version))
        }
        if functionsT1 == nil || equalizerType != nil {
            let type = equalizerType ?? SonyCommand.defaultEqualizerType(version: version)
            if status.equalizer == nil { engine.send(SonyCommand.equalizerCapabilityRequest(type: type)) }
            engine.send(SonyCommand.equalizerRequest(type: type))
        }
        if lists(SonyFunction.V1.connectionMode) {
            engine.send(SonyCommand.connectionPriorityRequest(version: version))
        }

        // Device settings.
        if v1 ? lists(SonyFunction.V1.autoPowerOff) : lists(SonyFunction.V2.autoPowerOff, SonyFunction.V2.autoPowerOffWearing) {
            if v1, status.autoPowerOffOptions.isEmpty { engine.send(SonyCommand.autoPowerOffOptionsRequest()) }
            engine.send(SonyCommand.autoPowerOffRequest(version: version, wearingVariant: autoPowerOffWearingVariant))
        }
        if lists(v1 ? SonyFunction.V1.controlByWearing : SonyFunction.V2.autoPause) {
            engine.send(SonyCommand.autoPauseRequest(version: version))
        }
        if let list = functionsT1 {
            // Only ask for described switches the headset lists.
            let slots = (v1 ? SonyFunction.V1.generalSettings : SonyFunction.V2.generalSettings).filter(list.contains)
            for slot in slots where !(v1 && slot == 0xD2) {
                if !status.generalSettings.contains(where: { $0.slot == slot }) {
                    engine.send(SonyCommand.generalSettingInfoRequest(slot: slot))
                }
                engine.send(SonyCommand.generalSettingRequest(slot: slot))
            }
        }
        if lists(v1 ? SonyFunction.V1.codecIndicator : SonyFunction.V2.codecIndicator), functionsT1 != nil {
            engine.send(SonyCommand.codecRequest(version: version))
        }

        // Button controls. Headsets ignore queries for what they lack.
        if (!formConfirmed || status.form == .earbuds || status.buttonFunctions != nil),
           lists(v1 ? SonyFunction.V1.assignable : SonyFunction.V2.assignable) {
            engine.send(SonyCommand.buttonFunctionsRequest(version: version))
        }
        switch version {
        case .v1:
            if lists(0xD2) { engine.send(SonyCommand.touchSensorRequest()) }
        case .v2:
            if status.soundControl == .noiseCancellingAndAmbient {
                engine.send(SonyCommand.ambientButtonCycleRequest())
            }
        }

        // Command table 2: voice guidance, multipoint.
        if v1 ? lists(SonyFunction.V1.voiceGuidance) : listsTable2(SonyFunction.V2.voiceGuidance) {
            engine.send(SonyCommand.voiceGuidanceRequest(version: version), type: .command2)
        }
        if !v1, functionsT2 != nil, listsTable2(SonyFunction.V2.voiceGuidanceVolume) {
            engine.send(SonyCommand.voiceGuidanceVolumeRequest(), type: .command2)
        }
        if let kind = pairedListKind {
            engine.send(SonyCommand.pairedDevicesRequest(kind), type: .command2)
            if status.pairingMode == nil { engine.send(SonyCommand.pairingModeRequest(kind: kind), type: .command2) }
        } else if functionsT1 == nil {
            if v1 {
                engine.send(SonyCommand.pairedDevicesRequest(.classicV1), type: .command2)
            } else {
                engine.send(SonyCommand.pairedDevicesRequest(.withClassOfDevice), type: .command2)
                engine.send(SonyCommand.pairedDevicesRequest(.classic), type: .command2)
            }
        }

        // Adaptive sound is part of the ANC queries above; the rest here.
        if hasNCOptimizer {
            engine.send(SonyCommand.ncOptimizerStatusRequest())
            engine.send(SonyCommand.ncOptimizerResultRequest())
        }
        for type in listeningModeTypes {
            engine.send(SonyCommand.listeningModeRequest(type: type))
            engine.send(SonyCommand.listeningModeStatusRequest(type: type))
        }
        if hasWearingStatus { engine.send(SonyCommand.wearingStatusRequest(), type: .command2) }
        sendLiveQueries(version: version)
        scheduleFeatureProbeTimeout()
    }

    private var listeningModeTypes: [UInt8] {
        (backgroundMusicType.map { [$0] } ?? []) + (hasCinema ? [MDRPayload.cinemaType] : [])
    }

    private func sendLiveQueries(version: SonyProtocolVersion) {
        if hasPlaybackController {
            engine.send(SonyCommand.playbackStatusRequest())
            engine.send(SonyCommand.volumeRequest(version: version))
        }
        if let type = safeListeningType {
            engine.send(SonyCommand.soundPressureRequest(type: type), type: .command2)
        }
    }

    private func sendBatteryQueries(version: SonyProtocolVersion) {
        if let list = functionsT1 {
            // Exactly what the headset lists.
            var types: [UInt8] = []
            if version == .v1 {
                if list.contains(SonyFunction.V1.battery) { types.append(0x00) }
                if list.contains(SonyFunction.V1.leftRightBattery) { types.append(0x01) }
                if list.contains(SonyFunction.V1.caseBattery) { types.append(0x02) }
            } else {
                if list.contains(SonyFunction.V2.battery) { types.append(0x00) }
                else if list.contains(SonyFunction.V2.batteryThreshold) { types.append(0x08) }
                if list.contains(SonyFunction.V2.leftRightBattery) { types.append(0x01) }
                else if list.contains(SonyFunction.V2.leftRightBatteryThreshold) { types.append(0x09) }
                if list.contains(SonyFunction.V2.caseBattery) { types.append(0x02) }
                else if list.contains(SonyFunction.V2.caseBatteryThreshold) { types.append(0x0A) }
            }
            if !types.isEmpty {
                for type in types { engine.send(SonyCommand.batteryRequest(type: type, version: version)) }
                return
            }
        }
        // Ask only for what this device has once we know; until then ask for
        // all types (unsupported ones are simply not answered).
        if !formConfirmed || status.form == .overEar {
            engine.send(SonyCommand.batteryRequest(.single, version: version))
        }
        if !formConfirmed || status.form == .earbuds {
            engine.send(SonyCommand.batteryRequest(.dual, version: version))
            if version == .v2 {
                // Budget earbuds (WF-C500/C510/C700N) answer only the
                // alternate L/R code; flagship ones only the usual one.
                engine.send(SonyCommand.batteryRequest(.dualAlternate, version: version))
            }
            engine.send(SonyCommand.batteryRequest(.chargingCase, version: version))
        }
    }

    private func sendSoundModeQueries(version: SonyProtocolVersion) {
        switch version {
        case .v1:
            engine.send(SonyCommand.soundModeRequest(layout: ancLayout ?? .defaultLayout(for: .v1)))
        case .v2:
            if let layout = ancLayout {
                engine.send(SonyCommand.soundModeRequest(layout: layout))
            } else if prefersNoiseAdaptiveLayout, status.soundControl == .noiseCancellingAndAmbient {
                // XM6-class headsets answer only the 0x19 sub-command.
                engine.send(SonyCommand.soundModeRequest(layout: .v2NoiseAdaptive))
            } else {
                // v2 models use one of several ANC sub-commands: 0x15/0x17 with
                // noise cancelling, 0x22/0x21 for ambient-only models. Ask with
                // all of them (most likely first); the reply tells us which one
                // this headset speaks. Headsets ignore sub-commands they lack.
                let nc: [SonyANCLayout] = [.v2(subcode: 0x15, hasWindByte: false),
                                           .v2(subcode: 0x17, hasWindByte: false)]
                let ambient: [SonyANCLayout] = [.v2AmbientOnly(subcode: SonyANCLayout.ambientSeamlessSubcode),
                                                .v2AmbientOnly(subcode: SonyANCLayout.ambientOnOffSubcode)]
                let order = status.soundControl == .noiseCancellingAndAmbient ? nc + ambient : ambient + nc
                for layout in order { engine.send(SonyCommand.soundModeRequest(layout: layout)) }
            }
        }
    }

    /// Features that never answered their query are treated as missing, so
    /// the UI hides them instead of showing switches that do nothing.
    private func scheduleFeatureProbeTimeout() {
        featureProbeTimer?.cancel()
        featureProbeTimer = scheduler.schedule(after: timing.featureProbeTimeout) { [weak self] in
            guard let self = self, self.status.isHandshakeComplete else { return }
            var updated = self.status
            if updated.supportsDSEE == nil { updated.supportsDSEE = false }
            if updated.supportsSpeakToChat == nil { updated.supportsSpeakToChat = false }
            if updated.supportsEqualizer == nil { updated.supportsEqualizer = false }
            if updated != self.status {
                self.trace("features without a reply: DSEE \(updated.supportsDSEE == false), "
                           + "Speak-to-Chat \(updated.supportsSpeakToChat == false), EQ \(updated.supportsEqualizer == false)")
                self.status = updated
            }
        }
    }

    /// The connection HUD waits for a complete picture: handshake done, a
    /// battery reading, and the sound mode (on models that have one).
    private func checkReady() {
        guard !hasAnnouncedReady, status.isHandshakeComplete, status.isChannelOpen else { return }
        let hasBattery = status.battery != nil || status.leftBattery != nil
            || status.rightBattery != nil || status.caseBattery != nil
        let modeKnown = status.soundControl == .none || ancLayout != nil
        if hasBattery && modeKnown { announceReady() }
    }

    private func announceReady() {
        guard !hasAnnouncedReady else { return }
        hasAnnouncedReady = true
        readyTimer?.cancel()
        readyTimer = nil
        onReady?()
    }

    // MARK: Incoming

    private func handle(_ frame: MDRFrame) {
        if frame.dataType == MDRDataType.command1.rawValue, frame.payload.count == 8,
           frame.payload.first == MDRPayload.initReply {
            // v2 Init reply: byte 7 == 00 means the headset has command table 2.
            hasTable2 = frame.payload[7] == 0x00
        }
        guard let event = SonyPayloadDecoder.decode(frame.payload, version: status.protocolVersion,
                                                    dataType: frame.dataType) else {
            trace("   not decoded: \(Self.hex(frame.payload))")
            return
        }
        trace("   decoded \(event)")

        switch event {
        case .protocolInfo(let version):
            if !status.isHandshakeComplete { completeHandshake(version: version) }

        case let .battery(kind, level, charging, rightLevel, rightCharging):
            applyBattery(kind: kind, level: level, charging: charging,
                         rightLevel: rightLevel, rightCharging: rightCharging)

        case let .soundMode(mode, focusOnVoice, level, layout):
            applySoundModeReport(mode, focusOnVoice: focusOnVoice, level: level, layout: layout)

        case let .noiseAdaptiveSoundMode(mode, focusOnVoice, level, adaptive, sensitivity):
            // First report: show the headset's setting (and send it back
            // unchanged if a mode change was waiting for the layout).
            if status.adaptiveAmbient == nil { status.adaptiveAmbient = adaptive }
            if status.adaptiveSensitivity == nil { status.adaptiveSensitivity = sensitivity }
            if applySoundModeReport(mode, focusOnVoice: focusOnVoice, level: level, layout: .v2NoiseAdaptive) {
                status.adaptiveAmbient = adaptive
                status.adaptiveSensitivity = sensitivity
            }

        case .ncOptimizerPhase(let phase):
            guard hasNCOptimizer else { return }
            var optimizer = status.ncOptimizer ?? NCOptimizerState()
            let wasRunning = optimizer.phase.isRunning
            optimizer.phase = phase
            status.ncOptimizer = optimizer
            if wasRunning, !phase.isRunning, status.protocolVersion == .v1 {
                engine.send(SonyCommand.ncOptimizerResultRequest())
            }

        case let .ncOptimizerResult(personalMeasured, pressure):
            guard hasNCOptimizer else { return }
            var optimizer = status.ncOptimizer ?? NCOptimizerState()
            optimizer.personalMeasured = personalMeasured
            optimizer.pressure = pressure
            status.ncOptimizer = optimizer

        case .playbackState(let state):
            guard hasPlaybackController else { return }
            status.playbackState = state

        case .volume(let volume):
            guard hasPlaybackController else { return }
            let range = SonyCommand.playbackVolumeRange
            status.volume = min(max(volume, range.lowerBound), range.upperBound)

        case let .listeningModeSetting(type, enabled, room):
            if type == MDRPayload.cinemaType {
                guard hasCinema else { return }
                cinemaOn = enabled
            } else {
                guard type == backgroundMusicType else { return }
                backgroundMusicOn = enabled
                if let room = room { status.backgroundMusicRoom = room }
            }
            updateListeningMode()

        case let .listeningModeAvailability(type, available):
            guard listeningModeTypes.contains(type) else { return }
            listeningAvailability[type] = available
            let mode: ListeningMode = type == MDRPayload.cinemaType ? .cinema : .backgroundMusic
            if available { status.unavailableListeningModes.remove(mode) } else { status.unavailableListeningModes.insert(mode) }
            if let pending = pendingListeningChange, listeningType(for: pending.mode) == type {
                finishListeningChange()
            }

        case .soundPressure(let reading):
            guard safeListeningType != nil else { return }
            status.soundPressure = reading

        case .wearingStatus(let wearing):
            guard hasWearingStatus else { return }
            status.wearingStatus = wearing

        case .upscaling(let enabled):
            status.supportsDSEE = true
            status.dseeEnabled = enabled

        case .speakToChat(let enabled):
            status.supportsSpeakToChat = true
            status.speakToChatEnabled = enabled

        case .equalizer(let preset):
            status.supportsEqualizer = true
            status.equalizerPreset = preset
            status.equalizerPresetID = preset.rawValue

        case let .equalizerLevels(presetID, steps):
            status.supportsEqualizer = true
            status.equalizerPresetID = presetID
            if let known = SonyEQPreset(rawValue: presetID) { status.equalizerPreset = known }
            applyEqualizerSteps(steps)

        case .equalizerCapability(let capability):
            status.supportsEqualizer = true
            status.equalizer = capability
            equalizerType = capability.inquiredType
            if let steps = pendingEqualizerSteps { applyEqualizerSteps(steps) }

        case let .supportFunctions(list, table):
            if table == 1 { functionsT1 = list } else { functionsT2 = list }
            if let version = status.protocolVersion { applyFunctionLists(version: version) }
            discoveryReplyArrived()

        case let .deviceInfo(type, value):
            if type == 0x01 { status.modelName = value } else { status.firmwareVersion = value }

        case .codec(let codec):
            status.codec = codec

        case .connectionPriority(let value):
            status.connectionPriority = value

        case .speakToChatOptions(let options):
            status.speakToChatOptions = options

        case .autoPowerOff(let id):
            status.autoPowerOff = id
            if status.autoPowerOffOptions.isEmpty, status.protocolVersion == .v2 {
                status.autoPowerOffOptions = autoPowerOffWearingVariant ? AutoPowerOff.v2WearingOptions : AutoPowerOff.v2Options
            }

        case .autoPowerOffOptions(let options):
            status.autoPowerOffOptions = options

        case .autoPause(let enabled):
            status.autoPause = enabled

        case .generalSettingInfo(let info):
            if let i = status.generalSettings.firstIndex(where: { $0.slot == info.slot }) {
                status.generalSettings[i].key = info.key
                status.generalSettings[i].isBoolean = info.isBoolean
            } else {
                status.generalSettings.append(info)
                status.generalSettings.sort { $0.slot < $1.slot }
            }

        case let .generalSettingValue(slot, value):
            if let i = status.generalSettings.firstIndex(where: { $0.slot == slot }) {
                status.generalSettings[i].value = value
            } else {
                status.generalSettings.append(GeneralSetting(slot: slot, key: "", isBoolean: true, value: value))
                status.generalSettings.sort { $0.slot < $1.slot }
            }

        case .voiceGuidance(let enabled):
            status.voiceGuidance = enabled

        case .voiceGuidanceVolume(let value):
            status.voiceGuidanceVolume = value

        case .pairingMode(let enabled):
            status.pairingMode = enabled

        case let .buttonFunctions(assignment, ambientCode):
            buttonAmbientCode = ambientCode ?? buttonAmbientCodeGuess()
            status.buttonFunctions = assignment

        case let .ambientButtonCycle(cycle, variant):
            ambientButtonVariant = variant
            status.ambientButtonCycle = cycle

        case .touchSensor(let enabled):
            status.touchSensorEnabled = enabled

        case let .pairedDevices(devices, kind):
            if pairedListKind == nil { trace("paired-device list form: \(kind)") }
            pairedListKind = kind
            status.pairedDevices = devices
            if status.pairingMode == nil, functionsT1 == nil {
                engine.send(SonyCommand.pairingModeRequest(kind: kind), type: .command2)
            }
            enforcePin()

        case .peripheralResult(let outcome):
            handlePeripheralOutcome(outcome)
        }
    }

    /// Applies a reported ANC state. Returns false when it was set aside
    /// because it predates the user's own change.
    @discardableResult
    private func applySoundModeReport(_ mode: SoundMode, focusOnVoice: Bool, level: Int,
                                  layout: SonyANCLayout) -> Bool {
        if layout.isAmbientOnly, let known = ancLayout, !known.isAmbientOnly,
           status.soundControl == .noiseCancellingAndAmbient {
            // A noise-cancelling layout already answered; keep it.
            return false
        }
        if ancLayout != layout { trace("ANC layout learned: \(layout)") }
        ancLayout = layout
        if layout.isAmbientOnly, status.soundControl == .noiseCancellingAndAmbient {
            trace("headset has no noise cancelling; showing ambient sound only")
            status.soundControl = .ambientOnly
            if status.soundMode == .noiseCancelling { status.soundMode = .off }
        }

        if soundModeAwaitingLayout {
            // The user already picked a mode; apply it rather than showing
            // the headset's old one.
            soundModeAwaitingLayout = false
            layoutTimer?.cancel()
            layoutTimer = nil
            if let version = status.protocolVersion { send(.applySoundMode, version: version) }
            return false
        }
        if unacknowledgedSoundModeSets > 0 {
            trace("   ignoring ANC state that predates the user's change")
            return false
        }
        if status.soundControl.supportedModes.contains(mode) || status.soundControl == .noiseCancellingAndAmbient {
            status.soundMode = mode
        } else {
            // e.g. an ambient-only model reporting its "on but not ambient" state.
            status.soundMode = .off
        }
        status.focusOnVoice = focusOnVoice
        if SonyCommand.ambientLevelRange.contains(level) { status.ambientLevel = level }
        return true
    }

    /// A reply that only shows non-ambient functions doesn't reveal the
    /// model's ambient code; fall back to what its sound-control layout implies.
    private func buttonAmbientCodeGuess() -> UInt8 {
        switch ancLayout {
        case .v2(_, true)?: return 0x35
        default: return buttonAmbientCode
        }
    }

    // MARK: Listening mode

    private func listeningType(for mode: ListeningMode) -> UInt8? {
        switch mode {
        case .standard: return nil
        case .backgroundMusic: return backgroundMusicType
        case .cinema: return hasCinema ? MDRPayload.cinemaType : nil
        }
    }

    /// Switching a mode on first asks whether it's available: switching on a
    /// mode the headset disabled (e.g. Background Music while voice control
    /// is on) can reboot a WH-1000XM6.
    private func beginListeningChange(to mode: ListeningMode, room: BGMRoomSize) {
        listeningCheckTimer?.cancel()
        listeningCheckTimer = nil
        pendingListeningChange = (mode, room)
        guard let type = listeningType(for: mode) else {
            finishListeningChange()
            return
        }
        engine.send(SonyCommand.listeningModeStatusRequest(type: type))
        listeningCheckTimer = scheduler.schedule(after: timing.listeningCheckTimeout) { [weak self] in
            guard let self = self, self.pendingListeningChange != nil else { return }
            self.trace("no listening-mode status reply; using the last report")
            self.finishListeningChange()
        }
    }

    /// Switches off what's on (and not wanted), then the wanted mode on.
    private func finishListeningChange() {
        listeningCheckTimer?.cancel()
        listeningCheckTimer = nil
        guard let pending = pendingListeningChange else { return }
        pendingListeningChange = nil
        let mode = pending.mode, room = pending.room
        if let type = listeningType(for: mode), listeningAvailability[type] == false {
            trace("headset refuses listening mode \(mode.rawValue) right now; not sending")
            status.listeningModeError = "\(mode.title) isn't available right now."
            updateListeningMode(force: true)
            return
        }
        if let type = backgroundMusicType, backgroundMusicOn == true, mode != .backgroundMusic {
            engine.send(SonyCommand.setBackgroundMusic(false, room: status.backgroundMusicRoom ?? room, type: type))
        }
        if hasCinema, cinemaOn == true, mode != .cinema {
            engine.send(SonyCommand.setCinema(false))
        }
        switch mode {
        case .standard:
            break
        case .backgroundMusic:
            if let type = backgroundMusicType {
                engine.send(SonyCommand.setBackgroundMusic(true, room: room, type: type))
            }
        case .cinema:
            engine.send(SonyCommand.setCinema(true))
        }
    }

    /// The mode from the headset's switches, once every one has reported.
    /// Left alone while a change waits for its availability answer.
    private func updateListeningMode(force: Bool = false) {
        guard force || pendingListeningChange == nil else { return }
        if backgroundMusicType != nil, backgroundMusicOn == nil { return }
        if hasCinema, cinemaOn == nil { return }
        if backgroundMusicOn == true {
            status.listeningMode = .backgroundMusic
        } else if cinemaOn == true {
            status.listeningMode = .cinema
        } else {
            status.listeningMode = .standard
        }
    }

    private func applyEqualizerSteps(_ steps: [UInt8]) {
        guard !steps.isEmpty else { return }
        guard let capability = status.equalizer else {
            pendingEqualizerSteps = steps
            return
        }
        let expected = capability.bandCount + (capability.hasClearBass ? 1 : 0)
        guard steps.count == expected else { return }
        pendingEqualizerSteps = nil
        let values = steps.map { Int($0) - capability.stepCenter }
        if capability.hasClearBass {
            status.clearBass = values[0]
            status.equalizerBands = Array(values.dropFirst())
        } else {
            status.equalizerBands = values
        }
    }

    /// Pin to this Mac: switch audio back when another device took it.
    private func enforcePin() {
        guard pinPlaybackToLocalDevice, status.protocolVersion == .v2, pairedListKind != .classicV1,
              !status.isChangingConnection, let devices = status.pairedDevices,
              let mine = devices.first(where: isLocalDevice), mine.isConnected, !mine.isPlaying,
              devices.contains(where: { $0.isPlaying }) else { return }
        if let last = lastPinSwitch, Date().timeIntervalSince(last) < timing.pinCooldown { return }
        lastPinSwitch = Date()
        trace("pinned to this Mac; switching audio back")
        switchPlaybackSource(to: mine.address)
    }

    private func handlePeripheralOutcome(_ outcome: PeripheralOutcome) {
        switch outcome {
        case .inProgress:
            return
        case .succeeded(let address):
            peripheralTimer?.cancel()
            status.isChangingConnection = false
            if var devices = status.pairedDevices, lastIntentWasSourceSwitch {
                for i in devices.indices {
                    devices[i].isPlaying = PairedDevice.normalizedAddress(devices[i].address)
                        == PairedDevice.normalizedAddress(address)
                }
                status.pairedDevices = devices
            }
        case .failed(let message):
            peripheralTimer?.cancel()
            status.isChangingConnection = false
            status.connectionError = message
        }
        lastIntentWasSourceSwitch = false
        // The headset normally sends the new list itself; ask anyway.
        if let kind = pairedListKind {
            engine.send(SonyCommand.pairedDevicesRequest(kind), type: .command2)
        }
    }

    private func schedulePeripheralTimeout() {
        peripheralTimer?.cancel()
        peripheralTimer = scheduler.schedule(after: timing.peripheralTimeout) { [weak self] in
            guard let self = self, self.status.isChangingConnection else { return }
            self.status.isChangingConnection = false
            self.lastIntentWasSourceSwitch = false
            if let kind = self.pairedListKind {
                self.engine.send(SonyCommand.pairedDevicesRequest(kind), type: .command2)
            }
        }
    }

    private func applyBattery(kind: SonyBatteryKind, level: Int, charging: Bool,
                              rightLevel: Int?, rightCharging: Bool?) {
        switch kind {
        case .single:
            // Earbuds can't have a single battery; ignore stray answers.
            guard !(formConfirmed && status.form == .earbuds) else { return }
            if !formConfirmed {
                formConfirmed = true
                status.form = .overEar
            }
            status.battery = BatteryReading(level: level, isCharging: charging)

        case .dual, .dualAlternate:
            confirmEarbuds()
            status.leftBattery = level > 0 ? BatteryReading(level: level, isCharging: charging) : nil
            if let r = rightLevel, r > 0 {
                status.rightBattery = BatteryReading(level: r, isCharging: rightCharging ?? false)
            } else {
                status.rightBattery = nil
            }

        case .chargingCase:
            confirmEarbuds()
            status.caseBattery = BatteryReading(level: level, isCharging: charging)
        }
    }

    private func confirmEarbuds() {
        if !formConfirmed || status.form != .earbuds {
            formConfirmed = true
            status.form = .earbuds
            status.battery = nil
        }
    }

    // MARK: Helpers

    private func cancelTimers() {
        handshakeTimer?.cancel()
        layoutTimer?.cancel()
        featureProbeTimer?.cancel()
        peripheralTimer?.cancel()
        discoveryTimer?.cancel()
        openWatchdog?.cancel()
        settleTimer?.cancel()
        refreshTimer?.cancel()
        listeningCheckTimer?.cancel()
    }

    func trace(_ message: String) {
        log?(message)
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}
