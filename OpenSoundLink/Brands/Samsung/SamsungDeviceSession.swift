//
//  SamsungDeviceSession.swift
//  OpenSoundLink
//
//  Everything that happens on the Galaxy Buds control channel, independent
//  of IOBluetooth, in the style of the Sony, OPPO and Nothing sessions:
//  handshake, model lookup, status, queued user intents (sent after the next
//  handshake when the channel is closed), one write in flight with retries,
//  pushes, and the "ready" moment for the HUD.
//
//  The buds push their extended status (`0x61`) when the channel opens and
//  their status (`0x60`) on every change; an empty `0x61` asks for it again
//  (BudsLink). The first extended status completes the handshake, and the
//  session answers it with MANAGER_INFO, as the vendor app does. A write is
//  answered by an acknowledgement (`0x42 <id> <value in force>`), a response
//  (`0x51 <id> <result>`) or the matching push (`0x77` for `0x78`…). This
//  session sends one write at a time and resends it after `replyTimeout`, at
//  most `maxRetries` times (the writes set a value, so a resend is harmless).
//
//  Ported from GalaxyBudsClient (github.com/timschneeb/GalaxyBudsClient,
//  GPL-3.0), with BudsLink (GPL-3.0), QuickBuds (GPL-3.0) and Gadgetbridge
//  (AGPL-3.0, documentation only) as cross-checks; SamsungProtocol.swift and
//  docs/multi-brand.md section 1d credit them.
//
//  Implements `HeadsetDriver`; HeadsetController starts it for Galaxy Buds.
//  Foundation-only; tested against FakeGalaxyBuds. Not thread-safe: main
//  thread.
//

import Foundation

/// Something the user asked for, resolved to bytes at send time.
enum SamsungIntent: Equatable {
    case setNoiseControl(HeadsetNoiseSelection)
    case setEqualizerPreset(UInt8)
    case setTouchLock(Bool)
    case refreshStatus

    /// Intents with the same key replace each other while queued.
    var coalescingKey: String {
        switch self {
        case .setNoiseControl: return "noise"
        case .setEqualizerPreset: return "equalizer"
        case .setTouchLock: return "touchLock"
        case .refreshStatus: return "refresh"
        }
    }
}

/// Ids of the extras this driver lists.
enum SamsungSetting {
    static let touchLock = "samsung.touchLock"
}

final class SamsungDeviceSession: HeadsetDriver {

    struct Timing {
        var replyTimeout: TimeInterval = 1.0
        var maxRetries = 2
        /// Retries of the status request, which the buds may leave to their
        /// own push.
        var statusRetries = 1
        /// Pause between the channel opening and asking for the status.
        /// 0 = at once.
        var settleDelay: TimeInterval = 0
        /// Announce the connection at the latest this long after the handshake.
        var readyTimeout: TimeInterval = 2.0
        /// Ask for the status again this often. 0 = never.
        var refreshInterval: TimeInterval = 0
        /// If the buds send nothing this long after the channel opens, report
        /// a silent link (the adapter tries the next service). 0 = don't check.
        var silentLinkTimeout: TimeInterval = 0
        /// Stop showing "Connecting…" if the transport never reports back.
        var openTimeout: TimeInterval = 60

        /// The buds push their status on connect, so the 300 ms pause only
        /// keeps our request from racing it, as the Sony and OPPO sessions
        /// wait. They push every change, so the 5-minute status request only
        /// keeps the channel from idling. Sources disagree on the service of
        /// the Buds2 and later (GalaxyBudsClient: Samsung's; Gadgetbridge:
        /// SPP), so a link that stays silent for 8 s moves on to the next.
        static var live: Timing {
            var timing = Timing()
            timing.settleDelay = 0.3
            timing.refreshInterval = 300
            timing.silentLinkTimeout = 8
            return timing
        }
    }

    // MARK: HeadsetDriver

    let brand: HeadsetBrand = .samsung
    var transportKind: HeadsetTransportKind { .rfcomm(serviceUUIDs: SamsungProtocol.serviceCandidates) }

    var onSnapshotChange: ((HeadsetSnapshot) -> Void)?
    var onReady: (() -> Void)?
    var log: ((String) -> Void)?
    var onSilentLink: (() -> Void)?

