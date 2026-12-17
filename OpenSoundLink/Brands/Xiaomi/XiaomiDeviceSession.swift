//
//  XiaomiDeviceSession.swift
//  OpenSoundLink
//
//  Everything that happens on the Xiaomi / Redmi control channel,
//  independent of IOBluetooth, in the style of the other sessions:
//  authentication, model lookup, status reads, queued user intents (sent
//  after the next handshake when the channel is closed), one request in
//  flight with retries, pushes, and the "ready" moment for the HUD.
//
//  The handshake, as the vendor app runs it [G K]: we send a challenge
//  (0x50) and the buds answer with its transform; we confirm (0x51 01 00);
//  then the buds challenge us and confirm in turn, and we answer both. After
//  that we read the device info, the run info and the model's settings.
//  Some buds may not challenge back [C], so the handshake also completes
//  `authWait` after our confirmation is answered.
//
//  Each request carries our own sequence number and gets a response with the
//  same opcode and sequence and a status byte (0 = OK). One request is in
//  flight at a time; a request with no response is resent after
//  `replyTimeout`, at most `maxRetries` times, then dropped. Notifications
//  from the buds (type C7) are acknowledged with an empty response.
//
//  Protocol facts from Gadgetbridge, redmi-buds-linux and redmibuds-app's
//  capture notes; XiaomiProtocol.swift and docs/multi-brand.md credit them.
//
//  Implements `HeadsetDriver`; HeadsetController starts it for Xiaomi and
//  Redmi earbuds. Foundation-only; tested against FakeXiaomiBuds. Not
//  thread-safe: main thread.
//

import Foundation

/// Something the user asked for, resolved to bytes at send time (the values
/// depend on the model, learned in the handshake).
enum XiaomiIntent: Equatable {
    case setNoiseControl(HeadsetNoiseSelection)
    case setEqualizerPreset(UInt8)
    case setSetting(id: String, value: HeadsetSettingValue)
    case refreshStatus

    /// Intents with the same key replace each other while queued.
    var coalescingKey: String {
        switch self {
        case .setNoiseControl: return "noise"
        case .setEqualizerPreset: return "equalizer"
        case .setSetting(let id, _): return "setting." + id
        case .refreshStatus: return "refresh"
        }
    }
}

final class XiaomiDeviceSession: HeadsetDriver {

    struct Timing {
        var replyTimeout: TimeInterval = 1.0
        var maxRetries = 2
        /// Retries of our challenge, which a busy pair may miss.
        var handshakeRetries = 1
        /// How long to wait for the buds' own challenge and confirmation
        /// after ours is answered.
        var authWait: TimeInterval = 1.5
        /// Pause between the channel opening and the handshake. 0 = at once.
        var settleDelay: TimeInterval = 0
        /// Announce the connection at the latest this long after the handshake.
        var readyTimeout: TimeInterval = 2.0
        /// Re-read the batteries this often. 0 = never.
        var refreshInterval: TimeInterval = 0
        /// Stop showing "Connecting…" if the transport never reports back.
        var openTimeout: TimeInterval = 60

        /// No source names a settle delay; 300 ms is the precaution the other
        /// sessions take. The buds push battery changes, so the 5-minute
        /// re-read only keeps the channel from idling.
        static var live: Timing {
            var timing = Timing()
            timing.settleDelay = 0.3
            timing.refreshInterval = 300
            return timing
        }
    }

    // MARK: HeadsetDriver

    let brand: HeadsetBrand = .xiaomi
    var transportKind: HeadsetTransportKind { .rfcomm(serviceUUIDs: [XiaomiProtocol.serviceUUID]) }

    var onSnapshotChange: ((HeadsetSnapshot) -> Void)?
    var onReady: (() -> Void)?
    var log: ((String) -> Void)?

    private(set) var snapshot: HeadsetSnapshot {
        didSet { if snapshot != oldValue { onSnapshotChange?(snapshot) } }
    }

    // MARK: Learned from the buds

    private(set) var productID: UInt16?
    private(set) var model: XiaomiModel?

    // MARK: Private state

