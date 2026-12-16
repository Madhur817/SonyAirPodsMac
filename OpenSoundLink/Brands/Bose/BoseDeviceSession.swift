//
//  BoseDeviceSession.swift
//  OpenSoundLink
//
//  Everything that happens on a Bose headset's BMAP channel, independent of
//  IOBluetooth, in the style of the other brands' sessions: handshake,
//  model lookup, status reads, queued user intents (sent after the next
//  handshake when the channel is closed), one request in flight with
//  retries, updates the headset sends on its own, and the "ready" moment
//  for the HUD.
//
//  BMAP has no sequence numbers: a reply is the frame at the request's
//  address with a reply operator (Status, Error, Result, Processing). The
//  session sends one request at a time, as the open clients do. A request
//  with no reply is resent after `replyTimeout`, at most `maxRetries` times,
//  then dropped. Status frames at other addresses are updates (the mode
//  records of a listing, a mode change from the headset's button).
//
//  Protocol facts from based-connect, bose-rfcomm, bosectl and BoseBar;
//  BoseProtocol.swift and docs/multi-brand.md credit them.
//
//  Implements `HeadsetDriver`; HeadsetController starts it for Bose
//  headphones. Foundation-only; tested against FakeBoseHeadset. Not
//  thread-safe: main thread.
//

import Foundation

/// Something the user asked for, resolved to bytes at send time (the values
/// depend on the model, learned in the handshake).
enum BoseIntent: Equatable {
    case setNoiseControl(HeadsetNoiseSelection)
    /// Switch to an audio mode by index (Quiet, Aware or a user's mode).
    case setMode(UInt8)
    /// The NC 700's scale, as shown: 0 cancels least, `steps − 1` most.
    case setNoiseCancellingLevel(Int)
    case setEqualizerBand(band: UInt8, value: Int)
    case setAutoOff(minutes: UInt8)
    case setVoicePrompts(Bool)
    case refreshStatus

    /// Intents with the same key replace each other while queued. A noise
    /// choice and a mode switch both pick the current mode.
    var coalescingKey: String {
        switch self {
        case .setNoiseControl, .setMode: return "mode"
        case .setNoiseCancellingLevel: return "cnc"
        case .setEqualizerBand(let band, _): return "eq\(band)"
        case .setAutoOff: return "autoOff"
        case .setVoicePrompts: return "voicePrompts"
        case .refreshStatus: return "refresh"
        }
    }
}

final class BoseDeviceSession: HeadsetDriver {

    struct Timing {
        var replyTimeout: TimeInterval = 1.0
        var maxRetries = 2
        /// Retries of the handshake's version query.
        var handshakeRetries = 1
        /// Pause between the channel opening and the handshake. 0 = at once.
        var settleDelay: TimeInterval = 0
        /// Announce the connection at the latest this long after the handshake.
        var readyTimeout: TimeInterval = 2.0
        /// Re-read the battery this often. 0 = never.
        var refreshInterval: TimeInterval = 0
        /// Stop showing "Connecting…" if the transport never reports back.
        var openTimeout: TimeInterval = 60

        /// BoseBar drops what a QuietComfort Headphones sends in the first
        /// 500 ms after the channel opens; the handshake waits that long. No
        /// source says the headset pushes battery changes, so it is re-read
        /// every minute, as Sony's is (which also keeps the channel busy).
        static var live: Timing {
            var timing = Timing()
            timing.settleDelay = 0.5
            timing.refreshInterval = 60
            return timing
        }
    }

    // MARK: HeadsetDriver

    let brand: HeadsetBrand = .bose
    /// SPP only: BMAP answers there on every model in the sources, and the
    /// vendor service is not the control channel (BoseProtocol).
    var transportKind: HeadsetTransportKind { .rfcomm(serviceUUIDs: [BoseProtocol.serialPortServiceUUID]) }

