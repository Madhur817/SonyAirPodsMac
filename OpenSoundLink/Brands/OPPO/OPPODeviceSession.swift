//
//  OPPODeviceSession.swift
//  OpenSoundLink
//
//  Everything that happens on the OPPO / OnePlus / realme control channel,
//  independent of IOBluetooth, in the style of SonyDeviceSession: handshake,
//  event subscription, status reads, queued user intents (sent after the next
//  handshake when the channel is closed), one request in flight with retries,
//  answers to the buds' own requests, and the "ready" moment for the HUD.
//  It also drives the low latency switch (`010D` / `0403` id 06, realme) and
//  logs, readably, the command bitmap, the offered events, the feature
//  switches and any EQ id the model table lacks, so an owner's diagnostics
//  can map a model (docs/multi-brand.md section 5).
//
//  The protocol has no ACK layer: each request gets a reply with bit 15 set
//  on its command and the same Seq. This session sends one request at a time
//  and matches the reply on the command alone, because the realme Buds T100 /
//  T110 answer with their own Seq. A request with no reply is resent after
//  `replyTimeout`, at most `maxRetries` times, then dropped.
//
//  Implements `HeadsetDriver`; HeadsetController starts it for OPPO-family earbuds.
//  Foundation-only; tested against FakeOPPOBuds. Not thread-safe: main thread.
//

import Foundation

/// Something the user asked for, resolved to bytes at send time (the bits
/// depend on the model, learned in the handshake).
enum OPPOIntent: Equatable {
    case setNoiseControl(HeadsetNoiseSelection)
    case setEqualizerPreset(UInt8)
    case setFeature(id: UInt8, on: Bool)
    case refreshStatus

    /// Intents with the same key replace each other while queued.
    var coalescingKey: String {
        switch self {
        case .setNoiseControl: return "noise"
        case .setEqualizerPreset: return "equalizer"
        case .setFeature(let id, _): return String(format: "feature.%02X", id)
        case .refreshStatus: return "refresh"
        }
    }
}

/// Setting ids of the extras this driver shows.
enum OPPOSetting {
    static let lowLatency = "oppo.lowLatency"
}

final class OPPODeviceSession: HeadsetDriver {

    struct Timing {
        var replyTimeout: TimeInterval = 1.0
        var maxRetries = 2
        /// Pause between the channel opening and the handshake (the vendor
        /// app waits 300 ms). 0 = at once.
        var settleDelay: TimeInterval = 0
        /// Announce the connection at the latest this long after the handshake.
        var readyTimeout: TimeInterval = 2.0
        /// Re-read the battery this often (the buds also push it every few
        /// minutes; some don't push the case). 0 = never.
        var refreshInterval: TimeInterval = 0
        /// Stop showing "Connecting…" if the transport never reports back.
        var openTimeout: TimeInterval = 60
        /// A link with no byte from the buds this long after opening is the
        /// wrong service (a stale SDP cache can open plain SPP on OnePlus
        /// buds as a silent link). 0 = don't check.
        var silentLinkTimeout: TimeInterval = 0
        /// Read a feature switch back this long after the buds accept a
        /// write: they apply it about 1 s after the ack, and a sooner read
        /// returns the old value. [§10, §16]
        var featureReadBackDelay: TimeInterval = 1.0

        static var live: Timing {
            var timing = Timing()
            timing.settleDelay = 0.3
            timing.refreshInterval = 300
            timing.silentLinkTimeout = 8
            return timing
        }
    }

    // MARK: HeadsetDriver

    let brand: HeadsetBrand = .oppoFamily
    var transportKind: HeadsetTransportKind {
        .rfcomm(serviceUUIDs: OPPOProtocol.vendorServiceUUIDs + [OPPOProtocol.serialPortServiceUUID])
    }

    var onSnapshotChange: ((HeadsetSnapshot) -> Void)?
    var onReady: (() -> Void)?
    var log: ((String) -> Void)?
    /// The link opened but the buds never sent a byte: try the next service.
    var onSilentLink: (() -> Void)?