    private struct Request {
        var opcode: UInt8
        var payload: [UInt8]
        var sequence: UInt8 = 0
        var attempts = 0
        var retries: Int
    }

    private weak var transport: HeadsetTransport?
    private let scheduler: HeadsetScheduler
    private let timing: Timing
    private let makeChallenge: () -> [UInt8]
    private let parser = XiaomiStreamParser()

    private var queue: [Request] = []
    private var inFlight: Request?
    private var nextSequence: UInt8 = 0
    private var pendingIntents: [XiaomiIntent] = []
    private var isOpening = false

    private var challenge: [UInt8] = []
    private var ourConfirmAnswered = false
    private var budsConfirmed = false

    /// Noise writes not yet answered: a report arriving meanwhile predates
    /// the change and must not overwrite it.
    private var unansweredNoiseWrites = 0
    private var noiseBeforeWrite: HeadsetNoiseSelection?
    private var lastNoiseMode: UInt8?
    private var lastNoiseCancellingLevel: UInt8?
    private var noiseReported = false
    private var batteryReported = false
    private var hasAnnouncedReady = false
    /// Extras by setting id, as reported (or just set).
    private var settingValues: [String: HeadsetSettingValue] = [:]

    private var replyTimer: HeadsetCancellable?
    private var settleTimer: HeadsetCancellable?
    private var authTimer: HeadsetCancellable?
    private var readyTimer: HeadsetCancellable?
    private var refreshTimer: HeadsetCancellable?
    private var openWatchdog: HeadsetCancellable?

    // MARK: Init

    init(deviceName: String,
         transport: HeadsetTransport,
         scheduler: HeadsetScheduler = HeadsetMainQueueScheduler(),
         timing: Timing = Timing(),
         makeChallenge: @escaping () -> [UInt8] = XiaomiDeviceSession.randomChallenge) {
        self.transport = transport
        self.scheduler = scheduler
        self.timing = timing
        self.makeChallenge = makeChallenge
        self.snapshot = HeadsetSnapshot(brand: .xiaomi, deviceName: deviceName)
        parser.onProblem = { [weak self] problem in self?.trace("framing: \(problem)") }
        // A name match shows the right controls before the handshake; the
        // product id confirms or corrects it.
        if let known = XiaomiModelCatalog.model(bluetoothName: deviceName) { apply(model: known) }
    }

    deinit { cancelTimers() }