    private(set) var snapshot: HeadsetSnapshot {
        didSet { if snapshot != oldValue { onSnapshotChange?(snapshot) } }
    }

    // MARK: Learned from the buds

    private(set) var model: SamsungModel?
    /// The revision of the last extended status (gates charging).
    private(set) var statusRevision: Int?

    // MARK: Private state

    private struct Request {
        var id: UInt8
        var payload: [UInt8]
        var attempts = 0
        var retries: Int
        /// false = sent and forgotten (MANAGER_INFO).
        var awaitsReply: Bool
    }

    private weak var transport: HeadsetTransport?
    private let scheduler: HeadsetScheduler
    private let timing: Timing
    private let parser = SamsungStreamParser()

    private var queue: [Request] = []
    private var inFlight: Request?
    private var pendingIntents: [SamsungIntent] = []
    private var isOpening = false
    private var receivedAnyByte = false
    private var sentManagerInfo = false

    /// Noise writes not yet answered: reports arriving meanwhile predate the
    /// change, so the shown choice waits for the answers.
    private var unansweredNoiseWrites = 0
    private var reportedNoiseMode: UInt8?
    private var reportedAmbientOn: Bool?
    private var reportedNoiseReductionOn: Bool?
    private var reportedNoiseLevel: UInt8?
    private var reportedEqualizer: UInt8?
    private var reportedTouchLock: Bool?
    private var hasAnnouncedReady = false

    private var replyTimer: HeadsetCancellable?
    private var settleTimer: HeadsetCancellable?
    private var readyTimer: HeadsetCancellable?
    private var refreshTimer: HeadsetCancellable?
    private var silentTimer: HeadsetCancellable?
    private var openWatchdog: HeadsetCancellable?

    // MARK: Init