    private(set) var snapshot: HeadsetSnapshot {
        didSet { if snapshot != oldValue { onSnapshotChange?(snapshot) } }
    }

    // MARK: Learned from the buds

    private(set) var bitmap: OPPOCommandBitmap?
    private(set) var productID: String?
    private(set) var model: OPPOModel?
    private var offeredEvents: [UInt8]?

    // MARK: Private state

    private struct Request {
        var command: UInt16
        var payload: [UInt8]
        var sequence: UInt8 = 0
        var attempts = 0
        var retries: Int
    }

    private weak var transport: HeadsetTransport?
    private let scheduler: HeadsetScheduler
    private let timing: Timing
    private let now: () -> Date
    private let parser = OPPOStreamParser()

    private var queue: [Request] = []
    private var inFlight: Request?
    private var nextSequence: UInt8 = 0x01
    private var pendingIntents: [OPPOIntent] = []
    private var isOpening = false
    private var receivedAnyByte = false
    /// Subscription requests still waiting for a reply (or their timeout).
    private var subscriptionsOutstanding = 0

    /// Noise-control SETs not yet answered: a report arriving meanwhile
    /// predates the change and must not overwrite it.
    private var unansweredNoiseSets = 0
    private var noiseBeforeSet: HeadsetNoiseSelection?
    private var lastNoiseMask: UInt32?
    private var noiseReported = false
    private var batteryReported = false
    private var hasAnnouncedReady = false
    /// Feature writes not yet answered, by id: a report meanwhile is older.
    private var unansweredFeatureSets: [UInt8: Int] = [:]
    /// The switch values before the unanswered writes, to restore on refusal.
    private var featureBeforeSet: [UInt8: Bool] = [:]
    /// EQ ids already logged as unknown on this connection.
    private var loggedEqualizerIDs: Set<UInt8> = []

    private var replyTimer: HeadsetCancellable?
    private var settleTimer: HeadsetCancellable?
    private var readyTimer: HeadsetCancellable?
    private var refreshTimer: HeadsetCancellable?
    private var openWatchdog: HeadsetCancellable?
    private var silentTimer: HeadsetCancellable?
    private var featureReadTimer: HeadsetCancellable?

    // MARK: Init

    init(deviceName: String,
         transport: HeadsetTransport,
         scheduler: HeadsetScheduler = HeadsetMainQueueScheduler(),
         timing: Timing = Timing(),
         now: @escaping () -> Date = Date.init) {
        self.transport = transport
        self.scheduler = scheduler
        self.timing = timing
        self.now = now
        self.snapshot = HeadsetSnapshot(brand: .oppoFamily, deviceName: deviceName)
        parser.onProblem = { [weak self] problem in self?.trace("framing: \(problem)") }
        // A name match is enough to show the right controls before the
        // handshake (the product id confirms or corrects it).
        if let known = OPPOModelCatalog.model(name: deviceName, productID: nil) { apply(model: known) }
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
        if timing.silentLinkTimeout > 0 {
            silentTimer = scheduler.schedule(after: timing.silentLinkTimeout) { [weak self] in
                guard let self = self, self.snapshot.isChannelOpen, !self.receivedAnyByte else { return }
                self.trace("no data from the buds on this service")
                self.snapshot.lastError = "The earbuds didn't answer on this connection."
                self.onSilentLink?()
            }
        }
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
        if !bytes.isEmpty { receivedAnyByte = true }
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
        if snapshot.noiseControl != nil { snapshot.noiseControl?.current = selection }
        perform(.setNoiseControl(selection))
    }

    func setEqualizerPreset(id: UInt8) {
        trace("user: EQ preset -> \(id)")
        if snapshot.equalizer != nil { snapshot.equalizer?.currentID = id }
        perform(.setEqualizerPreset(id))
    }

