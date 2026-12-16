//
//  SoundcoreDeviceSession.swift
//  OpenSoundLink
//
//  Everything that happens on the Soundcore control channel, independent of
//  IOBluetooth, in the style of OPPODeviceSession: the state read that is the
//  handshake, model identification, pushes, queued user intents (sent after
//  the next handshake when the channel is closed), one request in flight with
//  retries, read-back after writes, and the "ready" moment for the HUD.
//
//  The buds answer every request with a frame of the same command (an empty
//  one for writes), so the session matches replies on the command and keeps
//  one request in flight. A request with no reply is resent after
//  `replyTimeout`, at most `maxRetries` times, then dropped. The buds push
//  battery, charging and sound-mode changes on their own; the case battery
//  comes only with the state, so the state is re-read every
//  `refreshInterval`. The protocol has no wear report.
//
//  Request flow ported from OpenSCQ30 (github.com/Oppzippy/OpenSCQ30,
//  GPL-3.0-or-later, Copyright Kyle Scheuing). Implements `HeadsetDriver`.
//  HeadsetController starts it for Soundcore earbuds. Foundation-only; tested against
//  FakeSoundcoreBuds. Not thread-safe: main thread.
//

import Foundation

/// Something the user asked for, resolved to bytes at send time (the bytes
/// depend on the model and on the sound-mode group the buds last reported).
enum SoundcoreIntent: Equatable {
    case setNoiseControl(HeadsetNoiseSelection)
    case setEqualizerPreset(UInt8)
    case refreshStatus

    /// Intents with the same key replace each other while queued.
    var coalescingKey: String {
        switch self {
        case .setNoiseControl: return "noise"
        case .setEqualizerPreset: return "equalizer"
        case .refreshStatus: return "refresh"
        }
    }
}

final class SoundcoreDeviceSession: HeadsetDriver {

    struct Timing {
        var replyTimeout: TimeInterval = 1.0
        var maxRetries = 2
        /// Pause between the channel opening and the state request. OpenSCQ30
        /// sends at once. 0 = at once.
        var settleDelay: TimeInterval = 0
        /// Announce the connection at the latest this long after the handshake.
        var readyTimeout: TimeInterval = 2.0
        /// Re-read the state (for the case battery) this often. 0 = never.
        var refreshInterval: TimeInterval = 0
        /// Stop showing "Connecting…" if the transport never reports back.
        var openTimeout: TimeInterval = 60

        static var live: Timing {
            var timing = Timing()
            timing.refreshInterval = 300
            return timing
        }
    }

    // MARK: HeadsetDriver

    let brand: HeadsetBrand = .soundcore
    var transportKind: HeadsetTransportKind {
        .rfcomm(serviceUUIDs: SoundcoreProtocol.serviceCandidates(listed: listedServiceUUIDs))
    }

    var onSnapshotChange: ((HeadsetSnapshot) -> Void)?
    var onReady: (() -> Void)?
    var log: ((String) -> Void)?

    private(set) var snapshot: HeadsetSnapshot {
        didSet { if snapshot != oldValue { onSnapshotChange?(snapshot) } }
    }

    // MARK: Learned from the buds

    private(set) var model: SoundcoreModel?
    /// "A3936" once the serial number named it (in or out of the table).
    private(set) var modelID: String?
    private(set) var serialNumber: String?
    /// The sound-mode group as the buds last reported it (or as last sent).
    private(set) var noiseGroup: [UInt8]?

    // MARK: Private state

    private struct Request {
        var frame: SoundcoreFrame
        var attempts = 0
        var retries: Int
    }

    private weak var transport: HeadsetTransport?
    private let listedServiceUUIDs: [String]
    private let scheduler: HeadsetScheduler
    private let timing: Timing
    private let parser = SoundcoreStreamParser()

    private var queue: [Request] = []
    private var inFlight: Request?
    private var pendingIntents: [SoundcoreIntent] = []
    private var isOpening = false
    private var hasAskedForFirmware = false

    /// Sound-mode writes not yet answered: a report arriving meanwhile
    /// predates the change and must not overwrite it.
    private var unansweredNoiseWrites = 0
    private var stateReported = false
    private var hasAnnouncedReady = false