    var onSnapshotChange: ((HeadsetSnapshot) -> Void)?
    var onReady: (() -> Void)?
    var log: ((String) -> Void)?
    var onSilentLink: (() -> Void)?

    private(set) var snapshot: HeadsetSnapshot {
        didSet { if snapshot != oldValue { onSnapshotChange?(snapshot) } }
    }

    // MARK: Learned from the headset

    private(set) var bmapVersion: String?
    private(set) var productID: UInt16?
    private(set) var variant: UInt8?
    private(set) var model: BoseModel?

    // MARK: Setting ids

    static let noiseCancellingSettingID = "bose.noiseCancelling"
    static let autoOffSettingID = "bose.autoOff"
    static let voicePromptsSettingID = "bose.voicePrompts"
    static func equalizerSettingID(band: UInt8) -> String {
        switch band {
        case 0: return "bose.eq.bass"
        case 1: return "bose.eq.mid"
        case 2: return "bose.eq.treble"
        default: return "bose.eq.\(band)"
        }
    }

    // MARK: Private state

    private enum Completion {
        /// Get / SetGet: Status, Error or Result at the address.
        case reply
        /// A switch: Processing (the change follows as a Status) or Result.
        case accepted
        /// A listing: Processing, then records, then Result.
        case listing
    }

    private struct Request {
        var frame: BoseFrame
        var completion: Completion
        var attempts = 0
        var retries: Int
    }

    private weak var transport: HeadsetTransport?
    private let scheduler: HeadsetScheduler
    private let timing: Timing
    private let parser = BoseStreamParser()

    private var queue: [Request] = []
    private var inFlight: Request?
    private var pendingIntents: [BoseIntent] = []
    private var isOpening = false
    private var receivedSinceOpen = false