    func set(settingID: String, value: HeadsetSettingValue) {
        guard settingID == OPPOSetting.lowLatency, case .toggle(let on) = value else {
            trace("user: setting \(settingID) not offered by this driver; ignored")
            return
        }
        guard model?.hasLowLatency == true else {
            trace("user: low latency not offered by \(model?.name ?? "this model"); ignored")
            return
        }
        trace("user: low latency -> \(on ? "on" : "off")")
        let id = OPPOFeature.lowLatency
        if unansweredFeatureSets[id, default: 0] == 0 { featureBeforeSet[id] = featureValue(id) }
        if lowLatencyShown { showLowLatency(on) }
        perform(.setFeature(id: OPPOFeature.lowLatency, on: on))
    }

    /// Intents waiting for the channel (for tests and diagnostics).
    var queuedIntents: [OPPOIntent] { pendingIntents }

    private func perform(_ intent: OPPOIntent) {
        if snapshot.isHandshakeComplete, transport?.isOpen == true {
            send(intent)
        } else {
            enqueue(intent)
            ensureChannelOpen()
        }
    }

    private func enqueue(_ intent: OPPOIntent) {
        pendingIntents.removeAll { $0.coalescingKey == intent.coalescingKey }
        pendingIntents.append(intent)
    }

    private func send(_ intent: OPPOIntent) {
        switch intent {
        case .setNoiseControl(let selection):
            guard let option = model?.noiseOption(for: selection) else {
                trace("noise control \(Self.describe(selection)): this model's bits are not known; not sent")
                return
            }
            guard allows(OPPOCommand.noiseControlSet) else {
                trace("noise control: not in the buds' command list; not sent")
                return
            }
            noiseBeforeSet = unansweredNoiseSets == 0 ? currentReportedNoise() : noiseBeforeSet
            unansweredNoiseSets += 1
            request(OPPORequest.setNoiseControl(bit: option.setBit))
        case .setEqualizerPreset(let id):
            guard allows(OPPOCommand.equalizerSet) else {
                trace("EQ: not in the buds' command list; not sent")
                return
            }
            request(OPPORequest.setEqualizerPreset(id))
        case .setFeature(let id, let on):
            guard allows(OPPOCommand.featureSet) else {
                trace(String(format: "feature %02X: not in the buds' command list; not sent", id))
                return
            }
            unansweredFeatureSets[id, default: 0] += 1
            request(OPPORequest.setFeature(id, on: on))
        case .refreshStatus:
            requestStatus()
        }
    }

    // MARK: Handshake and status

    /// 0x0100 command bitmap → 0x0103 product id → 0x0200 offered events →
    /// subscribe → queued intents → status reads. [§6]
    private func startHandshake() {
        request(OPPORequest.handshake())
        request(OPPORequest.productID())
        request(OPPORequest.offeredEvents())
    }

    private func subscribe() {
        let codes = OPPORequest.eventCodes(bitmap: bitmap, offered: offeredEvents)
        guard !codes.isEmpty else {
            completeHandshake()
            return
        }
        // Some buds never answer a subscription: don't resend it.
        if bitmap == nil || allows(OPPOCommand.subscribe) {
            subscriptionsOutstanding = 1
            request(OPPORequest.subscribe(codes), retries: 0)
        } else {
            subscriptionsOutstanding = codes.count
            for code in codes { request(OPPORequest.subscribeOne(code), retries: 0) }
        }
    }