    private var replyTimer: HeadsetCancellable?
    private var settleTimer: HeadsetCancellable?
    private var readyTimer: HeadsetCancellable?
    private var refreshTimer: HeadsetCancellable?
    private var openWatchdog: HeadsetCancellable?

    // MARK: Init

    /// `serviceUUIDs`: what the device lists in SDP. The vendor service's
    /// suffix and the name give a model hint, so the right controls show
    /// before the state arrives (the serial number confirms or corrects it).
    init(deviceName: String,
         serviceUUIDs: [String] = [],
         transport: HeadsetTransport,
         scheduler: HeadsetScheduler = HeadsetMainQueueScheduler(),
         timing: Timing = Timing()) {
        self.transport = transport
        self.listedServiceUUIDs = serviceUUIDs
        self.scheduler = scheduler
        self.timing = timing
        self.snapshot = HeadsetSnapshot(brand: .soundcore, deviceName: deviceName)
        parser.onProblem = { [weak self] problem in self?.trace("framing: \(problem)") }
        if let (known, variant) = SoundcoreModelCatalog.hint(name: deviceName, serviceUUIDs: serviceUUIDs) {
            apply(model: known, variant: variant)
        }
    }

    deinit { cancelTimers() }

    // MARK: Transport events

    func transportDidOpen() {
        isOpening = false
        openWatchdog?.cancel()
        resetLink()
        snapshot.isChannelOpen = true
        snapshot.isConnecting = true
        snapshot.lastError = nil
        if timing.settleDelay > 0 {
            trace("channel open; state request in \(Int(timing.settleDelay * 1000)) ms")
            settleTimer = scheduler.schedule(after: timing.settleDelay) { [weak self] in
                guard let self = self, self.snapshot.isChannelOpen else { return }
                self.settleTimer = nil
                self.startHandshake()
            }
        } else {
            trace("channel open; state request")
            startHandshake()
        }
    }

    func transportDidFailToOpen(_ message: String) {
        isOpening = false
        openWatchdog?.cancel()
        trace("channel open failed: \(message)")
        snapshot.isConnecting = false
        snapshot.lastError = message
        pendingIntents.removeAll()
    }

    func transportDidClose() {
        trace("channel closed")
        isOpening = false
        // A noise change that was never answered is sent again next time.
        if unansweredNoiseWrites > 0, let current = snapshot.noiseControl?.current {
            enqueue(.setNoiseControl(current))
        }
        resetLink()
        snapshot.isChannelOpen = false
        snapshot.isHandshakeComplete = false
        snapshot.isConnecting = false
    }

    func receive(_ bytes: [UInt8]) {
        trace("RX \(Self.hex(bytes))")
        for frame in parser.append(bytes) {
            handle(frame)
        }
        checkReady()
    }

    // MARK: User intents

    func ensureChannelOpen() {
        guard let transport = transport, !transport.isOpen, !isOpening else { return }
        isOpening = true
        snapshot.isConnecting = true
        openWatchdog?.cancel()
        openWatchdog = scheduler.schedule(after: timing.openTimeout) { [weak self] in
            guard let self = self, self.isOpening else { return }
            self.transportDidFailToOpen("The earbuds didn't open their control channel. Try Reconnect.")
        }
        transport.openChannel()
    }

    func refreshStatus() { perform(.refreshStatus) }

    func setNoiseControl(_ selection: HeadsetNoiseSelection) {
        if let noise = model?.noise, !noise.options.contains(selection) {
            trace("user: noise control \(Self.describe(selection)) not offered by this model; ignored")
            return
        }
        trace("user: noise control -> \(Self.describe(selection))")
        if snapshot.noiseControl != nil { snapshot.noiseControl?.current = selection }
        perform(.setNoiseControl(selection))
    }

    func setEqualizerPreset(id: UInt8) {
        if let eq = model?.equalizer, !eq.presets.contains(where: { $0.id == UInt16(id) }) {
            trace("user: EQ preset \(id) not offered by this model; ignored")
            return
        }
        trace("user: EQ preset -> \(id)")
        if snapshot.equalizer != nil { snapshot.equalizer?.currentID = id }
        perform(.setEqualizerPreset(id))
    }