    private var anrLevel: UInt8?
    private var anrMask: UInt8?
    /// The level plain "Noise Cancelling" sends on the QC35: the last one used.
    private var lastANRCancellingLevel = BoseANRLevel.high
    private var cnc: BoseCNCState?
    private var equalizerBands: [BoseEqualizerBand] = []
    private var currentModeIndex: UInt8?
    private var modeRecords: [UInt8: BoseModeRecord] = [:]
    private var autoOffMinutes: UInt8?
    private var voicePromptFlags: UInt8?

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
        self.snapshot = HeadsetSnapshot(brand: .bose, deviceName: deviceName)
        snapshot.form = .overEar
        parser.onProblem = { [weak self] problem in self?.trace("framing: \(problem)") }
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
        resetLink()
        snapshot.isChannelOpen = false
        snapshot.isHandshakeComplete = false
        snapshot.isConnecting = false
    }

    func receive(_ bytes: [UInt8]) {
        trace("RX \(Self.hex(bytes))")
        // What arrives before the handshake starts is the headset's own
        // chatter after the channel opened (BoseBar drops it too).
        guard settleTimer == nil else { return }
        if !bytes.isEmpty { receivedSinceOpen = true }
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
            self.transportDidFailToOpen("The headphones didn't open their control channel. Try Reconnect.")
        }
        transport.openChannel()
    }

    func refreshStatus() { perform(.refreshStatus) }

    func setNoiseControl(_ selection: HeadsetNoiseSelection) {
        if let model = model, noiseValue(for: selection, model: model) == nil {
            trace("user: noise control \(Self.describe(selection)) not offered by \(model.name); ignored")
            return
        }
        trace("user: noise control -> \(Self.describe(selection))")
        if snapshot.noiseControl != nil {
            snapshot.noiseControl?.current = displayed(selection)
        }
        perform(.setNoiseControl(selection))
    }

    /// Bose has no EQ presets; the bands are extras.
    func setEqualizerPreset(id: UInt8) {
        trace("user: EQ preset \(id): Bose headphones have no presets; ignored")
    }

    func setSoundStyle(id: String) {
        guard let index = UInt8(id) else { return }
        trace("user: audio mode -> \(index)")
        if snapshot.soundStyle != nil { snapshot.soundStyle?.currentID = id }
        perform(.setMode(index))
    }

    func set(settingID: String, value: HeadsetSettingValue) {
        switch (settingID, value) {
        case (Self.noiseCancellingSettingID, .level(let level, _)):
            trace("user: noise cancelling level -> \(level)")
            updateExtra(settingID) { $0 = .level(level, range: Self.range(of: $0) ?? 0...10) }
            perform(.setNoiseCancellingLevel(level))
        case (Self.autoOffSettingID, .choice(let id, _)):
            guard let minutes = UInt8(id) else { return }
            trace("user: auto-off -> \(minutes) min")
            updateExtra(settingID) { if case .choice(_, let options) = $0 { $0 = .choice(id: id, options: options) } }
            perform(.setAutoOff(minutes: minutes))
        case (Self.voicePromptsSettingID, .toggle(let on)):
            trace("user: voice prompts -> \(on)")
            updateExtra(settingID) { $0 = .toggle(on) }
            perform(.setVoicePrompts(on))
        case (_, .level(let level, _)):
            guard let band = equalizerBands.first(where: { Self.equalizerSettingID(band: $0.band) == settingID }) else {
                trace("setting \(settingID) not known; ignored")
                return
            }
            let clamped = min(max(level, band.range.lowerBound), band.range.upperBound)
            trace("user: EQ band \(band.band) -> \(clamped)")
            updateExtra(settingID) { $0 = .level(clamped, range: band.range) }
            perform(.setEqualizerBand(band: band.band, value: clamped))
        default:
            trace("setting \(settingID) = \(value) not handled; ignored")
        }
    }

    /// Intents waiting for the channel (for tests and diagnostics).
    var queuedIntents: [BoseIntent] { pendingIntents }

    private func perform(_ intent: BoseIntent) {
        if snapshot.isHandshakeComplete, transport?.isOpen == true {
            send(intent)
        } else {
            enqueue(intent)
            ensureChannelOpen()
        }
    }

    private func enqueue(_ intent: BoseIntent) {
        pendingIntents.removeAll { $0.coalescingKey == intent.coalescingKey }
        pendingIntents.append(intent)
    }

    private func send(_ intent: BoseIntent) {
        switch intent {
        case .setNoiseControl(let selection):
            guard let model = model, let value = noiseValue(for: selection, model: model) else {
                trace("noise control \(Self.describe(selection)): this model's values are not known; not sent")
                return
            }
            switch model.noise {
            case .anr:
                if value != BoseANRLevel.off { lastANRCancellingLevel = value }
                request(BoseRequest.setANR(value))
            case .audioModes:
                request(BoseRequest.setMode(value), completion: .accepted)
            case .none, .cncSteps:
                break
            }
        case .setMode(let index):
            guard case .audioModes? = model?.noise else {
                trace("audio mode \(index): this model has no audio modes the driver knows; not sent")
                return
            }
            request(BoseRequest.setMode(index), completion: .accepted)
        case .setNoiseCancellingLevel(let level):
            guard model?.noise == .cncSteps else {
                trace("noise cancelling level: not offered by this model; not sent")
                return
            }
            let steps = cnc?.steps ?? 11
            let shown = min(max(level, 0), steps - 1)
            request(BoseRequest.setCNC(step: UInt8(steps - 1 - shown)))
        case .setEqualizerBand(let band, let value):
            guard model?.hasEqualizer == true else {
                trace("EQ: not offered by this model; not sent")
                return
            }
            request(BoseRequest.setEqualizer(band: band, value: value))
        case .setAutoOff(let minutes):
            guard model?.hasQC35Settings == true else { return }
            request(BoseRequest.setAutoOff(minutes: minutes))
        case .setVoicePrompts(let on):
            guard model?.hasQC35Settings == true, let flags = voicePromptFlags else {
                trace("voice prompts: the current setting isn't known yet; not sent")
                return
            }
            request(BoseRequest.setVoicePrompts(on, languageFlags: flags))
        case .refreshStatus:
            requestStatus()
        }
    }

    /// The byte a selection sends: the ANR level, or the mode index. Plain
    /// "Noise Cancelling" on the QC35 is the level used last (high at first).
    private func noiseValue(for selection: HeadsetNoiseSelection, model: BoseModel) -> UInt8? {
        guard noiseOptions(model).contains(selection) else { return nil }
        switch model.noise {
        case .anr:
            switch (selection.mode, selection.level) {
            case (.off, _): return BoseANRLevel.off
            case (.noiseCancelling, .deep?): return BoseANRLevel.high
            case (.noiseCancelling, .light?): return BoseANRLevel.low
            case (.noiseCancelling, nil): return lastANRCancellingLevel
            default: return nil
            }
        case .audioModes(let quiet, let aware):
            switch selection {
            case .noiseCancelling: return quiet
            case .transparency: return aware
            default: return nil
            }
        case .none, .cncSteps:
            return nil
        }
    }

    /// What the pills show for a selection (plain NC shows its level).
    private func displayed(_ selection: HeadsetNoiseSelection) -> HeadsetNoiseSelection {
        guard model?.noise == .anr, selection == .noiseCancelling else { return selection }
        return Self.anrSelection(lastANRCancellingLevel) ?? selection
    }

    // MARK: Handshake and status

    /// `00 01` BMAP version (the session opener) → `00 03` product id →
    /// `09 02` notifications where the model needs them → queued intents →
    /// status reads.
    private func startHandshake() {
        request(BoseRequest.bmapVersion(), retries: timing.handshakeRetries)
    }

    private func completeHandshake() {
        guard !snapshot.isHandshakeComplete else { return }
        snapshot.isHandshakeComplete = true
        snapshot.isConnecting = false
        let id = productID.map { String(format: "%04X", $0) } ?? "unknown"
        trace("handshake complete: product id \(id), model \(model?.name ?? "not in the table")")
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
        request(BoseRequest.battery())
        if let model = model {
            switch model.noise {
            case .anr: request(BoseRequest.anr())
            case .cncSteps: request(BoseRequest.cnc())
            case .audioModes: request(BoseRequest.listModes(), completion: .listing)
            case .none: break
            }
            if model.hasEqualizer { request(BoseRequest.equalizer()) }
            if model.hasQC35Settings {
                request(BoseRequest.autoOff())
                request(BoseRequest.voicePrompts())
            }
        }
        if snapshot.firmwareVersion == nil { request(BoseRequest.firmware()) }
    }

    private func scheduleRefresh() {
        refreshTimer?.cancel()
        guard timing.refreshInterval > 0 else { return }
        refreshTimer = scheduler.schedule(after: timing.refreshInterval) { [weak self] in
            guard let self = self, self.snapshot.isHandshakeComplete else { return }
            if !self.isPending(BoseFunction.battery) { self.request(BoseRequest.battery()) }
            self.scheduleRefresh()
        }
    }

    // MARK: Request queue (one in flight)

    private func request(_ frame: BoseFrame, completion: Completion = .reply, retries: Int? = nil) {
        queue.append(Request(frame: frame, completion: completion, retries: retries ?? timing.maxRetries))
        sendNextIfIdle()
    }

    private func isPending(_ address: BoseAddress) -> Bool {
        inFlight?.frame.address == address || queue.contains { $0.frame.address == address }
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
        armReplyTimer()
    }

    private func armReplyTimer() {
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
            trace("no reply to \(current.frame.address); resending (\(current.attempts))")
            transmit(current)
        } else {
            trace("no reply to \(current.frame.address); dropped")
            inFlight = nil
            requestFinished(current, reply: nil)
            sendNextIfIdle()
        }
    }

    // MARK: Incoming frames

    private func handle(_ frame: BoseFrame) {
        decode(frame)
        guard let current = inFlight, current.frame.address == frame.address else { return }
        let finished: Bool
        switch (current.completion, frame.op) {
        case (_, .error): finished = true
        case (.reply, .status), (.reply, .result): finished = true
        case (.accepted, .processing), (.accepted, .result): finished = true
        case (.listing, .result): finished = true
        case (.listing, .processing):
            // Accepted: the records follow. Give them their own timeout.
            armReplyTimer()
            finished = false
        default: finished = false
        }
        guard finished else { return }
        replyTimer?.cancel()
        inFlight = nil
        requestFinished(current, reply: frame)
        sendNextIfIdle()
    }

    /// Applies what a frame says, whether it answers a request or not.
    private func decode(_ frame: BoseFrame) {
        let payload = frame.payload
        if frame.op == .error {
            let code = BoseReply.errorCode(payload).map { String(format: "%02X", $0) } ?? "?"
            trace("\(frame.address) refused, error \(code)")
            return
        }
        // Status is a value; a headset's Set is an update; Result carries
        // the outcome of a switch. Processing and our own operators carry none.
        guard [.status, .set, .result].contains(frame.op) else { return }
        switch frame.address {
        case BoseFunction.bmapVersion:
            if let version = BoseReply.text(payload) { bmapVersion = version }
        case BoseFunction.productID:
            guard let reply = BoseReply.productID(payload) else { return }
            identify(productID: reply.id, variant: reply.variant)
        case BoseFunction.firmware:
            if let version = BoseReply.text(payload) { snapshot.firmwareVersion = version }
        case BoseFunction.battery:
            if let cells = BoseReply.battery(payload) { apply(battery: cells) }
        case BoseFunction.anr:
            if let reply = BoseReply.anr(payload) { apply(anr: reply.level, mask: reply.mask) }
        case BoseFunction.cnc:
            if let state = BoseReply.cnc(payload) { apply(cnc: state) }
        case BoseFunction.equalizer:
            if let bands = BoseReply.equalizer(payload) { apply(equalizer: bands) }
        case BoseFunction.currentMode:
            if let index = BoseReply.modeIndex(payload) { apply(currentMode: index) }
        case BoseFunction.modeConfig:
            if let record = BoseReply.modeRecord(payload) { apply(modeRecord: record) }
        case BoseFunction.autoOff:
            if let minutes = BoseReply.autoOff(payload) { apply(autoOff: minutes) }
        case BoseFunction.voicePrompts:
            if let reply = BoseReply.voicePrompts(payload) { apply(voicePrompts: reply.isOn, flags: reply.flags) }
        default:
            break
        }
    }

    /// Follow-ups once a request is answered (or dropped, reply nil).
    private func requestFinished(_ request: Request, reply: BoseFrame?) {
        let refused = reply?.op == .error
        switch request.frame.address {
        case BoseFunction.bmapVersion:
            if reply == nil && !receivedSinceOpen {
                trace("no answer on this channel")
                onSilentLink?()
                return
            }
            self.request(BoseRequest.productID(), retries: timing.handshakeRetries)
        case BoseFunction.productID:
            if model?.needsNotificationSetup == true {
                self.request(BoseRequest.enableNotifications())
            } else {
                completeHandshake()
            }
        case BoseFunction.notifications:
            if refused || reply == nil { trace("notifications not enabled; writes may go unanswered") }
            completeHandshake()
        case BoseFunction.currentMode where request.frame.op == .start:
            if refused { snapshot.lastError = "The headphones refused the mode change." }
            // Read the mode back: a Processing reply means "working on it".
            self.request(BoseRequest.currentMode())
        case BoseFunction.anr, BoseFunction.cnc, BoseFunction.equalizer,
             BoseFunction.autoOff, BoseFunction.voicePrompts:
            guard request.frame.op == .setGet else { return }
            if refused {
                snapshot.lastError = "The headphones refused the change."
                // Show what the headset has, not what was asked for.
                self.request(BoseFrame(request.frame.address, .get))
            } else if reply != nil {
                snapshot.lastError = nil
            }
        default:
            break
        }
    }

    // MARK: Applying state

    private func identify(productID id: UInt16, variant: UInt8?) {
        productID = id
        self.variant = variant
        guard let known = BoseModelCatalog.model(productID: id) else {
            trace(String(format: "product id %04X is not in the model table: battery and firmware only", id))
            model = nil
            snapshot.modelName = nil
            snapshot.noiseControl = nil
            snapshot.soundStyle = nil
            snapshot.extras = []
            return
        }
        model = known
        snapshot.modelName = known.name
        snapshot.form = known.form
        let options = noiseOptions(known)
        snapshot.noiseControl = options.isEmpty ? nil : HeadsetNoiseControlState(options: options, current: nil)
        rebuildExtras()
    }

    /// The noise choices a model offers. The QC35's come from the mask it
    /// reports (all three until it does).
    private func noiseOptions(_ model: BoseModel) -> [HeadsetNoiseSelection] {
        switch model.noise {
        case .anr:
            let accepted = [BoseANRLevel.high, BoseANRLevel.low].filter { anrMask.map(Self.maskAllows(level: $0)) ?? true }
            var options: [HeadsetNoiseSelection] = accepted.isEmpty ? [] : [.noiseCancelling]
            options += accepted.compactMap(Self.anrSelection)
            if anrMask.map(Self.maskAllows(level: BoseANRLevel.off)) ?? true { options.append(.off) }
            return options
        case .audioModes:
            return [.noiseCancelling, .transparency]
        case .none, .cncSteps:
            return []
        }
    }

    private static func maskAllows(level: UInt8) -> (UInt8) -> Bool {
        { mask in level < 8 && mask & (1 << level) != 0 }
    }

    private static func anrSelection(_ level: UInt8) -> HeadsetNoiseSelection? {
        switch level {
        case BoseANRLevel.off: return .off
        case BoseANRLevel.high: return HeadsetNoiseSelection(.noiseCancelling, level: .deep)
        case BoseANRLevel.low: return HeadsetNoiseSelection(.noiseCancelling, level: .light)
        default: return nil
        }
    }

    private func apply(battery cells: [BoseBatteryCell]) {
        batteryReported = true
        if let map = model?.batteryCells, !map.isEmpty {
            for cell in cells {
                guard let index = cell.index, let part = map[index] else { continue }
                let battery = HeadsetBattery(level: cell.level)
                switch part {
                case .left: snapshot.batteries.left = battery
                case .right: snapshot.batteries.right = battery
                case .chargingCase: snapshot.batteries.chargingCase = battery
                }
            }
        } else if cells.count == 1 {
            snapshot.batteries.single = HeadsetBattery(level: cells[0].level)
        } else if !cells.isEmpty {
            trace("battery: \(cells.count) cells whose parts this model's table doesn't name; not shown")
        }
    }

    private func apply(anr level: UInt8, mask: UInt8?) {
        anrLevel = level
        if let mask = mask, mask != anrMask {
            anrMask = mask
            if let model = model, model.noise == .anr {
                snapshot.noiseControl?.options = noiseOptions(model)
            }
        }
        guard model?.noise == .anr else { return }
        noiseReported = true
        if level == BoseANRLevel.high || level == BoseANRLevel.low { lastANRCancellingLevel = level }
        if let selection = Self.anrSelection(level) {
            snapshot.noiseControl?.current = selection
        } else {
            trace(String(format: "ANR level %02X not offered; shown as unknown", level))
            snapshot.noiseControl?.current = nil
        }
    }

    private func apply(cnc state: BoseCNCState) {
        cnc = state
        guard model?.noise == .cncSteps else { return }
        noiseReported = true
        rebuildExtras()
    }

    private func apply(equalizer bands: [BoseEqualizerBand]) {
        equalizerBands = bands
        rebuildExtras()
    }

    private func apply(currentMode index: UInt8) {
        currentModeIndex = index
        guard case .audioModes(let quiet, let aware)? = model?.noise else { return }
        noiseReported = true
        switch index {
        case quiet: snapshot.noiseControl?.current = .noiseCancelling
        case aware: snapshot.noiseControl?.current = .transparency
        default: snapshot.noiseControl?.current = nil  // a user's mode: the mode picker shows it
        }
        if snapshot.soundStyle != nil { snapshot.soundStyle?.currentID = String(index) }
    }

    private func apply(modeRecord record: BoseModeRecord) {
        modeRecords[record.index] = record
        guard case .audioModes? = model?.noise else { return }
        let options = modeRecords.values.filter { !$0.isEmptySlot }.sorted { $0.index < $1.index }
            .map { HeadsetChoiceOption(id: String($0.index), title: $0.title) }
        snapshot.soundStyle = options.isEmpty ? nil : HeadsetChoice(options: options,
                                                                   currentID: currentModeIndex.map { String($0) })
    }

    private func apply(autoOff minutes: UInt8) {
        autoOffMinutes = minutes
        rebuildExtras()
    }

    private func apply(voicePrompts isOn: Bool, flags: UInt8) {
        voicePromptFlags = flags
        rebuildExtras()
    }

    /// The extras the headset has reported, in a fixed order.
    private func rebuildExtras() {
        guard let model = model else {
            snapshot.extras = []
            return
        }
        var extras: [HeadsetSetting] = []
        if model.noise == .cncSteps, let cnc = cnc {
            extras.append(HeadsetSetting(id: Self.noiseCancellingSettingID, title: "Noise Cancelling", page: .sound,
                                         value: .level(cnc.steps - 1 - cnc.step, range: 0...(cnc.steps - 1))))
        }
        if model.hasEqualizer {
            for band in equalizerBands {
                extras.append(HeadsetSetting(id: Self.equalizerSettingID(band: band.band), title: Self.bandTitle(band.band),
                                             page: .sound, value: .level(band.value, range: band.range)))
            }
        }
        if model.hasQC35Settings {
            if let minutes = autoOffMinutes {
                var choices = BoseModelCatalog.autoOffMinutes
                if !choices.contains(minutes) { choices.append(minutes) }
                let options = choices.map { HeadsetChoiceOption(id: String($0), title: Self.autoOffTitle($0)) }
                extras.append(HeadsetSetting(id: Self.autoOffSettingID, title: "Automatic Power Off", page: .controls,
                                             value: .choice(id: String(minutes), options: options)))
            }
            if let flags = voicePromptFlags {
                extras.append(HeadsetSetting(id: Self.voicePromptsSettingID, title: "Voice Prompts", page: .voice,
                                             value: .toggle(flags & BoseReply.voicePromptsBit != 0)))
            }
        }
        snapshot.extras = extras
    }

    private func updateExtra(_ id: String, _ change: (inout HeadsetSettingValue) -> Void) {
        guard let index = snapshot.extras.firstIndex(where: { $0.id == id }) else { return }
        change(&snapshot.extras[index].value)
    }

    private static func range(of value: HeadsetSettingValue) -> ClosedRange<Int>? {
        if case .level(_, let range) = value { return range }
        return nil
    }

    private static func bandTitle(_ band: UInt8) -> String {
        switch band {
        case 0: return "Bass"
        case 1: return "Mid"
        case 2: return "Treble"
        default: return "Band \(band + 1)"
        }
    }

    private static func autoOffTitle(_ minutes: UInt8) -> String {
        switch minutes {
        case 0: return "Never"
        case 60: return "1 hour"
        case 180: return "3 hours"
        default: return "\(minutes) minutes"
        }
    }

    // MARK: Ready

    private func checkReady() {
        guard snapshot.isHandshakeComplete, !hasAnnouncedReady, batteryReported else { return }
        if let model = model, model.noise != .none, !noiseReported { return }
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
        receivedSinceOpen = false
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
