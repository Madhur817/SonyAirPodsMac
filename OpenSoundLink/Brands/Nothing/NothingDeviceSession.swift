//
//  NothingDeviceSession.swift
//  OpenSoundLink
//
//  Everything that happens on the Nothing / CMF control channel, independent
//  of IOBluetooth, in the style of SonyDeviceSession and OPPODeviceSession:
//  handshake, model lookup, status reads, queued user intents (sent after the
//  next handshake when the channel is closed), one request in flight with
//  retries, pushes, and the "ready" moment for the HUD.
//
//  Each request gets a reply carrying its command with bit 15 cleared and
//  the same FSN. This session sends one request at a time, as the open
//  clients do, and matches the reply on the command. A request with no reply
//  is resent after `replyTimeout`, at most `maxRetries` times, then dropped.
//  A reply whose control word carries a non-zero response code is a refusal.
//
//  Protocol facts from Gadgetbridge, BudsLink, EarA, something-x, nada and
//  ear (web); NothingProtocol.swift and docs/multi-brand.md credit them.
//
//  Implements `HeadsetDriver`; HeadsetController starts it for Nothing / CMF earbuds.
//  Foundation-only; tested against FakeNothingBuds. Not thread-safe: main
//  thread.
//

import Foundation

/// Something the user asked for, resolved to bytes at send time (the values
/// depend on the model, learned in the handshake).
enum NothingIntent: Equatable {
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

final class NothingDeviceSession: HeadsetDriver {

    struct Timing {
        var replyTimeout: TimeInterval = 1.0
        var maxRetries = 2
        /// Retries for the handshake's version and model-id queries, which
        /// old firmware may not answer.
        var handshakeRetries = 1
        /// Pause between the channel opening and the handshake. 0 = at once.
        var settleDelay: TimeInterval = 0
        /// Announce the connection at the latest this long after the handshake.
        var readyTimeout: TimeInterval = 2.0
        /// Re-read the battery this often. 0 = never.
        var refreshInterval: TimeInterval = 0
        /// Stop showing "Connecting…" if the transport never reports back.
        var openTimeout: TimeInterval = 60

        /// No source names a settle delay; 300 ms is the same precaution the
        /// Sony and OPPO sessions take. The buds push battery changes, so the
        /// 5-minute re-read only keeps the channel from idling.
        static var live: Timing {
            var timing = Timing()
            timing.settleDelay = 0.3
            timing.refreshInterval = 300
            return timing
        }
    }

    // MARK: HeadsetDriver

    let brand: HeadsetBrand = .nothing
    var transportKind: HeadsetTransportKind { .rfcomm(serviceUUIDs: [NothingProtocol.serviceUUID]) }

    var onSnapshotChange: ((HeadsetSnapshot) -> Void)?
    var onReady: (() -> Void)?
    var log: ((String) -> Void)?

    private(set) var snapshot: HeadsetSnapshot {
        didSet { if snapshot != oldValue { onSnapshotChange?(snapshot) } }
    }

    // MARK: Learned from the buds

    private(set) var protocolVersion: String?
    private(set) var modelID: String?
    private(set) var model: NothingModel?

    // MARK: Private state

    private struct Request {
        var command: UInt16
        var payload: [UInt8]
        var fsn: UInt8 = 0
        var attempts = 0
        var retries: Int
    }

    private weak var transport: HeadsetTransport?
    private let scheduler: HeadsetScheduler
    private let timing: Timing
    private let parser = NothingStreamParser()

    private var queue: [Request] = []
    private var inFlight: Request?
    private var nextFSN: UInt8 = 1
    private var pendingIntents: [NothingIntent] = []
    private var isOpening = false

    /// Noise-control SETs not yet answered: a report arriving meanwhile
    /// predates the change and must not overwrite it.
    private var unansweredNoiseSets = 0
    private var noiseBeforeSet: HeadsetNoiseSelection?
    private var lastNoiseReport: NothingNoiseReport?
    private var noiseReported = false
    private var batteryReported = false
    private var hasAnnouncedReady = false

    private var replyTimer: HeadsetCancellable?
    private var settleTimer: HeadsetCancellable?
    private var readyTimer: HeadsetCancellable?
    private var refreshTimer: HeadsetCancellable?
    private var openWatchdog: HeadsetCancellable?

    // MARK: Init