    /// Intents waiting for the channel (for tests and diagnostics).
    var queuedIntents: [SoundcoreIntent] { pendingIntents }

    private func perform(_ intent: SoundcoreIntent) {
        if snapshot.isHandshakeComplete, transport?.isOpen == true {
            send(intent)
        } else {
            enqueue(intent)
            ensureChannelOpen()
        }
    }

    private func enqueue(_ intent: SoundcoreIntent) {
        pendingIntents.removeAll { $0.coalescingKey == intent.coalescingKey }
        pendingIntents.append(intent)
    }

    private func send(_ intent: SoundcoreIntent) {
        switch intent {
        case .setNoiseControl(let selection):
            guard let layout = model?.noise else {
                trace("noise control \(Self.describe(selection)): this model's bytes are not known; not sent")
                return
            }
            guard let current = noiseGroup else {
                trace("noise control: the buds haven't reported their sound modes; not sent")
                return
            }
            let writes = layout.writes(from: current, to: selection)
            guard let last = writes.last else {
                trace("noise control \(Self.describe(selection)): no write for this model")
                return
            }
            if writes.count > 1 { trace("noise control in \(writes.count) steps (the buds need noise cancelling on first)") }
            for group in writes {
                unansweredNoiseWrites += 1
                request(SoundcoreRequest.setSoundModes(group))
            }
            // Later writes start from what was sent, as the buds will have it.
            noiseGroup = last
            snapshot.noiseControl?.current = selection
        case .setEqualizerPreset(let id):
            guard let eq = model?.equalizer,
                  let preset = eq.presets.first(where: { $0.id == UInt16(id) }) else {
                trace("EQ preset \(id): this model's equalizer is not known; not sent")
                return
            }
            let channel = SoundcoreEqualizerBands.channel(preset: preset, bandCount: eq.bands)
            request(SoundcoreRequest.setEqualizer(presetID: preset.id, channelBands: channel, channels: eq.channels))
        case .refreshStatus:
            requestState()
        }
    }

    // MARK: Handshake and status

    /// The state request is the handshake: it names the model (by its serial
    /// number) and carries battery, sound modes and EQ in one reply.
    private func startHandshake() {
        request(SoundcoreRequest.state())
    }

    private func completeHandshake() {
        guard !snapshot.isHandshakeComplete else { return }
        snapshot.isHandshakeComplete = true
        snapshot.isConnecting = false
        trace("handshake complete: model \(modelID ?? "unknown")\(model == nil ? " (not in the table)" : "")")
        let intents = pendingIntents
        pendingIntents.removeAll()
        for intent in intents where intent != .refreshStatus { send(intent) }
        scheduleRefresh()
        readyTimer?.cancel()
        readyTimer = scheduler.schedule(after: timing.readyTimeout) { [weak self] in
            self?.announceReady()
        }
    }

    private func requestState() {
        // One state read at a time is enough.
        if inFlight?.frame.command == SoundcoreCommands.state
            || queue.contains(where: { $0.frame.command == SoundcoreCommands.state }) { return }
        request(SoundcoreRequest.state())
    }

    private func scheduleRefresh() {
        refreshTimer?.cancel()
        guard timing.refreshInterval > 0 else { return }
        refreshTimer = scheduler.schedule(after: timing.refreshInterval) { [weak self] in
            guard let self = self, self.snapshot.isHandshakeComplete else { return }
            self.requestState()
            self.scheduleRefresh()
        }
    }

    // MARK: Request queue (one in flight)

    private func request(_ frame: SoundcoreFrame, retries: Int? = nil) {
        queue.append(Request(frame: frame, retries: retries ?? timing.maxRetries))
        sendNextIfIdle()
    }

    private func sendNextIfIdle() {
        guard inFlight == nil, snapshot.isChannelOpen, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        inFlight = next
        transmit(next)
    }

    private func transmit(_ request: Request) {
        guard let transport = transport else { return }
        let bytes = request.frame.encoded()
        let ok = transport.write(bytes)
        trace("TX \(Self.hex(bytes))\(ok ? "" : "  (write failed)")")
        replyTimer?.cancel()
        replyTimer = scheduler.schedule(after: timing.replyTimeout) { [weak self] in
            self?.replyTimedOut()
        }
    }

