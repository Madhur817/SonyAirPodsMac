//
//  SonyDeviceSession.swift
//  SonyAirPodsMac
//
//  Everything that happens on the MDR control channel, independent of
//  IOBluetooth: Init handshake, status queries, queued user intents (silent
//  reconnect), ANC payload-layout learning, battery handling and stale-reply
//  protection.
//
//  Foundation-only so it runs against a simulated headset in unit tests.
//  SonyBluetoothManager is the IOBluetooth adapter: it finds the device,
//  opens the RFCOMM channel (SonyTransport) and mirrors `status` into the UI.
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

    var lastError: String?
}

/// The RFCOMM control channel, as seen by the session.
protocol SonyTransport: AnyObject {
    var isOpen: Bool { get }
    /// Writes one encoded frame. Returns false if the write failed.
    func write(_ bytes: [UInt8]) -> Bool
    /// Starts opening the channel. Report the outcome with
    /// `transportDidOpen()` / `transportDidFailToOpen(_:)`.
    func openChannel()
}

/// Something the user asked for, resolved to bytes at send time because the
/// payload depends on what the handshake learns.
enum SonyIntent {
    case applySoundMode
    case setUpscaling(Bool)
    case setSpeakToChat(Bool)
    case setEqualizer(SonyEQPreset)
    case setButtonFunctions(ButtonAssignment)
    case setAmbientButtonCycle(AmbientButtonCycle)
    case setTouchSensor(Bool)
    case peripheral(PeripheralAction, address: String)
    case switchPlaybackSource(address: String)
    case refreshStatus

    /// Intents with the same key replace each other while queued.
    var coalescingKey: String {
        switch self {
        case .applySoundMode: return "soundMode"
        case .setUpscaling: return "upscaling"
        case .setSpeakToChat: return "speakToChat"
        case .setEqualizer: return "equalizer"
        case .setButtonFunctions: return "buttons"
        case .setAmbientButtonCycle: return "ambientButton"
        case .setTouchSensor: return "touchSensor"
        case .peripheral(_, let address): return "peripheral-\(PairedDevice.normalizedAddress(address))"
        case .switchPlaybackSource: return "switchSource"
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
    }

    // MARK: Outputs

    /// Called after every change to `status`.
    var onStatusChange: ((SonyDeviceStatus) -> Void)?
    /// Called once: first battery reading in, or `readyTimeout` elapsed.
    var onReady: (() -> Void)?
    /// Human-readable trace lines for diagnostics.
    var log: ((String) -> Void)?

    private(set) var status: SonyDeviceStatus {
        didSet { if status != oldValue { onStatusChange?(status) } }
    }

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
    private var featureProbeTimer: MDRCancellable?
    private var readyTimer: MDRCancellable?
    private var hasAnnouncedReady = false

    // MARK: Init

    init(deviceName: String,
         transport: SonyTransport,
         scheduler: MDRScheduler = MainQueueScheduler(),
         timing: Timing = Timing()) {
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
        engine.onFrame = { [weak self] frame in self?.handle(frame) }
        engine.onFramingError = { [weak self] error in self?.trace("dropped malformed frame: \(error)") }
        engine.onCommandAcknowledged = { [weak self] payload in self?.commandFinished(payload) }
        engine.onCommandDropped = { [weak self] payload in
            self?.trace("no ACK after retries, dropped: \(Self.hex(payload))")
            self?.commandFinished(payload)
        }

        readyTimer = scheduler.schedule(after: timing.readyTimeout) { [weak self] in
            self?.announceReady()
        }
    }

    deinit {
        cancelTimers()
        readyTimer?.cancel()
    }

    // MARK: Transport events

    func transportDidOpen() {
        isOpening = false
        status.isChannelOpen = true
        status.isConnecting = true
        trace("channel open; sending Init")
        engine.reset()
        unacknowledgedSoundModeSets = 0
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
        featureProbeTimer?.cancel()
        featureProbeTimer = nil
        peripheralTimer?.cancel()
        peripheralTimer = nil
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
        status.equalizerPreset = preset
        perform(.setEqualizer(preset))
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
                                                 layout: layout))
        case .setUpscaling(let enabled):
            engine.send(SonyCommand.setUpscaling(enabled, version: version))
        case .setSpeakToChat(let enabled):
            engine.send(SonyCommand.setSpeakToChat(enabled, version: version))
        case .setEqualizer(let preset):
            engine.send(SonyCommand.setEqualizerPreset(preset, version: version))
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
            self.ancLayout = .defaultLayout(for: version, soundControl: self.status.soundControl)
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