    init(deviceName: String,
         transport: HeadsetTransport,
         scheduler: HeadsetScheduler = HeadsetMainQueueScheduler(),
         timing: Timing = Timing()) {
        self.transport = transport
        self.scheduler = scheduler
        self.timing = timing
        self.snapshot = HeadsetSnapshot(brand: .nothing, deviceName: deviceName)
        parser.onProblem = { [weak self] problem in self?.trace("framing: \(problem)") }
        // A name match shows the right controls before the handshake; the
        // model id confirms or corrects it.
        if let known = NothingModelCatalog.model(bluetoothName: deviceName) { apply(model: known) }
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
            trace("channel open; handshake in \(Int(timing.settleDelay * 1000)) ms")
            settleTimer = scheduler.schedule(after: timing.settleDelay) { [weak self] in
                guard let self = self, self.snapshot.isChannelOpen else { return }
                self.settleTimer = nil
                self.startHandshake()
            }
        } else {
            trace("channel open; handshake")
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
        if unansweredNoiseSets > 0, let current = snapshot.noiseControl?.current {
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
        if let model = model, model.noiseOption(for: selection) == nil {
            trace("user: noise control \(Self.describe(selection)) not offered by \(model.name); ignored")
            return
        }
        trace("user: noise control -> \(Self.describe(selection))")
        if snapshot.noiseControl != nil {
            // Show the level the plain choice will send.
            snapshot.noiseControl?.current = resolve(selection).flatMap { option in
                model?.noiseOption(forReport: option.value)?.selection
            } ?? selection
        }
        perform(.setNoiseControl(selection))
    }

    func setEqualizerPreset(id: UInt8) {
        trace("user: EQ preset -> \(id)")
        if snapshot.equalizer != nil { snapshot.equalizer?.currentID = id }
        perform(.setEqualizerPreset(id))
    }

    /// Intents waiting for the channel (for tests and diagnostics).
    var queuedIntents: [NothingIntent] { pendingIntents }

    private func perform(_ intent: NothingIntent) {
        if snapshot.isHandshakeComplete, transport?.isOpen == true {
            send(intent)
        } else {
            enqueue(intent)
            ensureChannelOpen()
        }
    }

    private func enqueue(_ intent: NothingIntent) {
        pendingIntents.removeAll { $0.coalescingKey == intent.coalescingKey }
        pendingIntents.append(intent)
    }

    private func send(_ intent: NothingIntent) {
        switch intent {
        case .setNoiseControl(let selection):
            guard let option = resolve(selection) else {
                trace("noise control \(Self.describe(selection)): this model's values are not known; not sent")
                return
            }
            noiseBeforeSet = unansweredNoiseSets == 0 ? currentReportedNoise() : noiseBeforeSet
            unansweredNoiseSets += 1
            request(NothingRequest.setNoiseControl(option.value))
        case .setEqualizerPreset(let id):
            guard let model = model, !model.equalizerPresets.isEmpty else {
                trace("EQ: this model's presets are not known; not sent")
                return
            }
            request(NothingRequest.setEqualizer(id, model.equalizerCommands))
        case .refreshStatus:
            requestStatus()
        }
    }

    /// The option to send for a selection. Plain noise cancelling becomes
    /// the level the buds return to (group 02 of their last report) when
    /// it's one of this model's, else the model's first level.
    private func resolve(_ selection: HeadsetNoiseSelection) -> NothingNoiseOption? {
        guard let model = model, let option = model.noiseOption(for: selection) else { return nil }
        guard option.isPlainNoiseCancelling else { return option }
        let levels = model.noiseLevelOptions
        if let remembered = lastNoiseReport?.level, let level = levels.first(where: { $0.value == remembered }) {
            return level
        }
        return levels.first
    }

    // MARK: Handshake and status

    /// 0xC001 protocol version → 0xF001 activation (only if the version was
    /// answered) → 0xC01C model id → queued intents → status reads.
    private func startHandshake() {
        request(NothingRequest.protocolVersion(), retries: timing.handshakeRetries)
    }

    private func completeHandshake() {
        guard !snapshot.isHandshakeComplete else { return }
        snapshot.isHandshakeComplete = true
        snapshot.isConnecting = false
        trace("handshake complete: model id \(modelID ?? "unknown"), model \(model?.name ?? "not in the table")")
        let intents = pendingIntents
        pendingIntents.removeAll()
        for intent in intents where intent != .refreshStatus { send(intent) }
        requestStatus()
        scheduleRefresh()
        readyTimer?.cancel()
        readyTimer = scheduler.schedule(after: timing.readyTimeout) { [weak self] in
            self?.announceReady()
        }
    }

    private func requestStatus() {
        request(NothingRequest.battery())
        if let model = model, !model.noiseOptions.isEmpty { request(NothingRequest.noiseControl()) }
        if let model = model, !model.equalizerPresets.isEmpty {
            request(NothingRequest.equalizer(model.equalizerCommands))
        }
        if model?.hasWearSensor ?? true { request(NothingRequest.earphoneStatus()) }
        if snapshot.firmwareVersion == nil { request(NothingRequest.firmware()) }
    }

    private func scheduleRefresh() {
        refreshTimer?.cancel()
        guard timing.refreshInterval > 0 else { return }
        refreshTimer = scheduler.schedule(after: timing.refreshInterval) { [weak self] in
            guard let self = self, self.snapshot.isHandshakeComplete else { return }
            self.request(NothingRequest.battery())
            self.scheduleRefresh()
        }
    }

    // MARK: Request queue (one in flight)

    private func request(_ command: (UInt16, [UInt8]), retries: Int? = nil) {
        queue.append(Request(command: command.0, payload: command.1, retries: retries ?? timing.maxRetries))
        sendNextIfIdle()
    }

    private func isPending(_ command: UInt16) -> Bool {
        inFlight?.command == command || queue.contains { $0.command == command }
    }

    private func sendNextIfIdle() {
        guard inFlight == nil, snapshot.isChannelOpen, !queue.isEmpty else { return }
        var next = queue.removeFirst()
        next.fsn = takeFSN()
        inFlight = next
        transmit(next)
    }

    private func transmit(_ request: Request) {
        guard let transport = transport else { return }
        let frame = NothingFrame(command: request.command, fsn: request.fsn, payload: request.payload)
        let bytes = frame.encoded()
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
            trace(String(format: "no reply to 0x%04X; resending (%d)", current.command, current.attempts))
            transmit(current)
        } else {
            trace(String(format: "no reply to 0x%04X; dropped", current.command))
            inFlight = nil
            requestFinished(current.command, reply: nil)
            sendNextIfIdle()
        }
    }