    private func replyTimedOut() {
        guard var current = inFlight else { return }
        if current.attempts < current.retries {
            current.attempts += 1
            inFlight = current
            trace(String(format: "no reply to %04X; resending (%d)", current.frame.command, current.attempts))
            transmit(current)
        } else {
            trace(String(format: "no reply to %04X; dropped", current.frame.command))
            inFlight = nil
            requestFinished(current.frame.command, answered: false)
            sendNextIfIdle()
        }
    }

    // MARK: Incoming frames

    private func handle(_ frame: SoundcoreFrame) {
        decode(frame)
        if let current = inFlight, current.frame.command == frame.command {
            replyTimer?.cancel()
            inFlight = nil
            requestFinished(frame.command, answered: true)
            sendNextIfIdle()
        }
    }

    private func decode(_ frame: SoundcoreFrame) {
        switch frame.command {
        case SoundcoreCommands.state:
            apply(stateBody: frame.body)
        case SoundcoreCommands.batteryLevel:
            apply(levels: SoundcoreReply.batteryLevels(frame.body))
        case SoundcoreCommands.batteryCharging:
            apply(charging: SoundcoreReply.charging(frame.body))
        case SoundcoreCommands.firmware:
            if let (firmware, serial) = SoundcoreReply.firmwareAndSerial(frame.body) {
                snapshot.firmwareVersion = firmware
                identify(serial: serial)
            }
        case SoundcoreCommands.soundModes:
            apply(noiseGroup: frame.body, source: "push")
        case SoundcoreCommands.setSoundModes, SoundcoreCommands.setEqualizer:
            break // write acknowledged (empty body)
        case SoundcoreCommands.twsStatus:
            trace("TWS status \(Self.hex(frame.body))")
        default:
            trace(String(format: "frame %04X not handled", frame.command))
        }
    }

    /// Follow-ups once a request is answered (or dropped).
    private func requestFinished(_ command: SoundcoreCommand, answered: Bool) {
        switch command {
        case SoundcoreCommands.state:
            if model == nil, !hasAskedForFirmware {
                // Not a layout we know: the firmware reply still names the model.
                hasAskedForFirmware = true
                request(SoundcoreRequest.firmware())
            }
            completeHandshake()
        case SoundcoreCommands.setSoundModes:
            unansweredNoiseWrites = max(unansweredNoiseWrites - 1, 0)
            // An acknowledged write is not proof: read the state back.
            if unansweredNoiseWrites == 0 { requestState() }
        case SoundcoreCommands.setEqualizer:
            requestState()
        default:
            break
        }
    }

    // MARK: Applying state

    private func apply(stateBody body: [UInt8]) {
        guard let (known, variant, state) = SoundcoreModelCatalog.identify(stateBody: body, preferred: model) else {
            trace("state reply (\(body.count) bytes) matches no model in the table")
            return
        }
        if model != known || modelID != variant.modelID { apply(model: known, variant: variant) }
        serialNumber = state.serial
        stateReported = true
        if let firmware = state.firmware { snapshot.firmwareVersion = firmware }
        if var single = state.single {
            // The Space Q45's state has no charging byte: keep the last push.
            if known.battery == .singleLevel { single.isCharging = snapshot.batteries.single?.isCharging ?? false }
            snapshot.batteries.single = single
        }
        if let left = state.left { snapshot.batteries.left = left }
        if let right = state.right { snapshot.batteries.right = right }
        if let chargingCase = state.chargingCase { snapshot.batteries.chargingCase = chargingCase }
        if let group = state.noiseGroup { apply(noiseGroup: group, source: "state") }
        if let id = state.equalizerPresetID { apply(equalizerPresetID: id) }
    }

    private func identify(serial: String) {
        serialNumber = serial
        guard let number = SoundcoreReply.modelNumber(fromSerial: serial) else { return }
        if let (known, variant) = SoundcoreModelCatalog.model(number: number) {
            if model != known || modelID != variant.modelID {
                apply(model: known, variant: variant)
                trace("serial names a model in the table; reading the state again")
                requestState()
            }
        } else {
            modelID = "A" + number
            trace("model A\(number) is not in the table: battery, noise control and EQ stay hidden")
        }
    }