    /// 16 bytes from the system's secure generator.
    static func randomChallenge() -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<XiaomiAuthentication.blockSize).map { _ in UInt8.random(in: 0...255, using: &generator) }
    }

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
        if let model = model, !model.noiseOptions.contains(selection) {
            trace("user: noise control \(Self.describe(selection)) not offered by \(model.name); ignored")
            return
        }
        trace("user: noise control -> \(Self.describe(selection))")
        if snapshot.noiseControl != nil { snapshot.noiseControl?.current = displayed(selection) }
        perform(.setNoiseControl(selection))
    }

    func setEqualizerPreset(id: UInt8) {
        trace("user: EQ preset -> \(id)")
        if snapshot.equalizer != nil { snapshot.equalizer?.currentID = id }
        perform(.setEqualizerPreset(id))
    }

    func set(settingID: String, value: HeadsetSettingValue) {
        guard let model = model, isOffered(settingID, value, by: model) else {
            trace("user: setting \(settingID) not offered by this model; ignored")
            return
        }
        trace("user: \(settingID) -> \(value)")
        settingValues[settingID] = value
        rebuildExtras()
        perform(.setSetting(id: settingID, value: value))
    }

    /// Intents waiting for the channel (for tests and diagnostics).
    var queuedIntents: [XiaomiIntent] { pendingIntents }

    private func perform(_ intent: XiaomiIntent) {
        if snapshot.isHandshakeComplete, transport?.isOpen == true {
            send(intent)
        } else {
            enqueue(intent)
            ensureChannelOpen()
        }
    }

    private func enqueue(_ intent: XiaomiIntent) {
        pendingIntents.removeAll { $0.coalescingKey == intent.coalescingKey }
        pendingIntents.append(intent)
    }

    private func send(_ intent: XiaomiIntent) {
        switch intent {
        case .setNoiseControl(let selection):
            guard let model = model, model.hasNoiseControl else {
                trace("noise control: this model's values are not known; not sent")
                return
            }
            var writes: [(UInt8, [UInt8])] = [(XiaomiOpcode.setDeviceInfo,
                                               XiaomiRequest.setNoiseMode(Self.modeByte(selection.mode)))]
            // The firmware resets the level on a mode change [C], so the
            // level goes second.
            if let level = selection.level, let value = model.noiseLevelValue(level) {
                writes.append((XiaomiOpcode.setConfig,
                               XiaomiRequest.setNoiseLevel(mode: XiaomiNoiseMode.noiseCancelling, level: value)))
            }
            noiseBeforeWrite = unansweredNoiseWrites == 0 ? reportedNoise() : noiseBeforeWrite
            unansweredNoiseWrites += writes.count
            for write in writes { request(write.0, write.1) }
        case .setEqualizerPreset(let id):
            guard let model = model, !model.equalizerPresets.isEmpty else {
                trace("EQ: this model's presets are not known; not sent")
                return
            }
            request(XiaomiOpcode.setConfig, XiaomiRequest.setEqualizerPreset(id))
        case .setSetting(let id, let value):
            guard let model = model, let write = settingWrite(id, value, model: model) else {
                trace("setting \(id): not offered by this model; not sent")
                return
            }
            request(write.0, write.1)
        case .refreshStatus:
            requestStatus()
        }
    }

    private func isOffered(_ id: String, _ value: HeadsetSettingValue, by model: XiaomiModel) -> Bool {
        settingWrite(id, value, model: model) != nil
    }

    /// The request that changes an extra.
    private func settingWrite(_ id: String, _ value: HeadsetSettingValue,
                              model: XiaomiModel) -> (UInt8, [UInt8])? {
        if let style = model.transparencyStyle, id == style.settingID {
            guard case .choice(let optionID, _) = value, let option = style.option(id: optionID) else { return nil }
            return (XiaomiOpcode.setConfig, XiaomiRequest.setNoiseLevel(mode: style.mode, level: option.value))
        }
        if id == XiaomiSetting.inEarDetection, model.hasInEarDetection {
            guard case .toggle(let on) = value else { return nil }
            return (XiaomiOpcode.setDeviceInfo, XiaomiRequest.setInEarDetection(on))
        }
        if let item = model.switches.first(where: { $0.settingID == id }) {
            guard case .toggle(let on) = value else { return nil }
            return (XiaomiOpcode.setConfig, XiaomiRequest.setSwitch(item.configID, on))
        }
        return nil
    }

    // MARK: Handshake and status

    private func startHandshake() {
        challenge = makeChallenge()
        request(XiaomiOpcode.authChallenge, XiaomiRequest.authChallenge(challenge), retries: timing.handshakeRetries)
    }

    private func completeHandshake() {
        authTimer?.cancel()
        authTimer = nil
        guard !snapshot.isHandshakeComplete, snapshot.isChannelOpen else { return }
        snapshot.isHandshakeComplete = true
        snapshot.isConnecting = false
        trace("handshake complete: model \(model?.name ?? "not in the table")")
        requestStatus()
        let intents = pendingIntents
        pendingIntents.removeAll()
        for intent in intents where intent != .refreshStatus { send(intent) }
        scheduleRefresh()
        readyTimer?.cancel()
        readyTimer = scheduler.schedule(after: timing.readyTimeout) { [weak self] in
            self?.announceReady()
        }
    }

    private func requestStatus() {
        request(XiaomiOpcode.getDeviceInfo, XiaomiRequest.allAttributes)
        requestSettings()
    }

    /// The run info (noise mode, in-ear detection) and the model's configs.
    private func requestSettings() {
        guard let model = model else { return }
        if model.hasNoiseControl || model.hasInEarDetection { requestRunInfo() }
        if !model.configIDs.isEmpty { request(XiaomiOpcode.getConfig, XiaomiRequest.getConfig(model.configIDs)) }
    }

    private func requestRunInfo() {
        guard !isPending(XiaomiOpcode.getRunInfo) else { return }
        request(XiaomiOpcode.getRunInfo, XiaomiRequest.allAttributes)
    }

    private func scheduleRefresh() {
        refreshTimer?.cancel()
        guard timing.refreshInterval > 0 else { return }
        refreshTimer = scheduler.schedule(after: timing.refreshInterval) { [weak self] in
            guard let self = self, self.snapshot.isHandshakeComplete else { return }
            self.request(XiaomiOpcode.getDeviceInfo, XiaomiRequest.allAttributes)
            self.scheduleRefresh()
        }
    }

    // MARK: Request queue (one in flight)

    private func request(_ opcode: UInt8, _ payload: [UInt8], retries: Int? = nil) {
        queue.append(Request(opcode: opcode, payload: payload, retries: retries ?? timing.maxRetries))
        sendNextIfIdle()
    }

    private func isPending(_ opcode: UInt8) -> Bool {
        inFlight?.opcode == opcode || queue.contains { $0.opcode == opcode }
    }

    private func sendNextIfIdle() {
        guard inFlight == nil, snapshot.isChannelOpen, !queue.isEmpty else { return }
        var next = queue.removeFirst()
        next.sequence = nextSequence
        nextSequence &+= 1
        inFlight = next
        transmit(next)
    }

    private func transmit(_ request: Request) {
        write(XiaomiFrame.request(request.opcode, sequence: request.sequence, request.payload))
        replyTimer?.cancel()
        replyTimer = scheduler.schedule(after: timing.replyTimeout) { [weak self] in
            self?.replyTimedOut()
        }
    }

    private func write(_ frame: XiaomiFrame) {
        guard let transport = transport else { return }
        let bytes = frame.encoded()
        let ok = transport.write(bytes)
        trace("TX \(Self.hex(bytes))\(ok ? "" : "  (write failed)")")
    }

    private func replyTimedOut() {
        guard var current = inFlight else { return }
        if current.attempts < current.retries {
            current.attempts += 1
            inFlight = current
            trace(String(format: "no response to %02X; resending (%d)", current.opcode, current.attempts))
            transmit(current)
        } else {
            trace(String(format: "no response to %02X; dropped", current.opcode))
            inFlight = nil
            requestFinished(current, response: nil)
            sendNextIfIdle()
        }
    }

    // MARK: Incoming frames

    private func handle(_ frame: XiaomiFrame) {
        if frame.isResponse {
            handleResponse(frame)
        } else {
            handleCommand(frame)
        }
    }

    private func handleResponse(_ frame: XiaomiFrame) {
        guard let current = inFlight, current.opcode == frame.opcode, current.sequence == frame.sequence else {
            trace(String(format: "response %02X seq %02X matches no request; ignored", frame.opcode, frame.sequence))
            return
        }
        replyTimer?.cancel()
        inFlight = nil
        decodeResponse(current, frame)
        requestFinished(current, response: frame)
        sendNextIfIdle()
    }

    private func decodeResponse(_ request: Request, _ frame: XiaomiFrame) {
        let refused = frame.status != XiaomiStatus.ok
        if refused { trace(String(format: "%02X refused, status %02X", frame.opcode, frame.status)) }
        switch frame.opcode {
        case XiaomiOpcode.authChallenge:
            guard !refused else { return }
            let expected = XiaomiRequest.authChallenge(XiaomiAuthentication.response(to: challenge))
            // The vendor app checks this; Gadgetbridge doesn't. A mismatch is
            // only logged, so a model with another transform still connects.
            if frame.payload != expected { trace("the earbuds' answer to our challenge differs from ours; continuing") }
        case XiaomiOpcode.getDeviceInfo:
            if !refused { apply(deviceInfo: XiaomiReply.attributes(frame.payload)) }
        case XiaomiOpcode.getRunInfo:
            if !refused { apply(runInfo: XiaomiReply.attributes(frame.payload)) }
        case XiaomiOpcode.getConfig:
            if !refused { apply(configs: XiaomiReply.configs(frame.payload)) }
        case XiaomiOpcode.setDeviceInfo, XiaomiOpcode.setConfig:
            if isNoiseWrite(request) {
                noiseWriteAnswered(refused: refused)
            } else if refused {
                snapshot.lastError = "The earbuds refused the change."
            }
        default:
            break
        }
    }

    /// Follow-ups once a request is answered (or dropped, response nil).
    private func requestFinished(_ request: Request, response: XiaomiFrame?) {
        switch request.opcode {
        case XiaomiOpcode.authChallenge:
            guard response != nil else {
                snapshot.isConnecting = false
                snapshot.lastError = "The earbuds didn't answer. If the Xiaomi Earbuds app is open on your phone, close it."
                return
            }
            self.request(XiaomiOpcode.authConfirm, XiaomiRequest.authConfirm, retries: timing.handshakeRetries)
        case XiaomiOpcode.authConfirm:
            ourConfirmAnswered = true
            if budsConfirmed {
                completeHandshake()
            } else {
                authTimer?.cancel()
                authTimer = scheduler.schedule(after: timing.authWait) { [weak self] in
                    self?.trace("the earbuds didn't confirm in turn; going on")
                    self?.completeHandshake()
                }
            }
        case XiaomiOpcode.setDeviceInfo, XiaomiOpcode.setConfig:
            if response == nil, isNoiseWrite(request) { noiseWriteAnswered(refused: false) }
            // An accepted write is not proof (the firmware acknowledges
            // writes it then ignores [C]): read the setting back.
            readBack(request)
        default:
            break
        }
    }

    private func readBack(_ request: Request) {
        if request.opcode == XiaomiOpcode.setDeviceInfo {
            if unansweredNoiseWrites == 0 || !isNoiseWrite(request) { requestRunInfo() }
            return
        }
        let ids = XiaomiReply.configs(request.payload).map { $0.id }
        if ids.contains(XiaomiConfigID.noiseLevel), unansweredNoiseWrites > 0 { return }
        if !ids.isEmpty { self.request(XiaomiOpcode.getConfig, XiaomiRequest.getConfig(ids)) }
        if ids.contains(XiaomiConfigID.noiseLevel) { requestRunInfo() }
    }

    private func isNoiseWrite(_ request: Request) -> Bool {
        switch request.opcode {
        case XiaomiOpcode.setDeviceInfo:
            return request.payload.count >= 2 && request.payload[1] == XiaomiRunAttribute.setNoiseMode
        case XiaomiOpcode.setConfig:
            // Only the noise-cancelling level; the transparency style is an extra.
            return XiaomiReply.configs(request.payload).contains {
                $0.id == XiaomiConfigID.noiseLevel && $0.value.first == XiaomiNoiseMode.noiseCancelling
            }
        default:
            return false
        }
    }

    private func noiseWriteAnswered(refused: Bool) {
        unansweredNoiseWrites = max(unansweredNoiseWrites - 1, 0)
        if refused {
            snapshot.lastError = "The earbuds refused the noise-control change."
            if unansweredNoiseWrites == 0, let previous = noiseBeforeWrite {
                snapshot.noiseControl?.current = previous
            }
        } else if unansweredNoiseWrites == 0 {
            snapshot.lastError = nil
        }
    }

    private func handleCommand(_ frame: XiaomiFrame) {
        switch frame.opcode {
        case XiaomiOpcode.authChallenge:
            guard frame.payload.count >= 1 + XiaomiAuthentication.blockSize else {
                trace("the earbuds' challenge is too short; ignored")
                return
            }
            let theirs = Array(frame.payload[1...XiaomiAuthentication.blockSize])
            write(.response(to: frame, XiaomiRequest.authChallenge(XiaomiAuthentication.response(to: theirs))))
        case XiaomiOpcode.authConfirm:
            write(.response(to: frame, XiaomiRequest.authConfirmResponse))
            budsConfirmed = true
            if ourConfirmAnswered { completeHandshake() }
        case XiaomiOpcode.reportStatus:
            write(.response(to: frame))
            apply(status: XiaomiReply.attributes(frame.payload))
        case XiaomiOpcode.notifyConfig:
            write(.response(to: frame))
            apply(configs: XiaomiReply.configs(frame.payload))
        default:
            if frame.type == XiaomiFrameType.budsNotify {
                // Every notification is acknowledged [G K]; this one isn't decoded.
                write(.response(to: frame))
            }
            trace(String(format: "command %02X from the earbuds not handled", frame.opcode))
        }
    }

    // MARK: Applying state

    private func apply(model newModel: XiaomiModel) {
        model = newModel
        snapshot.modelName = newModel.name
        snapshot.form = .earbuds
        if newModel.hasNoiseControl {
            snapshot.noiseControl = HeadsetNoiseControlState(options: newModel.noiseOptions,
                                                             current: snapshot.noiseControl?.current)
            if let mode = lastNoiseMode { apply(noiseMode: mode) }
        } else {
            snapshot.noiseControl = nil
        }
        if newModel.equalizerPresets.isEmpty {
            snapshot.equalizer = nil
        } else {
            snapshot.equalizer = HeadsetEqualizerState(presets: newModel.equalizerPresets,
                                                       currentID: snapshot.equalizer?.currentID)
        }
        rebuildExtras()
    }

    private func apply(deviceInfo attributes: [XiaomiAttribute]) {
        for attribute in attributes {
            switch attribute.type {
            case XiaomiDeviceInfoAttribute.firmware:
                if let version = XiaomiReply.firmware(attribute.value) { snapshot.firmwareVersion = version }
            case XiaomiDeviceInfoAttribute.vendorProduct:
                guard let ids = XiaomiReply.vendorProduct(attribute.value) else { continue }
                apply(productID: ids.product)
            case XiaomiDeviceInfoAttribute.batteries:
                apply(batteries: attribute.value)
            default:
                break
            }
        }
    }

    /// A PID the table knows names the model, even over the Bluetooth name;
    /// an unknown one keeps the name's match (most PIDs aren't in a source).
    private func apply(productID id: UInt16) {
        guard productID != id else { return }
        productID = id
        if let known = XiaomiModelCatalog.model(productID: id) {
            if known != model {
                apply(model: known)
                trace(String(format: "PID %04X: %@", id, known.name))
                if snapshot.isHandshakeComplete { requestSettings() }
            }
        } else if model == nil {
            trace(String(format: "PID %04X is not in the model table: battery only", id))
        }
    }

    private func apply(runInfo attributes: [XiaomiAttribute]) {
        for attribute in attributes {
            guard let byte = attribute.value.first else { continue }
            switch attribute.type {
            case XiaomiRunAttribute.noiseMode:
                apply(noiseMode: byte)
            case XiaomiRunAttribute.inEarDetection:
                guard model?.hasInEarDetection == true, byte <= 1 else { continue }
                settingValues[XiaomiSetting.inEarDetection] = .toggle(byte == 0)
                rebuildExtras()
            default:
                break
            }
        }
    }

    private func apply(status attributes: [XiaomiAttribute]) {
        for attribute in attributes {
            switch attribute.type {
            case XiaomiStatusType.batteries:
                apply(batteries: attribute.value)
            case XiaomiStatusType.noiseMode:
                if let byte = attribute.value.first { apply(noiseMode: byte) }
            default:
                break
            }
        }
    }

    private func apply(configs: [XiaomiConfig]) {
        guard let model = model else { return }
        for config in configs {
            switch config.id {
            case XiaomiConfigID.equalizerPreset:
                if let id = config.value.first, snapshot.equalizer != nil { snapshot.equalizer?.currentID = id }
            case XiaomiConfigID.noiseLevel:
                guard config.value.count >= 2 else { continue }
                apply(noiseLevelMode: config.value[0], level: config.value[1], model: model)
            default:
                guard let item = model.switches.first(where: { $0.configID == config.id }),
                      let on = XiaomiReply.flag(config.value) else { continue }
                settingValues[item.settingID] = .toggle(on)
                rebuildExtras()
            }
        }
    }

    /// Config 0x0B: the mode in force and its level.
    private func apply(noiseLevelMode mode: UInt8, level: UInt8, model: XiaomiModel) {
        if mode == XiaomiNoiseMode.noiseCancelling, model.noiseLevel(forValue: level) != nil {
            lastNoiseCancellingLevel = level
        }
        if let style = model.transparencyStyle, mode == style.mode, let option = style.option(value: level) {
            settingValues[style.settingID] = .choice(id: option.id, options: style.choiceOptions)
            rebuildExtras()
        }
        if model.hasNoiseControl { apply(noiseMode: mode) }
    }

    private func apply(batteries value: [UInt8]) {
        guard let parts = XiaomiReply.batteries(value) else { return }
        batteryReported = true
        snapshot.batteries.left = parts.left
        snapshot.batteries.right = parts.right
        snapshot.batteries.chargingCase = parts.chargingCase
    }

    private func apply(noiseMode mode: UInt8) {
        lastNoiseMode = mode
        guard unansweredNoiseWrites == 0 else {
            trace("noise report ignored: a change is on its way")
            return
        }
        guard let model = model, model.hasNoiseControl else { return }
        guard let selection = selection(forMode: mode, model: model) else {
            trace(String(format: "noise mode %02X not known", mode))
            return
        }
        noiseReported = true
        snapshot.noiseControl?.current = selection
    }

    private func selection(forMode mode: UInt8, model: XiaomiModel) -> HeadsetNoiseSelection? {
        switch mode {
        case XiaomiNoiseMode.off: return .off
        case XiaomiNoiseMode.transparency: return .transparency
        case XiaomiNoiseMode.noiseCancelling:
            let level = lastNoiseCancellingLevel.flatMap { model.noiseLevel(forValue: $0) }
            return HeadsetNoiseSelection(.noiseCancelling, level: level)
        default: return nil
        }
    }

    private func reportedNoise() -> HeadsetNoiseSelection? {
        guard let mode = lastNoiseMode, let model = model else { return nil }
        return selection(forMode: mode, model: model)
    }

    /// What the pills show for a choice: plain noise cancelling keeps the
    /// level the buds last reported (they return to it).
    private func displayed(_ selection: HeadsetNoiseSelection) -> HeadsetNoiseSelection {
        guard selection == .noiseCancelling, let model = model,
              let level = lastNoiseCancellingLevel.flatMap({ model.noiseLevel(forValue: $0) }) else { return selection }
        return HeadsetNoiseSelection(.noiseCancelling, level: level)
    }

    private static func modeByte(_ mode: HeadsetNoiseMode) -> UInt8 {
        switch mode {
        case .off: return XiaomiNoiseMode.off
        case .transparency: return XiaomiNoiseMode.transparency
        case .noiseCancelling, .adaptive: return XiaomiNoiseMode.noiseCancelling
        }
    }

    /// The extras the buds reported, in the model's order.
    private func rebuildExtras() {
        guard let model = model else {
            snapshot.extras = []
            return
        }
        var extras: [HeadsetSetting] = []
        if let style = model.transparencyStyle, let value = settingValues[style.settingID] {
            extras.append(HeadsetSetting(id: style.settingID, title: style.title, page: .sound, value: value))
        }
        for item in model.switches {
            if let value = settingValues[item.settingID] {
                extras.append(HeadsetSetting(id: item.settingID, title: item.title, page: item.page, value: value))
            }
        }
        if model.hasInEarDetection, let value = settingValues[XiaomiSetting.inEarDetection] {
            extras.append(HeadsetSetting(id: XiaomiSetting.inEarDetection, title: "In-Ear Detection",
                                         page: .controls, value: value))
        }
        snapshot.extras = extras
    }

    // MARK: Ready

    private func checkReady() {
        guard snapshot.isHandshakeComplete, !hasAnnouncedReady, batteryReported else { return }
        if model?.hasNoiseControl == true && !noiseReported { return }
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
        ourConfirmAnswered = false
        budsConfirmed = false
    }

    private func cancelTimers() {
        for timer in [replyTimer, settleTimer, authTimer, readyTimer, refreshTimer] { timer?.cancel() }
        replyTimer = nil
        settleTimer = nil
        authTimer = nil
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