    /// FSN 1…250, then back to 1, as the open clients count.
    private func takeFSN() -> UInt8 {
        let fsn = nextFSN
        nextFSN = nextFSN >= 250 ? 1 : nextFSN + 1
        return fsn
    }

    // MARK: Incoming frames

    private func handle(_ frame: NothingFrame) {
        if frame.isReply {
            handleReply(frame)
        } else {
            handlePush(frame)
        }
    }

    private func handleReply(_ frame: NothingFrame) {
        let request = frame.requestCommand
        decodeReply(request, frame)
        if let current = inFlight, current.command == request {
            replyTimer?.cancel()
            inFlight = nil
            requestFinished(request, reply: frame)
            sendNextIfIdle()
        }
    }

    private func decodeReply(_ request: UInt16, _ frame: NothingFrame) {
        let payload = frame.payload
        let refused = frame.responseCode != 0
        switch request {
        case NothingCommand.protocolVersion:
            protocolVersion = NothingReply.text(payload)
        case NothingCommand.modelID:
            guard !refused, let id = NothingReply.modelID(payload) else { return }
            modelID = id
            if let known = NothingModelCatalog.model(modelID: id) {
                apply(model: known)
            } else {
                trace("model id \(id) is not in the model table: noise control and EQ stay hidden")
                clearModel()
            }
        case NothingCommand.battery:
            if !refused, let parts = NothingReply.batteries(payload) { apply(batteries: parts) }
        case NothingCommand.earphoneStatus:
            if !refused, let parts = NothingReply.earphoneStatus(payload) { apply(wearing: parts) }
        case NothingCommand.firmware:
            if !refused, let version = NothingReply.text(payload) { snapshot.firmwareVersion = version }
        case NothingCommand.noiseControlGet:
            if !refused, let report = NothingReply.noiseControl(payload) { apply(noiseReport: report) }
        case NothingCommand.equalizerGet, NothingCommand.listeningModeGet:
            guard !refused, request == model?.equalizerCommands.get else { return }
            if let id = NothingReply.equalizerPreset(payload) { snapshot.equalizer?.currentID = id }
        case NothingCommand.noiseControlSet:
            unansweredNoiseSets = max(unansweredNoiseSets - 1, 0)
            if refused {
                trace(String(format: "noise control refused, response code %02X", frame.responseCode))
                snapshot.lastError = "The earbuds refused the noise-control change."
                if unansweredNoiseSets == 0, let previous = noiseBeforeSet {
                    snapshot.noiseControl?.current = previous
                }
            } else {
                snapshot.lastError = nil
            }
        case NothingCommand.equalizerSet, NothingCommand.listeningModeSet:
            if refused { snapshot.lastError = "The earbuds refused the EQ change." }
        default:
            break
        }
    }