    private func apply(model newModel: SoundcoreModel, variant: SoundcoreModelVariant) {
        model = newModel
        modelID = variant.modelID
        if let group = noiseGroup, group.count != newModel.noise?.length { noiseGroup = nil }
        snapshot.modelName = variant.name
        snapshot.form = newModel.form
        if let noise = newModel.noise {
            let current = noiseGroup.flatMap { noise.selection(for: $0) } ?? snapshot.noiseControl?.current
            snapshot.noiseControl = HeadsetNoiseControlState(options: noise.options, current: current)
        } else {
            snapshot.noiseControl = nil
        }
        if let eq = newModel.equalizer {
            snapshot.equalizer = HeadsetEqualizerState(
                presets: eq.presets.map { HeadsetEqualizerPreset(id: UInt8($0.id), name: $0.name) },
                currentID: snapshot.equalizer?.currentID)
        } else {
            snapshot.equalizer = nil
        }
    }

    private func apply(levels: [UInt8]) {
        guard let model = model else { return }
        let scale = model.batteryScale
        switch model.battery {
        case .single, .singleLevel:
            guard let raw = levels.first else { return }
            let charging = snapshot.batteries.single?.isCharging ?? false
            if let battery = SoundcoreState.battery(raw, scale: scale, charging: charging) { snapshot.batteries.single = battery }
        case .dual:
            guard levels.count >= 2 else { return }
            if let left = SoundcoreState.battery(levels[0], scale: scale, charging: snapshot.batteries.left?.isCharging ?? false) {
                snapshot.batteries.left = left
            }
            if let right = SoundcoreState.battery(levels[1], scale: scale, charging: snapshot.batteries.right?.isCharging ?? false) {
                snapshot.batteries.right = right
            }
        }
    }

    private func apply(charging: [Bool]) {
        guard let model = model else { return }
        switch model.battery {
        case .single, .singleLevel:
            guard let first = charging.first else { return }
            snapshot.batteries.single?.isCharging = first
        case .dual:
            guard charging.count >= 2 else { return }
            snapshot.batteries.left?.isCharging = charging[0]
            snapshot.batteries.right?.isCharging = charging[1]
        }
    }

    private func apply(noiseGroup group: [UInt8], source: String) {
        guard let layout = model?.noise else { return }
        guard group.count == layout.length else {
            trace("sound modes from \(source): \(group.count) bytes, expected \(layout.length); ignored")
            return
        }
        guard unansweredNoiseWrites == 0 else {
            trace("sound modes from \(source) ignored: a change is on its way")
            return
        }
        noiseGroup = group
        if let selection = layout.selection(for: group) {
            snapshot.noiseControl?.current = selection
        } else {
            trace("sound modes \(Self.hex(group)) not understood")
        }
    }

    private func apply(equalizerPresetID id: UInt16) {
        // A custom curve (0xFEFE) or another id outside 0…255 shows as
        // "Custom": 0xFE is in no preset list.
        snapshot.equalizer?.currentID = id <= 0xFF ? UInt8(id) : 0xFE
    }

    // MARK: Ready

    private func checkReady() {
        guard snapshot.isHandshakeComplete, !hasAnnouncedReady, stateReported else { return }
        announceReady()
    }

    private func announceReady() {
        readyTimer?.cancel()
        readyTimer = nil
        guard snapshot.isHandshakeComplete, !hasAnnouncedReady else { return }
        hasAnnouncedReady = true
        onReady?()
    }

    // MARK: Housekeeping

    private func resetLink() {
        cancelTimers()
        parser.reset()
        queue.removeAll()
        inFlight = nil
        unansweredNoiseWrites = 0
    }

    private func cancelTimers() {
        for timer in [replyTimer, settleTimer, readyTimer, refreshTimer] { timer?.cancel() }
        replyTimer = nil
        settleTimer = nil
        readyTimer = nil
        refreshTimer = nil
    }

    private func trace(_ message: String) { log?(message) }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    static func describe(_ selection: HeadsetNoiseSelection) -> String {
        selection.mode.rawValue + (selection.level.map { "/\($0.rawValue)" } ?? "")
    }
}