    private func completeHandshake() {
        guard !snapshot.isHandshakeComplete else { return }
        snapshot.isHandshakeComplete = true
        snapshot.isConnecting = false
        trace("handshake complete: product id \(productID ?? "unknown"), model \(model?.name ?? "not in the table")")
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
        if model?.noiseOptions.isEmpty == false, allows(OPPOCommand.noiseControlQuery) {
            request(OPPORequest.noiseControlMode())
        }
        request(OPPORequest.battery())
        if allows(OPPOCommand.wearing) { request(OPPORequest.wearing()) }
        if snapshot.firmwareVersion == nil, allows(OPPOCommand.firmware) { request(OPPORequest.firmware()) }
        if model?.equalizerPresets.isEmpty == false, allows(OPPOCommand.equalizerQuery) {
            request(OPPORequest.equalizer())
        } else if bitmap?.allows(OPPOCommand.equalizerQuery) == true {
            // No preset table for this model, but the buds have an EQ: read
            // the id only to log it, so an owner's diagnostics can map it.
            request(OPPORequest.equalizer(), retries: 0)
        }
        if model?.hasLowLatency == true {
            request(OPPORequest.features(Self.featureQueryIDs))
        }
    }

    /// The `0x010D` ids asked for: `05` first, as the vendor app does, then
    /// low latency. Short, as in QuickBuds' `statusQuery` for the T110. [§16]
    static let featureQueryIDs: [UInt8] = [OPPOFeature.firstQueried, OPPOFeature.lowLatency]

    private func scheduleRefresh() {
        refreshTimer?.cancel()
        guard timing.refreshInterval > 0 else { return }
        refreshTimer = scheduler.schedule(after: timing.refreshInterval) { [weak self] in
            guard let self = self, self.snapshot.isHandshakeComplete else { return }
            self.request(OPPORequest.battery())
            self.scheduleRefresh()
        }
    }

    /// Before the bitmap arrives (or if it never does) every command counts
    /// as allowed; afterwards, only what it enables.
    private func allows(_ command: UInt16) -> Bool {
        bitmap?.allows(command) ?? true
    }

    // MARK: Request queue (one in flight)

    private func request(_ command: (UInt16, [UInt8]), retries: Int? = nil) {
        queue.append(Request(command: command.0, payload: command.1, retries: retries ?? timing.maxRetries))
        sendNextIfIdle()
    }

    private func sendNextIfIdle() {
        guard inFlight == nil, snapshot.isChannelOpen, !queue.isEmpty else { return }
        var next = queue.removeFirst()
        next.sequence = takeSequence()
        inFlight = next
        transmit(next)
    }