    /// Follow-ups once a request is answered (or dropped, reply nil).
    private func requestFinished(_ command: UInt16, reply: NothingFrame?) {
        switch command {
        case NothingCommand.protocolVersion:
            if reply != nil { request(NothingRequest.activate(), retries: timing.handshakeRetries) }
            request(NothingRequest.modelID(), retries: timing.handshakeRetries)
        case NothingCommand.modelID:
            completeHandshake()
        case NothingCommand.noiseControlSet:
            if reply == nil { unansweredNoiseSets = max(unansweredNoiseSets - 1, 0) }
            // An accepted write is not proof (nada: the firmware acknowledges
            // writes it then ignores): read the mode back.
            if unansweredNoiseSets == 0, model?.noiseOptions.isEmpty == false {
                request(NothingRequest.noiseControl())
            }
        case NothingCommand.equalizerSet, NothingCommand.listeningModeSet:
            if let model = model { request(NothingRequest.equalizer(model.equalizerCommands)) }
        default:
            break
        }
    }

    private func handlePush(_ frame: NothingFrame) {
        switch frame.command {
        case NothingCommand.batteryPush:
            if let parts = NothingReply.batteries(frame.payload) { apply(batteries: parts) }
        case NothingCommand.noiseControlPush:
            if let report = NothingReply.noiseControl(frame.payload) { apply(noiseReport: report) }
        case NothingCommand.earphoneStatusPush:
            // The push carries stale entries for the bud that didn't change
            // (something-x): use it as a trigger and read the status.
            if snapshot.isHandshakeComplete, model?.hasWearSensor ?? true,
               !isPending(NothingCommand.earphoneStatus) {
                request(NothingRequest.earphoneStatus())
            }
        default:
            trace(String(format: "push %04X not handled", frame.command))
        }
    }

    // MARK: Applying state

    private func apply(model newModel: NothingModel) {
        model = newModel
        snapshot.modelName = newModel.name
        snapshot.form = newModel.form
        if newModel.noiseOptions.isEmpty {
            snapshot.noiseControl = nil
        } else {
            let current = snapshot.noiseControl?.current
            snapshot.noiseControl = HeadsetNoiseControlState(options: newModel.noiseOptions.map { $0.selection },
                                                             current: current)
            if let report = lastNoiseReport { apply(noiseReport: report) }
        }
        if newModel.equalizerPresets.isEmpty {
            snapshot.equalizer = nil
        } else {
            snapshot.equalizer = HeadsetEqualizerState(presets: newModel.equalizerPresets,
                                                       currentID: snapshot.equalizer?.currentID)
        }
        if !newModel.hasWearSensor { snapshot.wear = nil }
    }

    private func clearModel() {
        model = nil
        snapshot.modelName = nil
        snapshot.noiseControl = nil
        snapshot.equalizer = nil
    }

    private func apply(batteries parts: [(part: UInt8, battery: HeadsetBattery)]) {
        batteryReported = true
        for (part, battery) in parts {
            switch part {
            case NothingPart.left: snapshot.batteries.left = battery
            case NothingPart.right: snapshot.batteries.right = battery
            case NothingPart.chargingCase: snapshot.batteries.chargingCase = battery
            case NothingPart.single: snapshot.batteries.single = battery
            default: break
            }
        }
    }

    private func apply(wearing parts: [(part: UInt8, inEar: Bool)]) {
        var wear = snapshot.wear ?? HeadsetWearState()
        for (part, inEar) in parts {
            if part == NothingPart.left { wear.leftInEar = inEar }
            if part == NothingPart.right { wear.rightInEar = inEar }
        }
        snapshot.wear = wear
    }

    private func apply(noiseReport report: NothingNoiseReport) {
        lastNoiseReport = report
        guard unansweredNoiseSets == 0 else {
            trace("noise report ignored: a change is on its way")
            return
        }
        guard let model = model, let mode = report.mode else { return }
        guard let option = model.noiseOption(forReport: mode) else {
            trace(String(format: "noise report %02X not in %@'s table", mode, model.name))
            return
        }
        noiseReported = true
        snapshot.noiseControl?.current = option.selection
    }

    private func currentReportedNoise() -> HeadsetNoiseSelection? {
        guard let mode = lastNoiseReport?.mode else { return nil }
        return model?.noiseOption(forReport: mode)?.selection
    }

    // MARK: Ready

    private func checkReady() {
        guard snapshot.isHandshakeComplete, !hasAnnouncedReady, batteryReported else { return }
        if model?.noiseOptions.isEmpty == false && !noiseReported { return }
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
        unansweredNoiseSets = 0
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