    /// `serviceUUIDs`: the device's cached SDP service UUIDs; the device-id
    /// service among them names the model even after the buds are renamed.
    init(deviceName: String,
         serviceUUIDs: [String] = [],
         transport: HeadsetTransport,
         scheduler: HeadsetScheduler = HeadsetMainQueueScheduler(),
         timing: Timing = Timing()) {
        self.transport = transport
        self.scheduler = scheduler
        self.timing = timing
        self.snapshot = HeadsetSnapshot(brand: .samsung, deviceName: deviceName)
        snapshot.form = .earbuds
        parser.onProblem = { [weak self] problem in self?.trace("framing: \(problem)") }
        if let known = SamsungModelCatalog.model(deviceName: deviceName, serviceUUIDs: serviceUUIDs) {
            apply(model: known)
        } else if let id = SamsungProtocol.deviceID(in: serviceUUIDs) {
            trace(String(format: "device id %04X is not in the model table: noise control and EQ stay hidden", id))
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
        if timing.silentLinkTimeout > 0 {
            silentTimer = scheduler.schedule(after: timing.silentLinkTimeout) { [weak self] in
                guard let self = self, self.snapshot.isChannelOpen, !self.receivedAnyByte else { return }
                self.trace("no data from the buds on this service")
                self.snapshot.lastError = "The earbuds didn't answer on this connection."
                self.onSilentLink?()
            }
        }
        if timing.settleDelay > 0 {
            trace("channel open; status request in \(Int(timing.settleDelay * 1000)) ms")
            settleTimer = scheduler.schedule(after: timing.settleDelay) { [weak self] in
                guard let self = self, self.snapshot.isChannelOpen else { return }
                self.settleTimer = nil
                self.startHandshake()
            }
        } else {
            trace("channel open; status request")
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
        guard !bytes.isEmpty else { return }
        receivedAnyByte = true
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
        guard settingID == SamsungSetting.touchLock, case .toggle(let locked) = value else {
            trace("user: setting \(settingID) not known; ignored")
            return
        }
        guard model?.hasTouchLock ?? false else {
            trace("user: touch lock not offered by this model; ignored")
            return
        }
        trace("user: touch lock -> \(locked)")
        showTouchLock(locked)
        perform(.setTouchLock(locked))
    }

    /// Intents waiting for the channel (for tests and diagnostics).
    var queuedIntents: [SamsungIntent] { pendingIntents }

    private func perform(_ intent: SamsungIntent) {
        if snapshot.isHandshakeComplete, transport?.isOpen == true {
            send(intent)
        } else {
            enqueue(intent)
            ensureChannelOpen()
        }
    }

    private func enqueue(_ intent: SamsungIntent) {
        pendingIntents.removeAll { $0.coalescingKey == intent.coalescingKey }
        pendingIntents.append(intent)
    }

    private func send(_ intent: SamsungIntent) {
        switch intent {
        case .setNoiseControl(let selection):
            let writes = noiseWrites(for: selection)
            guard !writes.isEmpty else {
                trace("noise control \(Self.describe(selection)): this model's values are not known; not sent")
                return
            }
            unansweredNoiseWrites += writes.count
            for write in writes { request(write) }
        case .setEqualizerPreset(let id):
            guard let model = model, model.layout.equalizerOffset != nil else {
                trace("EQ: this model's presets are not known; not sent")
                return
            }
            guard model.equalizerPresets.contains(where: { $0.id == id }) else {
                trace("EQ preset \(id) is not one of \(model.name)'s; not sent")
                snapshot.equalizer?.currentID = reportedEqualizer
                return
            }
            request(SamsungRequest.setEqualizer(id))
        case .setTouchLock(let locked):
            guard model?.hasTouchLock ?? false else { return }
            request(SamsungRequest.lockTouchpad(locked))
        case .refreshStatus:
            requestStatus()
        }
    }

    /// The writes that select `selection` on this model, in order.
    private func noiseWrites(for selection: HeadsetNoiseSelection) -> [(UInt8, [UInt8])] {
        guard let model = model, model.noiseOptions.contains(selection) else { return [] }
        switch model.noise {
        case .none:
            return []
        case .ambientToggle:
            return [SamsungRequest.setAmbientMode(selection.mode == .transparency)]
        case .noiseReductionToggle:
            return [SamsungRequest.setNoiseReduction(selection.mode == .noiseCancelling)]
        case .modes:
            switch selection.mode {
            case .off: return [SamsungRequest.setNoiseControls(SamsungNoiseValue.off)]
            case .transparency: return [SamsungRequest.setNoiseControls(SamsungNoiseValue.ambientSound)]
            case .adaptive: return [SamsungRequest.setNoiseControls(SamsungNoiseValue.adaptive)]
            case .noiseCancelling:
                var writes = [SamsungRequest.setNoiseControls(SamsungNoiseValue.noiseReduction)]
                switch selection.level {
                case .light?: writes.append(SamsungRequest.setNoiseReductionLevel(SamsungNoiseLevelValue.low))
                case .deep?: writes.append(SamsungRequest.setNoiseReductionLevel(SamsungNoiseLevelValue.high))
                default: break
                }
                return writes
            }
        }
    }

    /// What to show for a choice before the buds confirm it: plain noise
    /// cancelling keeps the level the buds last reported.
    private func displayed(_ selection: HeadsetNoiseSelection) -> HeadsetNoiseSelection {
        guard selection == .noiseCancelling, model?.hasNoiseLevels == true,
              let level = reportedNoiseLevel.flatMap(Self.level(forReport:)) else { return selection }
        return HeadsetNoiseSelection(.noiseCancelling, level: level)
    }

    // MARK: Handshake and status

    /// Asks for the extended status unless the buds already pushed it.
    private func startHandshake() {
        guard !snapshot.isHandshakeComplete else { return }
        request(SamsungRequest.extendedStatus(), retries: timing.statusRetries)
    }

    private func completeHandshake() {
        guard !snapshot.isHandshakeComplete else { return }
        snapshot.isHandshakeComplete = true
        snapshot.isConnecting = false
        trace("handshake complete: model \(model?.name ?? "not in the table"), status revision "
              + (statusRevision.map(String.init) ?? "unknown"))
        if !sentManagerInfo {
            sentManagerInfo = true
            request(SamsungRequest.managerInfo(), awaitsReply: false)
        }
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
        guard !isPending(SamsungMessage.extendedStatus) else { return }
        request(SamsungRequest.extendedStatus(), retries: timing.statusRetries)
    }

    private func scheduleRefresh() {
        refreshTimer?.cancel()
        guard timing.refreshInterval > 0 else { return }
        refreshTimer = scheduler.schedule(after: timing.refreshInterval) { [weak self] in
            guard let self = self, self.snapshot.isHandshakeComplete else { return }
            self.requestStatus()
            self.scheduleRefresh()
        }
    }

    // MARK: Request queue (one in flight)

    private func request(_ message: (UInt8, [UInt8]), retries: Int? = nil, awaitsReply: Bool = true) {
        queue.append(Request(id: message.0, payload: message.1, retries: retries ?? timing.maxRetries,
                             awaitsReply: awaitsReply))
        sendNextIfIdle()
    }

    private func isPending(_ id: UInt8) -> Bool {
        inFlight?.id == id || queue.contains { $0.id == id }
    }

    private func sendNextIfIdle() {
        while inFlight == nil, snapshot.isChannelOpen, !queue.isEmpty {
            let next = queue.removeFirst()
            transmit(next)
            if next.awaitsReply { inFlight = next }
        }
    }

    private func transmit(_ request: Request) {
        guard let transport = transport else { return }
        let bytes = SamsungFrame(id: request.id, payload: request.payload).encoded()
        let ok = transport.write(bytes)
        trace("TX \(Self.hex(bytes))\(ok ? "" : "  (write failed)")")
        guard request.awaitsReply else { return }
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
            trace(String(format: "no answer to 0x%02X; resending (%d)", current.id, current.attempts))
            transmit(current)
        } else {
            trace(String(format: "no answer to 0x%02X; dropped", current.id))
            inFlight = nil
            requestFinished(current.id, outcome: .dropped)
            sendNextIfIdle()
        }
    }

    /// Whether `frame` answers a request for `id`.
    private static func frame(_ frame: SamsungFrame, answers id: UInt8) -> Bool {
        switch frame.id {
        case id:
            return id == SamsungMessage.extendedStatus
        case SamsungMessage.acknowledgement, SamsungMessage.response:
            return frame.payload.first == id
        default:
            return SamsungRequest.confirmingPush(for: id) == frame.id
        }
    }

    // MARK: Incoming frames

    private func handle(_ frame: SamsungFrame) {
        let answered = inFlight.map { Self.frame(frame, answers: $0.id) } ?? false
        if answered, let current = inFlight, Self.isNoiseWrite(current.id) {
            unansweredNoiseWrites = max(unansweredNoiseWrites - 1, 0)
        }
        decode(frame)
        if answered, let current = inFlight {
            replyTimer?.cancel()
            inFlight = nil
            let result = frame.id == SamsungMessage.response ? SamsungReply.response(frame.payload)?.result : nil
            let refused = result.map { $0 != 0 } ?? false
            requestFinished(current.id, outcome: refused ? .refused : .answered)
            sendNextIfIdle()
        }
    }

    private func decode(_ frame: SamsungFrame) {
        let payload = frame.payload
        switch frame.id {
        case SamsungMessage.extendedStatus:
            guard let status = SamsungReply.extendedStatus(payload, layout: model?.layout) else {
                trace("extended status too short (\(payload.count) bytes)")
                return
            }
            statusRevision = Int(status.revision)
            apply(status: status)
            completeHandshake()
        case SamsungMessage.statusUpdate:
            if let status = SamsungReply.status(payload, chargingFrom: model?.layout.chargingMinRevision,
                                                extendedRevision: statusRevision) {
                apply(status: status)
            }
        case SamsungMessage.acknowledgement:
            if let ack = SamsungReply.acknowledgement(payload) { apply(acknowledgement: ack.id, values: ack.values) }
        case SamsungMessage.response:
            if let response = SamsungReply.response(payload), response.result != 0 { refused(response.id, response.result) }
        case SamsungMessage.noiseControlsUpdate:
            if let mode = payload.first, isModes {
                reportedNoiseMode = mode
                showReportedNoise()
            }
        case SamsungMessage.ambientModeUpdated:
            if let on = payload.first, model?.noise == .ambientToggle {
                reportedAmbientOn = on == 1
                showReportedNoise()
            }
        case SamsungMessage.noiseReductionModeUpdate:
            if let on = payload.first, model?.noise == .noiseReductionToggle {
                reportedNoiseReductionOn = on == 1
                showReportedNoise()
            }
        case SamsungMessage.touchUpdated:
            if let locked = payload.first, model?.hasTouchLock == true {
                reportedTouchLock = locked == 1
                showTouchLock(locked == 1)
            }
        default:
            trace(String(format: "message %02X not handled", frame.id))
        }
    }

    /// An acknowledgement carries the value in force after the write, which
    /// may be the old one.
    private func apply(acknowledgement id: UInt8, values: [UInt8]) {
        guard let value = values.first else { return }
        switch id {
        case SamsungMessage.noiseControls where isModes:
            reportedNoiseMode = value
            showReportedNoise()
        case SamsungMessage.noiseReductionLevel where model?.hasNoiseLevels == true:
            reportedNoiseLevel = value
            showReportedNoise()
        case SamsungMessage.setNoiseReduction where model?.noise == .noiseReductionToggle:
            reportedNoiseReductionOn = value == 1
            showReportedNoise()
        case SamsungMessage.equalizer where model?.layout.equalizerOffset != nil:
            reportedEqualizer = value
            snapshot.equalizer?.currentID = value
        case SamsungMessage.lockTouchpad where model?.hasTouchLock == true:
            reportedTouchLock = value == 1
            showTouchLock(value == 1)
        default:
            break
        }
    }

    private func refused(_ id: UInt8, _ result: UInt8) {
        trace(String(format: "write 0x%02X refused, result %02X", id, result))
        switch id {
        case _ where Self.isNoiseWrite(id):
            snapshot.lastError = "The earbuds refused the noise-control change."
            showReportedNoise()
        case SamsungMessage.equalizer:
            snapshot.lastError = "The earbuds refused the EQ change."
            snapshot.equalizer?.currentID = reportedEqualizer
        case SamsungMessage.lockTouchpad:
            snapshot.lastError = "The earbuds refused the touch-lock change."
            if let locked = reportedTouchLock { showTouchLock(locked) }
        default:
            break
        }
    }

    private enum Outcome {
        case answered
        case refused
        case dropped
    }

    /// Follow-ups once a request is answered, refused or dropped (a refusal
    /// was already shown by `refused(_:_:)`).
    private func requestFinished(_ id: UInt8, outcome: Outcome) {
        switch (id, outcome) {
        case (SamsungMessage.extendedStatus, .dropped):
            // No status after the retries: carry on with what the model
            // table says, so queued changes still go out.
            if !snapshot.isHandshakeComplete {
                trace("no extended status; continuing without it")
                completeHandshake()
            }
        case (_, .dropped) where Self.isNoiseWrite(id):
            unansweredNoiseWrites = max(unansweredNoiseWrites - 1, 0)
            showReportedNoise()
        case (_, .answered) where Self.isNoiseWrite(id):
            if unansweredNoiseWrites == 0 { snapshot.lastError = nil }
        case (SamsungMessage.equalizer, .dropped):
            snapshot.equalizer?.currentID = reportedEqualizer
        case (SamsungMessage.lockTouchpad, .dropped):
            if let locked = reportedTouchLock { showTouchLock(locked) }
        default:
            break
        }
    }

    private static func isNoiseWrite(_ id: UInt8) -> Bool {
        [SamsungMessage.noiseControls, SamsungMessage.setAmbientMode, SamsungMessage.setNoiseReduction,
         SamsungMessage.noiseReductionLevel].contains(id)
    }

    private var isModes: Bool {
        if case .modes? = model?.noise { return true }
        return false
    }

    // MARK: Applying state

    private func apply(model newModel: SamsungModel) {
        model = newModel
        snapshot.modelName = newModel.name
        let options = newModel.noiseOptions
        snapshot.noiseControl = options.isEmpty ? nil : HeadsetNoiseControlState(options: options, current: nil)
        snapshot.equalizer = newModel.layout.equalizerOffset == nil
            ? nil : HeadsetEqualizerState(presets: newModel.equalizerPresets, currentID: nil)
    }

    private func apply(status: SamsungStatus) {
        let batteries = snapshot.batteries
        func battery(_ raw: UInt8, placement: UInt8, charging: Bool?, previous: HeadsetBattery?) -> HeadsetBattery? {
            guard placement != SamsungPlacement.disconnected, let level = SamsungStatus.battery(raw) else { return nil }
            return HeadsetBattery(level: level, isCharging: charging ?? previous?.isCharging ?? false)
        }
        snapshot.batteries.left = battery(status.leftRaw, placement: status.leftPlacement,
                                          charging: status.charging?.left, previous: batteries.left)
        snapshot.batteries.right = battery(status.rightRaw, placement: status.rightPlacement,
                                           charging: status.charging?.right, previous: batteries.right)
        // The case reports only while it can (lid open, near the buds): keep
        // the last level otherwise.
        if let level = SamsungStatus.battery(status.caseRaw) {
            snapshot.batteries.chargingCase = HeadsetBattery(
                level: level, isCharging: status.charging?.chargingCase ?? batteries.chargingCase?.isCharging ?? false)
        }
        let wear = HeadsetWearState(leftInEar: SamsungPlacement.inEar(status.leftPlacement),
                                    rightInEar: SamsungPlacement.inEar(status.rightPlacement))
        snapshot.wear = wear.leftInEar == nil && wear.rightInEar == nil ? nil : wear

        if let mode = status.noiseMode, isModes { reportedNoiseMode = mode }
        if let on = status.ambientOn, model?.noise == .ambientToggle { reportedAmbientOn = on }
        if let on = status.noiseReductionOn, model?.noise == .noiseReductionToggle { reportedNoiseReductionOn = on }
        if let level = status.noiseLevel, model?.hasNoiseLevels == true { reportedNoiseLevel = level }
        showReportedNoise()
        if let eq = status.equalizer, snapshot.equalizer != nil {
            reportedEqualizer = eq
            snapshot.equalizer?.currentID = eq
        }
        if let locked = status.touchLocked, model?.hasTouchLock == true {
            reportedTouchLock = locked
            showTouchLock(locked)
        }
    }

    /// Shows what the buds last reported, unless a change is on its way.
    private func showReportedNoise() {
        guard unansweredNoiseWrites == 0 else {
            trace("noise report held: a change is on its way")
            return
        }
        guard let model = model, snapshot.noiseControl != nil, let selection = reportedNoise(model) else { return }
        snapshot.noiseControl?.current = selection
    }

    private func reportedNoise(_ model: SamsungModel) -> HeadsetNoiseSelection? {
        switch model.noise {
        case .none:
            return nil
        case .ambientToggle:
            return reportedAmbientOn.map { $0 ? .transparency : .off }
        case .noiseReductionToggle:
            return reportedNoiseReductionOn.map { $0 ? .noiseCancelling : .off }
        case .modes(let adaptive):
            guard let mode = reportedNoiseMode else { return nil }
            switch mode {
            case SamsungNoiseValue.off: return .off
            case SamsungNoiseValue.ambientSound: return .transparency
            case SamsungNoiseValue.adaptive where adaptive: return .adaptive
            case SamsungNoiseValue.noiseReduction:
                return displayed(.noiseCancelling)
            default:
                trace(String(format: "noise mode %02X not in %@'s table", mode, model.name))
                return nil
            }
        }
    }

    private static func level(forReport value: UInt8) -> HeadsetNoiseLevel? {
        switch value {
        case SamsungNoiseLevelValue.low: return .light
        case SamsungNoiseLevelValue.high: return .deep
        default: return nil
        }
    }

    private func showTouchLock(_ locked: Bool) {
        let setting = HeadsetSetting(id: SamsungSetting.touchLock, title: "Lock touch controls",
                                     page: .controls, value: .toggle(locked))
        if let index = snapshot.extras.firstIndex(where: { $0.id == SamsungSetting.touchLock }) {
            snapshot.extras[index] = setting
        } else {
            snapshot.extras.append(setting)
        }
    }

    // MARK: Ready

    private func checkReady() {
        guard snapshot.isHandshakeComplete, !hasAnnouncedReady, !snapshot.batteries.isEmpty else { return }
        if snapshot.noiseControl != nil && snapshot.noiseControl?.current == nil { return }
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
        receivedAnyByte = false
        sentManagerInfo = false
    }

    private func cancelTimers() {
        for timer in [replyTimer, settleTimer, readyTimer, refreshTimer, silentTimer] { timer?.cancel() }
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