    private func transmit(_ request: Request) {
        guard let transport = transport else { return }
        let frame = OPPOFrame(command: request.command, sequence: request.sequence, payload: request.payload)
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

    /// Seq 01…BF; 00, C0–FF are used by other apps and for pushes. [§3]
    private func takeSequence() -> UInt8 {
        let seq = nextSequence
        nextSequence = nextSequence >= 0xBF ? 0x01 : nextSequence + 1
        return seq
    }

    // MARK: Incoming frames

    private func handle(_ frame: OPPOFrame) {
        if let answer = OPPOAnswer.answer(to: frame, now: now()) {
            let bytes = answer.encoded()
            _ = transport?.write(bytes)
            trace("TX \(Self.hex(bytes))  (answer)")
            if frame.command != OPPOCommand.push { return }
        }
        if frame.isReply {
            handleReply(frame)
        } else if frame.command == OPPOCommand.push {
            handlePush(frame.payload)
        } else if frame.command == OPPOCommand.equalizerChanged, let id = frame.payload.first {
            apply(equalizerID: id, source: "changed on the buds (0504)")
        } else if frame.command == OPPOCommand.featureChanged {
            if let pairs = OPPOReply.features(list: frame.payload) {
                trace("0503 " + OPPODescribe.features(pairs))
                apply(features: pairs, listsAll: false)
            }
        }
    }

    private func handleReply(_ frame: OPPOFrame) {
        let request = frame.requestCommand
        decodeReply(request, frame.payload)
        if let current = inFlight, current.command == request {
            replyTimer?.cancel()
            inFlight = nil
            requestFinished(request, reply: frame.payload)
            sendNextIfIdle()
        }
    }

    private func decodeReply(_ request: UInt16, _ payload: [UInt8]) {
        switch request {
        case OPPOCommand.handshake:
            if let map = OPPOCommandBitmap(reply: payload) {
                bitmap = map
                trace(OPPODescribe.bitmap(map))
            }
        case OPPOCommand.productID:
            if let id = OPPOReply.productID(payload) {
                productID = id
                if let known = OPPOModelCatalog.model(name: snapshot.deviceName, productID: id) {
                    apply(model: known)
                } else {
                    trace("product id \(id) is not in the model table: noise control and EQ stay hidden")
                }
            }
        case OPPOCommand.offeredEvents:
            offeredEvents = OPPOReply.offeredEvents(payload)
            if let codes = offeredEvents { trace(OPPODescribe.events(codes)) }
        case OPPOCommand.battery:
            if let parts = OPPOReply.batteryReply(payload) { apply(batteries: parts) }
        case OPPOCommand.wearing:
            if let parts = OPPOReply.wearing(payload) { apply(wearing: parts) }
        case OPPOCommand.firmware:
            if let version = OPPOReply.firmwareVersion(payload) { snapshot.firmwareVersion = version }
        case OPPOCommand.noiseControlQuery:
            if let mask = OPPOReply.noiseControlMask(reply: payload) { apply(noiseMask: mask) }
        case OPPOCommand.equalizerQuery:
            if let id = OPPOReply.equalizerPreset(payload) { apply(equalizerID: id, source: "read") }
        case OPPOCommand.featureQuery:
            if let pairs = OPPOReply.features(reply: payload) {
                trace(OPPODescribe.features(pairs))
                apply(features: pairs, listsAll: true)
            }
        case OPPOCommand.featureSet:
            let status = OPPOReply.writeStatus(payload)
            let id = inFlight?.command == OPPOCommand.featureSet ? inFlight?.payload.first : nil
            if let id = id { unansweredFeatureSets[id] = max(unansweredFeatureSets[id, default: 0] - 1, 0) }
            if status == OPPOWriteStatus.accepted {
                snapshot.lastError = nil
            } else {
                trace("feature switch refused, status \(status.map { String(format: "%02X", $0) } ?? "none")")
                if id == OPPOFeature.lowLatency {
                    snapshot.lastError = "The earbuds refused the low latency change."
                    if unansweredFeatureSets[OPPOFeature.lowLatency, default: 0] == 0,
                       let previous = featureBeforeSet[OPPOFeature.lowLatency] {
                        showLowLatency(previous)
                    }
                }
            }
        case OPPOCommand.noiseControlSet:
            unansweredNoiseSets = max(unansweredNoiseSets - 1, 0)
            let status = OPPOReply.writeStatus(payload)
            if status == OPPOWriteStatus.accepted {
                snapshot.lastError = nil
            } else {
                trace("noise control refused, status \(status.map { String(format: "%02X", $0) } ?? "none")")
                snapshot.lastError = status == OPPOWriteStatus.noBudInEar
                    ? "Put an earbud in your ear to change noise control."
                    : "The earbuds refused the noise-control change."
                if unansweredNoiseSets == 0, let previous = noiseBeforeSet {
                    snapshot.noiseControl?.current = previous
                }
            }
        case OPPOCommand.equalizerSet:
            if OPPOReply.writeStatus(payload) != OPPOWriteStatus.accepted {
                snapshot.lastError = "The earbuds refused the EQ change."
            }
        default:
            break
        }
    }

    /// Follow-ups once a request is answered (or dropped, reply nil).
    private func requestFinished(_ command: UInt16, reply: [UInt8]?) {
        switch command {
        case OPPOCommand.offeredEvents:
            subscribe()
        case OPPOCommand.subscribe, OPPOCommand.subscribeOne:
            subscriptionsOutstanding -= 1
            if subscriptionsOutstanding <= 0 { completeHandshake() }
        case OPPOCommand.noiseControlSet:
            if reply == nil { unansweredNoiseSets = max(unansweredNoiseSets - 1, 0) }
            // An accepted write is not proof: read the mode back. [§14]
            if unansweredNoiseSets == 0, allows(OPPOCommand.noiseControlQuery) {
                request(OPPORequest.noiseControlMode())
            }
        case OPPOCommand.equalizerSet:
            if allows(OPPOCommand.equalizerQuery) { request(OPPORequest.equalizer()) }
        case OPPOCommand.featureSet:
            if reply == nil {
                for id in unansweredFeatureSets.keys { unansweredFeatureSets[id] = max(unansweredFeatureSets[id]! - 1, 0) }
            }
            // Accepted is not applied: read the switch back once the buds
            // have had time to apply it. [§16]
            featureReadTimer?.cancel()
            featureReadTimer = scheduler.schedule(after: timing.featureReadBackDelay) { [weak self] in
                guard let self = self, self.snapshot.isHandshakeComplete else { return }
                self.request(OPPORequest.features(Self.featureQueryIDs))
            }
        default:
            break
        }
    }

    private func handlePush(_ payload: [UInt8]) {
        guard let event = payload.first else { return }
        let body = Array(payload.dropFirst())
        switch event {
        case OPPOEvent.battery:
            if let parts = OPPOReply.batteries(body) { apply(batteries: parts) }
        case OPPOEvent.wearing:
            if let parts = OPPOReply.wearing(body) { apply(wearing: parts) }
        case OPPOEvent.noiseControl:
            if let mask = OPPOReply.noiseControlMask(push: body) {
                apply(noiseMask: mask)
            } else if let level = OPPOReply.automaticLevelMask(push: body) {
                trace(String(format: "automatic noise cancelling chose level mask 0x%X", level))
            }
        case OPPOEvent.gameMode:
            if let on = OPPOReply.gameMode(push: body, productID: productID) {
                trace("game mode pushed: \(on ? "on" : "off")")
                apply(features: [(OPPOFeature.lowLatency, on ? 1 : 0)], listsAll: false)
            }
        default:
            let name = OPPODescribe.eventNames[event].map { " (\($0))" } ?? ""
            trace(String(format: "push %02X", event) + name + " not handled: " + Self.hex(body))
        }
    }

    // MARK: Applying state

    private func apply(model newModel: OPPOModel) {
        model = newModel
        snapshot.modelName = newModel.name
        snapshot.form = newModel.form
        if newModel.noiseOptions.isEmpty {
            snapshot.noiseControl = nil
        } else {
            let current = snapshot.noiseControl?.current
            snapshot.noiseControl = HeadsetNoiseControlState(options: newModel.noiseOptions.map { $0.selection },
                                                             current: current)
            if let mask = lastNoiseMask { apply(noiseMask: mask) }
        }
        if !newModel.hasLowLatency { removeLowLatency() }
        if newModel.equalizerPresets.isEmpty {
            snapshot.equalizer = nil
        } else {
            snapshot.equalizer = HeadsetEqualizerState(presets: newModel.equalizerPresets,
                                                       currentID: snapshot.equalizer?.currentID)
        }
    }

    private func apply(batteries parts: [(part: UInt8, battery: HeadsetBattery)]) {
        batteryReported = true
        for (part, battery) in parts {
            switch part {
            case 1: snapshot.batteries.left = battery
            case 2: snapshot.batteries.right = battery
            case 3: snapshot.batteries.chargingCase = battery
            default: break
            }
        }
    }

    private func apply(wearing parts: [(part: UInt8, inEar: Bool)]) {
        var wear = snapshot.wear ?? HeadsetWearState()
        for (part, inEar) in parts {
            if part == 1 { wear.leftInEar = inEar }
            if part == 2 { wear.rightInEar = inEar }
        }
        snapshot.wear = wear
    }

    private func apply(noiseMask mask: UInt32) {
        lastNoiseMask = mask
        guard unansweredNoiseSets == 0 else {
            trace(String(format: "noise report 0x%X ignored: a change is on its way", mask))
            return
        }
        guard let model = model else { return }
        guard let option = model.noiseOption(forReport: mask) else {
            trace("noise report 0x\(String(mask, radix: 16, uppercase: true)) not in \(model.name)'s table")
            return
        }
        noiseReported = true
        snapshot.noiseControl?.current = option.selection
    }

    /// An EQ id from a read or a `0x0504` report. An id outside the model's
    /// table is logged (once per connection) for the owner to send us.
    private func apply(equalizerID id: UInt8, source: String) {
        if let eq = snapshot.equalizer, eq.presets.contains(where: { $0.id == id }) {
            snapshot.equalizer?.currentID = id
            return
        }
        guard !loggedEqualizerIDs.contains(id) else { return }
        loggedEqualizerIDs.insert(id)
        let modelName = model?.name ?? "this model (product id \(productID ?? "unknown"))"
        trace(String(format: "EQ preset id %02X (%@) is not in %@'s table; ", id, source, modelName)
              + "note which preset realme Link / HeyMelody shows and send us Copy Diagnostics")
    }

    /// Feature switch values from a read (`listsAll`: an id it leaves out is
    /// a switch the buds don't have), a `0x0503` report or push 05.
    private func apply(features pairs: [(id: UInt8, value: UInt8)], listsAll: Bool) {
        guard model?.hasLowLatency == true else { return }
        if let pair = pairs.last(where: { $0.id == OPPOFeature.lowLatency }) {
            guard unansweredFeatureSets[OPPOFeature.lowLatency, default: 0] == 0 else {
                trace("low latency report ignored: a change is on its way")
                return
            }
            showLowLatency(pair.value != 0)
        } else if listsAll {
            removeLowLatency()
        }
    }

    private var lowLatencyShown: Bool { snapshot.extras.contains { $0.id == OPPOSetting.lowLatency } }

    private func featureValue(_ id: UInt8) -> Bool? {
        guard id == OPPOFeature.lowLatency,
              let setting = snapshot.extras.first(where: { $0.id == OPPOSetting.lowLatency }),
              case .toggle(let on) = setting.value else { return nil }
        return on
    }

    private func showLowLatency(_ on: Bool) {
        let setting = HeadsetSetting(id: OPPOSetting.lowLatency, title: "Low latency mode",
                                     page: .sound, value: .toggle(on))
        if let index = snapshot.extras.firstIndex(where: { $0.id == OPPOSetting.lowLatency }) {
            snapshot.extras[index] = setting
        } else {
            snapshot.extras.append(setting)
        }
    }

    private func removeLowLatency() {
        snapshot.extras.removeAll { $0.id == OPPOSetting.lowLatency }
    }

    private func currentReportedNoise() -> HeadsetNoiseSelection? {
        guard let mask = lastNoiseMask else { return nil }
        return model?.noiseOption(forReport: mask)?.selection
    }

    // MARK: Ready

    private func checkReady() {
        guard snapshot.isHandshakeComplete, !hasAnnouncedReady, batteryReported else { return }
        let needsNoise = model?.noiseOptions.isEmpty == false && allows(OPPOCommand.noiseControlQuery)
        if needsNoise && !noiseReported { return }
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
        unansweredFeatureSets.removeAll()
        loggedEqualizerIDs.removeAll()
        subscriptionsOutstanding = 0
        receivedAnyByte = false
    }

    private func cancelTimers() {
        for timer in [replyTimer, settleTimer, readyTimer, refreshTimer, silentTimer, featureReadTimer] { timer?.cancel() }
        featureReadTimer = nil
        replyTimer = nil
        settleTimer = nil
        readyTimer = nil
        refreshTimer = nil
        silentTimer = nil
    }

    private func trace(_ message: String) { log?(message) }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    static func describe(_ selection: HeadsetNoiseSelection) -> String {
        selection.mode.rawValue + (selection.level.map { "/\($0.rawValue)" } ?? "")
    }
}