        let queued = pendingIntents
        pendingIntents.removeAll()
        // Status first so the UI fills in, then the user's queued changes.
        let hasRefresh = queued.contains { $0.coalescingKey == SonyIntent.refreshStatus.coalescingKey }
        if !hasRefresh { sendStatusQueries(version: version) }
        for intent in queued { send(intent, version: version) }
    }

    private func sendStatusQueries(version: SonyProtocolVersion) {
        // Battery. Ask only for what this device has once we know; until then
        // ask for all types (unsupported ones are simply not answered).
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

        // ANC.
        if status.soundControl != .none { sendSoundModeQueries(version: version) }

        engine.send(SonyCommand.upscalingRequest(version: version))
        engine.send(SonyCommand.speakToChatRequest(version: version))
        engine.send(SonyCommand.equalizerRequest(version: version))

        // Button controls. Headsets ignore queries for what they lack.
        if !formConfirmed || status.form == .earbuds || status.buttonFunctions != nil {
            engine.send(SonyCommand.buttonFunctionsRequest(version: version))
        }
        switch version {
        case .v1: engine.send(SonyCommand.touchSensorRequest())
        case .v2:
            if status.soundControl == .noiseCancellingAndAmbient {
                engine.send(SonyCommand.ambientButtonCycleRequest())
            }
        }

        // Multipoint (command table 2).
        if let kind = pairedListKind {
            engine.send(SonyCommand.pairedDevicesRequest(kind), type: .command2)
        } else {
            engine.send(SonyCommand.pairedDevicesRequest(.withClassOfDevice), type: .command2)
            engine.send(SonyCommand.pairedDevicesRequest(.classic), type: .command2)
        }
        scheduleFeatureProbeTimeout()
    }

    private func sendSoundModeQueries(version: SonyProtocolVersion) {
        switch version {
        case .v1:
            engine.send(SonyCommand.soundModeRequest(layout: ancLayout ?? .defaultLayout(for: .v1)))
        case .v2:
            if let layout = ancLayout {
                engine.send(SonyCommand.soundModeRequest(layout: layout))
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

    private func announceReady() {
        guard !hasAnnouncedReady else { return }
        hasAnnouncedReady = true
        readyTimer?.cancel()
        readyTimer = nil
        onReady?()
    }

    // MARK: Incoming

    private func handle(_ frame: MDRFrame) {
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
            if layout.isAmbientOnly, let known = ancLayout, !known.isAmbientOnly,
               status.soundControl == .noiseCancellingAndAmbient {
                // A noise-cancelling layout already answered; keep it.
                return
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
                return
            }
            if unacknowledgedSoundModeSets > 0 {
                trace("   ignoring ANC state that predates the user's change")
                return
            }
            if status.soundControl.supportedModes.contains(mode) || status.soundControl == .noiseCancellingAndAmbient {
                status.soundMode = mode
            } else {
                // e.g. an ambient-only model reporting its "on but not ambient" state.
                status.soundMode = .off
            }
            status.focusOnVoice = focusOnVoice
            if SonyCommand.ambientLevelRange.contains(level) { status.ambientLevel = level }

        case .upscaling(let enabled):
            status.supportsDSEE = true
            status.dseeEnabled = enabled

        case .speakToChat(let enabled):
            status.supportsSpeakToChat = true
            status.speakToChatEnabled = enabled

        case .equalizer(let preset):
            status.supportsEqualizer = true
            status.equalizerPreset = preset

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

        case .peripheralResult(let outcome):
            handlePeripheralOutcome(outcome)
        }
    }

    /// A reply that only shows non-ambient functions doesn't reveal the
    /// model's ambient code; fall back to what its sound-control layout implies.
    private func buttonAmbientCodeGuess() -> UInt8 {
        switch ancLayout {
        case .v2(_, true)?: return 0x35
        default: return buttonAmbientCode
        }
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
        announceReady()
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
    }

    private func trace(_ message: String) {
        log?(message)
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}
