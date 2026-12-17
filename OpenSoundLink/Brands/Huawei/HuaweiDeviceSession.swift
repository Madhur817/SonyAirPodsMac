//
//  HuaweiDeviceSession.swift
//  OpenSoundLink
//
//  Everything that happens on the control channel of Huawei FreeBuds /
//  FreeClip / FreeLace and Honor Earbuds, independent of IOBluetooth, in the
//  style of the other brands' sessions: handshake, model lookup by name,
//  status reads, queued user intents (sent after the next handshake when the
//  channel is closed), one request in flight with retries, updates the buds
//  send on their own, and the "ready" moment for the HUD.
//
//  The protocol has no sequence numbers: a reply carries the request's
//  command id (OpenFreebuds matches them the same way, one waiter per id).
//  The session sends one request at a time. A request with no reply is
//  resent after `replyTimeout`, at most `maxRetries` times, then dropped.
//  Writes OpenFreebuds sends without waiting (`change_rq_nowait` and the
//  plain constructor) are sent without waiting here too. Frames nobody
//  asked for are updates: battery `01 27`, noise control `2B 2A`, wearing
//  `2B 25` / `2B 03`.
//
//  Ported from OpenFreebuds (github.com/melianmiko/OpenFreebuds, GPL-3.0):
//  driver/huawei/driver/generic.py and the handlers in driver/huawei/handler/.
//  HuaweiProtocol.swift and docs/multi-brand.md credit it.
//
//  Implements `HeadsetDriver`; HeadsetController starts it for Huawei and
//  Honor earbuds. Foundation-only; tested against FakeHuaweiBuds. Not
//  thread-safe: main thread.
//

import Foundation

/// Something the user asked for, resolved to bytes at send time.
enum HuaweiIntent: Equatable {
    case setNoiseControl(HeadsetNoiseSelection)
    case setVoiceBoost(Bool)
    case setEqualizerPreset(UInt8)
    case setLowLatency(Bool)
    case setAutoPause(Bool)
    case setSoundQuality(HuaweiSoundQuality)
    case setDualConnect(Bool)
    /// A gesture write: the setting id and the action code.
    case setGesture(id: String, code: Int8)
    case refreshStatus

    /// Intents with the same key replace each other while queued.
    var coalescingKey: String {
        switch self {
        case .setNoiseControl: return "noise"
        case .setVoiceBoost: return "voiceBoost"
        case .setEqualizerPreset: return "eq"
        case .setLowLatency: return "lowLatency"
        case .setAutoPause: return "autoPause"
        case .setSoundQuality: return "soundQuality"
        case .setDualConnect: return "dualConnect"
        case .setGesture(let id, _): return id
        case .refreshStatus: return "refresh"
        }
    }
}

final class HuaweiDeviceSession: HeadsetDriver {

    struct Timing {
        /// OpenFreebuds waits 3 s per handler init attempt; 2 s per try here.
        var replyTimeout: TimeInterval = 2.0
        var maxRetries = 1
        /// Retries of the handshake's battery read.
        var handshakeRetries = 1
        /// Pause between the channel opening and the handshake. 0 = at once.
        /// A model's own pause (FreeLace Pro) wins when longer.
        var settleDelay: TimeInterval = 0
        /// Announce the connection at the latest this long after the handshake.
        var readyTimeout: TimeInterval = 2.0
        /// Re-read the battery this often. 0 = never.
        var refreshInterval: TimeInterval = 0
        /// Low latency is read back this long after a write (low_latency.py
        /// sleeps 1 s before reading).
        var lowLatencyReadBack: TimeInterval = 1.0
        /// Stop showing "Connecting…" if the transport never reports back.
        var openTimeout: TimeInterval = 60

        /// OpenFreebuds talks at once; a short pause is kept anyway, as for
        /// the other brands. The buds push battery changes (`01 27`), but the
        /// battery is still re-read every minute, which keeps the channel busy.
        static var live: Timing {
            var timing = Timing()
            timing.settleDelay = 0.35
            timing.refreshInterval = 60
            return timing
        }
    }

    // MARK: HeadsetDriver

    let brand: HeadsetBrand = .huawei
    var transportKind: HeadsetTransportKind { .rfcomm(serviceUUIDs: [HuaweiProtocol.serialPortServiceUUID]) }

    var onSnapshotChange: ((HeadsetSnapshot) -> Void)?
    var onReady: (() -> Void)?
    var log: ((String) -> Void)?
    var onSilentLink: (() -> Void)?

    private(set) var snapshot: HeadsetSnapshot {
        didSet { if snapshot != oldValue { onSnapshotChange?(snapshot) } }
    }

    /// The model the Bluetooth name names (nil: battery and firmware only).
    let model: HuaweiModel?
    /// What the buds call themselves in `01 07` (for the trace).
    private(set) var reportedModel: String?

    // MARK: Setting ids

    static let voiceBoostSettingID = "huawei.voiceBoost"
    static let lowLatencySettingID = "huawei.lowLatency"
    static let soundQualitySettingID = "huawei.soundQuality"
    static let autoPauseSettingID = "huawei.autoPause"
    static let dualConnectSettingID = "huawei.dualConnect"
    static let doubleTapLeftID = "huawei.doubleTap.left"
    static let doubleTapRightID = "huawei.doubleTap.right"
    static let doubleTapInCallID = "huawei.doubleTap.inCall"
    /// FreeBuds 7: one setting for both earbuds.
    static let doubleTapLinkedID = "huawei.doubleTap"
    static let tripleTapLeftID = "huawei.tripleTap.left"
    static let tripleTapRightID = "huawei.tripleTap.right"
    static let longTapLeftID = "huawei.longTap.left"
    static let longTapRightID = "huawei.longTap.right"
    static let longTapInCallID = "huawei.longTap.inCall"
    static let longTapNoiseLeftID = "huawei.longTapNoise.left"
    static let longTapNoiseRightID = "huawei.longTapNoise.right"
    static let longTapBothID = "huawei.longTap"
    static let swipeID = "huawei.swipe"
    static let powerButtonID = "huawei.powerButton"

    // MARK: Private state

    private struct Request {
        var frame: HuaweiFrame
        var expectsReply: Bool
        var attempts = 0
        var retries: Int
    }

    private weak var transport: HeadsetTransport?
    private let scheduler: HeadsetScheduler
    private let timing: Timing
    private let parser = HuaweiStreamParser()

    private var queue: [Request] = []
    private var inFlight: Request?
    private var pendingIntents: [HuaweiIntent] = []
    private var isOpening = false
    private var receivedSinceOpen = false

    private var noiseMode: UInt8?
    private var voiceBoost: Bool?
    private var lowLatency: Bool?
    private var autoPause: Bool?
    private var soundQuality: HuaweiSoundQuality?
    private var dualConnect: Bool?
    /// The last gesture reply per read command.
    private var gestures: [HuaweiCommand: HuaweiGestureReport] = [:]

    private var noiseReported = false
    private var batteryReported = false
    private var hasAnnouncedReady = false

    private var replyTimer: HeadsetCancellable?
    private var settleTimer: HeadsetCancellable?
    private var readyTimer: HeadsetCancellable?
    private var refreshTimer: HeadsetCancellable?
    private var readBackTimer: HeadsetCancellable?
    private var openWatchdog: HeadsetCancellable?

    // MARK: Init

    init(deviceName: String,
         transport: HeadsetTransport,
         scheduler: HeadsetScheduler = HeadsetMainQueueScheduler(),
         timing: Timing = Timing()) {
        self.transport = transport
        self.scheduler = scheduler
        self.timing = timing
        self.model = HuaweiModelCatalog.model(named: deviceName)
        self.snapshot = HeadsetSnapshot(brand: .huawei, deviceName: deviceName)
        snapshot.modelName = model?.name
        snapshot.form = model?.form ?? .earbuds
        if let equalizer = model?.equalizer, !equalizer.readable, !equalizer.presets.isEmpty {
            // Write-only presets (FreeBuds Studio): offered, current unknown.
            snapshot.equalizer = HeadsetEqualizerState(presets: equalizer.presets, currentID: nil)
        }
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
        let delay = max(timing.settleDelay, timing.settleDelay > 0 ? (model?.settleDelay ?? 0) : 0)
        if delay > 0 {
            trace("channel open; handshake in \(Int(delay * 1000)) ms")
            settleTimer = scheduler.schedule(after: delay) { [weak self] in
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
            self.transportDidFailToOpen("The earbuds didn't open their control channel. Try Reconnect.")
        }
        transport.openChannel()
    }

    func refreshStatus() { perform(.refreshStatus) }

    func setNoiseControl(_ selection: HeadsetNoiseSelection) {
        guard let noise = model?.noise else {
            trace("user: noise control \(Self.describe(selection)): not offered by this model; ignored")
            return
        }
        guard Self.noiseOptions(noise).contains(selection) || selection == .noiseCancelling else {
            trace("user: noise control \(Self.describe(selection)) not offered by \(model?.name ?? "this model"); ignored")
            return
        }
        trace("user: noise control -> \(Self.describe(selection))")
        if snapshot.noiseControl != nil { snapshot.noiseControl?.current = selection }
        perform(.setNoiseControl(selection))
    }

    func setEqualizerPreset(id: UInt8) {
        guard model?.equalizer != nil else {
            trace("user: EQ preset \(id): this model has no presets the driver knows; ignored")
            return
        }
        if let presets = snapshot.equalizer?.presets, !presets.contains(where: { $0.id == id }) {
            trace("user: EQ preset \(id) not offered; ignored")
            return
        }
        trace("user: EQ preset -> \(id)")
        if snapshot.equalizer != nil { snapshot.equalizer?.currentID = id }
        perform(.setEqualizerPreset(id))
    }

    func set(settingID: String, value: HeadsetSettingValue) {
        switch (settingID, value) {
        case (Self.voiceBoostSettingID, .toggle(let on)):
            trace("user: voice boost -> \(on)")
            voiceBoost = on
            rebuildExtras()
            perform(.setVoiceBoost(on))
        case (Self.lowLatencySettingID, .toggle(let on)):
            trace("user: low latency -> \(on)")
            lowLatency = on
            rebuildExtras()
            perform(.setLowLatency(on))
        case (Self.autoPauseSettingID, .toggle(let on)):
            trace("user: auto-pause -> \(on)")
            autoPause = on
            rebuildExtras()
            perform(.setAutoPause(on))
        case (Self.dualConnectSettingID, .toggle(let on)):
            trace("user: dual connect -> \(on)")
            dualConnect = on
            rebuildExtras()
            perform(.setDualConnect(on))
        case (Self.soundQualitySettingID, .choice(let id, _)):
            guard let raw = UInt8(id), let preference = HuaweiSoundQuality(rawValue: raw) else { return }
            trace("user: sound quality preference -> \(preference)")
            soundQuality = preference
            rebuildExtras()
            perform(.setSoundQuality(preference))
        case (_, .choice(let id, _)):
            guard let target = gestureTarget(settingID), let code = Int8(id),
                  target.actions.contains(where: { $0.code == code }) else {
                trace("setting \(settingID) = \(id) not known; ignored")
                return
            }
            trace("user: \(settingID) -> \(code)")
            updateGesture(settingID, code: code)
            perform(.setGesture(id: settingID, code: code))
        default:
            trace("setting \(settingID) = \(value) not handled; ignored")
        }
    }

    /// Intents waiting for the channel (for tests and diagnostics).
    var queuedIntents: [HuaweiIntent] { pendingIntents }

    private func perform(_ intent: HuaweiIntent) {
        if snapshot.isHandshakeComplete, transport?.isOpen == true {
            send(intent)
        } else {
            enqueue(intent)
            ensureChannelOpen()
        }
    }

    private func enqueue(_ intent: HuaweiIntent) {
        pendingIntents.removeAll { $0.coalescingKey == intent.coalescingKey }
        pendingIntents.append(intent)
    }

    private func send(_ intent: HuaweiIntent) {
        guard let model = model else {
            if intent == .refreshStatus { requestStatus() } else { trace("\(intent): model not known; not sent") }
            return
        }
        switch intent {
        case .setNoiseControl(let selection):
            guard let noise = model.noise else { return }
            sendNoise(selection, noise: noise)
        case .setVoiceBoost(let on):
            guard model.noise?.voiceBoost == true, noiseMode == HuaweiNoiseMode.awareness.rawValue else {
                trace("voice boost: only while Awareness is on; not sent")
                return
            }
            request(HuaweiRequest.setNoiseLevel(mode: .awareness,
                                                level: on ? HuaweiAwarenessLevel.voiceBoost : HuaweiAwarenessLevel.normal))
            readBack(HuaweiRequest.noiseControl())
        case .setEqualizerPreset(let id):
            guard let equalizer = model.equalizer else { return }
            if let raw = equalizer.rawWrites[id] {
                // A captured whole frame, sent without waiting (buds_7.py).
                request(HuaweiFrame(HuaweiCommands.equalizerWrite, raw), expectsReply: false)
            } else {
                // wo_read models don't wait for the reply either.
                request(HuaweiRequest.setEqualizerPreset(id), expectsReply: equalizer.readable)
            }
            if equalizer.readable { readBack(HuaweiRequest.equalizer()) }
        case .setLowLatency(let on):
            guard model.lowLatency else { return }
            request(HuaweiRequest.setLowLatency(on))
        case .setAutoPause(let on):
            guard model.autoPause else { return }
            request(HuaweiRequest.setAutoPause(on))
        case .setSoundQuality(let preference):
            guard model.soundQuality else { return }
            request(HuaweiRequest.setSoundQuality(preference))
            readBack(HuaweiRequest.soundQuality())
        case .setDualConnect(let on):
            guard model.dualConnect else { return }
            request(HuaweiRequest.setDualConnect(on))
            readBack(HuaweiRequest.dualConnect())
        case .setGesture(let id, let code):
            guard let target = gestureTarget(id) else { return }
            request(HuaweiRequest.setGesture(target.write, target.sides.map { ($0.rawValue, code) }),
                    expectsReply: target.waitsForReply)
        case .refreshStatus:
            requestStatus()
        }
    }

    /// anc.py: a mode change is `<mode> FF`; a level is `<active mode> <level>`
    /// and is only sent while that mode is on, so a level from another mode
    /// switches the mode first. Then the mode is read back.
    private func sendNoise(_ selection: HeadsetNoiseSelection, noise: HuaweiNoiseSupport) {
        switch selection.mode {
        case .off:
            request(HuaweiRequest.setNoiseMode(.off))
            noiseMode = HuaweiNoiseMode.off.rawValue
        case .transparency:
            request(HuaweiRequest.setNoiseMode(.awareness))
            noiseMode = HuaweiNoiseMode.awareness.rawValue
        case .noiseCancelling:
            let level = selection.level.flatMap { wanted in noise.levels.first { $0.headsetLevel == wanted } }
            if noiseMode != HuaweiNoiseMode.cancellation.rawValue || level == nil {
                request(HuaweiRequest.setNoiseMode(.cancellation))
            }
            if let level = level {
                request(HuaweiRequest.setNoiseLevel(mode: .cancellation, level: level.rawValue))
            }
            noiseMode = HuaweiNoiseMode.cancellation.rawValue
        case .adaptive:
            return
        }
        readBack(HuaweiRequest.noiseControl())
    }

    // MARK: Handshake and status

    /// The battery read opens the session (every model has it, and it
    /// shows whether anything answers); then queued intents, then the reads
    /// the model's handlers make.
    private func startHandshake() {
        request(HuaweiRequest.battery(), retries: timing.handshakeRetries)
    }

    private func completeHandshake() {
        guard !snapshot.isHandshakeComplete else { return }
        snapshot.isHandshakeComplete = true
        snapshot.isConnecting = false
        trace("handshake complete: model \(model?.name ?? "not in the table (battery and firmware only)")")
        let intents = pendingIntents
        pendingIntents.removeAll()
        for intent in intents where intent != .refreshStatus { send(intent) }
        requestStatus(battery: false)  // just read
        scheduleRefresh()
        readyTimer?.cancel()
        readyTimer = scheduler.schedule(after: timing.readyTimeout) { [weak self] in
            self?.announceReady()
        }
    }

    private func requestStatus(battery: Bool = true) {
        if battery { requestOnce(HuaweiRequest.battery()) }
        if snapshot.firmwareVersion == nil { requestOnce(HuaweiRequest.deviceInfo()) }
        guard let model = model else { return }
        if model.noise != nil { requestOnce(HuaweiRequest.noiseControl()) }
        if let equalizer = model.equalizer, equalizer.readable { requestOnce(HuaweiRequest.equalizer()) }
        if model.lowLatency { requestOnce(HuaweiRequest.lowLatency()) }
        if model.autoPause { requestOnce(HuaweiRequest.autoPause()) }
        if model.soundQuality { requestOnce(HuaweiRequest.soundQuality()) }
        if model.dualConnect { requestOnce(HuaweiRequest.dualConnect()) }
        if model.doubleTap != nil || model.powerButton { requestOnce(HuaweiRequest.gesture(HuaweiCommands.doubleTapRead)) }
        if model.tripleTap != nil { requestOnce(HuaweiRequest.gesture(HuaweiCommands.tripleTapRead)) }
        if model.longTap != nil || model.legacyLongTap { requestOnce(HuaweiRequest.gesture(HuaweiCommands.longTapRead)) }
        if model.longTap?.noiseCycle == true { requestOnce(HuaweiRequest.gesture(HuaweiCommands.longTapNoiseRead)) }
        if model.swipe { requestOnce(HuaweiRequest.gesture(HuaweiCommands.swipeRead)) }
    }

    private func scheduleRefresh() {
        refreshTimer?.cancel()
        guard timing.refreshInterval > 0 else { return }
        refreshTimer = scheduler.schedule(after: timing.refreshInterval) { [weak self] in
            guard let self = self, self.snapshot.isHandshakeComplete else { return }
            self.requestOnce(HuaweiRequest.battery())
            self.scheduleRefresh()
        }
    }

    // MARK: Request queue (one in flight)

    private func request(_ frame: HuaweiFrame, expectsReply: Bool = true, retries: Int? = nil) {
        queue.append(Request(frame: frame, expectsReply: expectsReply, retries: retries ?? timing.maxRetries))
        sendNextIfIdle()
    }

    /// A read after a write: it goes after the write, even if the same read
    /// was already waiting (it would show the value from before the write).
    private func readBack(_ frame: HuaweiFrame) {
        queue.removeAll { $0.frame == frame }
        request(frame)
    }

    /// A read that isn't already waiting to be sent.
    private func requestOnce(_ frame: HuaweiFrame) {
        guard !queue.contains(where: { $0.frame == frame }) else { return }
        request(frame)
    }

    private func sendNextIfIdle() {
        while inFlight == nil, snapshot.isChannelOpen, !queue.isEmpty {
            let next = queue.removeFirst()
            transmit(next)
            if next.expectsReply {
                inFlight = next
                armReplyTimer()
            }
        }
    }

    private func transmit(_ request: Request) {
        guard let transport = transport else { return }
        let bytes = request.frame.encoded()
        let ok = transport.write(bytes)
        trace("TX \(Self.hex(bytes))\(ok ? "" : "  (write failed)")\(request.expectsReply ? "" : "  (no reply expected)")")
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
            trace("no reply to \(current.frame.command); resending (\(current.attempts))")
            transmit(current)
            armReplyTimer()
        } else {
            trace("no reply to \(current.frame.command); dropped")
            inFlight = nil
            requestFinished(current, reply: nil)
            sendNextIfIdle()
        }
    }

    // MARK: Incoming frames

    private func handle(_ frame: HuaweiFrame) {
        decode(frame)
        guard let current = inFlight, current.frame.command == frame.command else { return }
        replyTimer?.cancel()
        inFlight = nil
        requestFinished(current, reply: frame)
        sendNextIfIdle()
    }

    /// Applies what a frame says, whether it answers a request or not.
    private func decode(_ frame: HuaweiFrame) {
        switch frame.command {
        case HuaweiCommands.battery, HuaweiCommands.batteryNotify:
            if let report = HuaweiReply.battery(frame) { apply(battery: report) }
        case HuaweiCommands.deviceInfo:
            let info = HuaweiReply.deviceInfo(frame)
            if let version = info.softwareVersion { snapshot.firmwareVersion = version }
            if let reported = info.model {
                reportedModel = reported
                trace("buds report model \(reported)\(info.subModel.map { " (\($0))" } ?? "")")
            }
        case HuaweiCommands.noiseControlRead:
            if let report = HuaweiReply.noiseControl(frame) { apply(noise: report) }
        case HuaweiCommands.stateNotify:
            if model?.legacyNoiseChange == true, HuaweiReply.legacyNoiseChange(frame) {
                requestOnce(HuaweiRequest.noiseControl())
            }
            if model?.wearDetection == true, let inEar = HuaweiReply.legacyInEar(frame) {
                // One flag for the pair: "in ear" only says both are in.
                snapshot.wear = inEar ? HeadsetWearState(leftInEar: true, rightInEar: true)
                    : HeadsetWearState(leftInEar: nil, rightInEar: nil)
            }
        case HuaweiCommands.wearNotify:
            if model?.wearDetection == true, let wear = HuaweiReply.wear(frame) {
                // Which flag is the left earbud isn't known: only agreement is shown.
                snapshot.wear = wear.first == wear.second
                    ? HeadsetWearState(leftInEar: wear.first, rightInEar: wear.second)
                    : HeadsetWearState(leftInEar: nil, rightInEar: nil)
            }
        case HuaweiCommands.equalizerRead:
            apply(equalizer: HuaweiReply.equalizer(frame))
        case HuaweiCommands.lowLatency:
            if let on = HuaweiReply.lowLatency(frame) {
                lowLatency = on
                rebuildExtras()
            }
        case HuaweiCommands.autoPauseRead:
            if let on = HuaweiReply.autoPause(frame) {
                autoPause = on
                rebuildExtras()
            }
        case HuaweiCommands.soundQualityRead:
            if let value = HuaweiReply.soundQuality(frame) {
                soundQuality = value
                rebuildExtras()
            }
        case HuaweiCommands.dualConnectRead:
            if let on = HuaweiReply.dualConnect(frame) {
                dualConnect = on
                rebuildExtras()
            }
        case HuaweiCommands.doubleTapRead, HuaweiCommands.tripleTapRead, HuaweiCommands.longTapRead,
             HuaweiCommands.longTapNoiseRead, HuaweiCommands.swipeRead:
            gestures[frame.command] = HuaweiReply.gesture(frame)
            rebuildExtras()
        case HuaweiCommands.logs:
            break
        default:
            break
        }
    }

    /// Follow-ups once a request is answered (or dropped, reply nil).
    private func requestFinished(_ request: Request, reply: HuaweiFrame?) {
        switch request.frame.command {
        case HuaweiCommands.battery where !snapshot.isHandshakeComplete:
            if reply == nil && !receivedSinceOpen {
                trace("no answer on this channel")
                onSilentLink?()
                return
            }
            completeHandshake()
        case HuaweiCommands.lowLatency where request.frame.value(1) != nil:
            // A write: read the setting back a moment later (low_latency.py).
            readBackTimer?.cancel()
            readBackTimer = scheduler.schedule(after: timing.lowLatencyReadBack) { [weak self] in
                guard let self = self, self.snapshot.isHandshakeComplete else { return }
                self.requestOnce(HuaweiRequest.lowLatency())
            }
        default:
            break
        }
    }

    // MARK: Applying state

    static func noiseOptions(_ noise: HuaweiNoiseSupport) -> [HeadsetNoiseSelection] {
        let cancelling = noise.levels.isEmpty ? [HeadsetNoiseSelection.noiseCancelling]
            : noise.levels.map { HeadsetNoiseSelection(.noiseCancelling, level: $0.headsetLevel) }
        return cancelling + [.transparency, .off]
    }

    private func apply(battery report: HuaweiBatteryReport) {
        batteryReported = true
        let twoBuds = model?.twsBattery ?? true
        if twoBuds, let left = report.left, let right = report.right, let chargingCase = report.chargingCase {
            // Which part the charging flags belong to isn't named: not shown per part.
            snapshot.batteries.left = HeadsetBattery(level: left)
            snapshot.batteries.right = HeadsetBattery(level: right)
            snapshot.batteries.chargingCase = HeadsetBattery(level: chargingCase)
        } else if let overall = report.overall {
            snapshot.batteries.single = HeadsetBattery(level: overall, isCharging: report.isCharging ?? false)
        }
    }

    private func apply(noise report: HuaweiNoiseReport) {
        guard let noise = model?.noise else { return }
        noiseReported = true
        noiseMode = report.mode
        let current: HeadsetNoiseSelection?
        switch HuaweiNoiseMode(rawValue: report.mode) {
        case .off?:
            current = .off
        case .cancellation?:
            if noise.levels.isEmpty {
                current = .noiseCancelling
            } else if let level = HuaweiCancelLevel(rawValue: report.level), noise.levels.contains(level) {
                current = HeadsetNoiseSelection(.noiseCancelling, level: level.headsetLevel)
            } else {
                trace(String(format: "noise-cancelling level %02X not offered by this model", report.level))
                current = .noiseCancelling
            }
        case .awareness?:
            current = .transparency
        case nil:
            trace(String(format: "noise mode %02X unknown", report.mode))
            current = nil
        }
        if noise.voiceBoost, report.mode == HuaweiNoiseMode.awareness.rawValue,
           [HuaweiAwarenessLevel.voiceBoost, HuaweiAwarenessLevel.normal].contains(report.level) {
            voiceBoost = report.level == HuaweiAwarenessLevel.voiceBoost
        } else {
            voiceBoost = nil
        }
        snapshot.noiseControl = HeadsetNoiseControlState(options: Self.noiseOptions(noise), current: current)
        rebuildExtras()
    }

    private func apply(equalizer report: HuaweiEqualizerReport) {
        guard let support = model?.equalizer else { return }
        let presets = support.presets.isEmpty
            ? report.available.map { HeadsetEqualizerPreset(id: $0, name: HuaweiModelCatalog.knownPresetNames[$0] ?? "Preset \($0)") }
            : support.presets
        guard !presets.isEmpty else { return }
        snapshot.equalizer = HeadsetEqualizerState(presets: presets, currentID: report.current)
    }

    // MARK: Gestures

    /// Where a gesture setting is read and written, and what it offers.
    private struct GestureTarget {
        var read: HuaweiCommand
        var write: HuaweiCommand
        /// The parameter types a write sets.
        var sides: [HuaweiGestureSide]
        /// The type a read reports it in.
        var reportSide: HuaweiGestureSide
        var actions: [HuaweiAction]
        var waitsForReply: Bool
        var title: String
        /// Offer only the codes the buds list (when they list any).
        var filtersByAvailable: Bool
    }

    private func gestureTarget(_ id: String) -> GestureTarget? {
        guard let model = model else { return nil }
        func tap(_ support: HuaweiTapSupport?, read: HuaweiCommand, write: HuaweiCommand, name: String,
                 side: HuaweiGestureSide) -> GestureTarget? {
            guard let support = support else { return nil }
            let waits = !support.knownOnly
            switch side {
            case .inCall:
                guard support.inCall else { return nil }
                return GestureTarget(read: read, write: write, sides: [.inCall], reportSide: .inCall,
                                     actions: HuaweiActions.inCall, waitsForReply: waits,
                                     title: "\(name) During Calls", filtersByAvailable: false)
            case .left, .right:
                if support.linked {
                    return GestureTarget(read: read, write: write, sides: [.left, .right], reportSide: .left,
                                         actions: support.actions, waitsForReply: waits, title: name,
                                         filtersByAvailable: true)
                }
                return GestureTarget(read: read, write: write, sides: [side], reportSide: side,
                                     actions: support.actions, waitsForReply: waits,
                                     title: "\(name) (\(side == .left ? "Left" : "Right"))", filtersByAvailable: true)
            }
        }
        func longTap(_ side: HuaweiGestureSide) -> GestureTarget? {
            guard let support = model.longTap else { return nil }
            switch side {
            case .left where !support.left, .right where !support.right, .inCall where !support.inCall:
                return nil
            default:
                break
            }
            // action_long_tap_split.py writes without waiting.
            let title: String
            switch side {
            case .left: title = "Touch and Hold (Left)"
            case .right: title = "Touch and Hold (Right)"
            case .inCall: title = "Touch and Hold During Calls"
            }
            return GestureTarget(read: HuaweiCommands.longTapRead, write: HuaweiCommands.longTapWrite, sides: [side],
                                 reportSide: side, actions: side == .inCall ? HuaweiActions.inCall : support.actions,
                                 waitsForReply: false, title: title, filtersByAvailable: false)
        }
        func noiseCycle(_ side: HuaweiGestureSide) -> GestureTarget? {
            guard let support = model.longTap, support.noiseCycle, side == .left || support.right else { return nil }
            return GestureTarget(read: HuaweiCommands.longTapNoiseRead, write: HuaweiCommands.longTapNoiseWrite,
                                 sides: [side], reportSide: side, actions: HuaweiActions.longTapNoiseCycle,
                                 waitsForReply: false,
                                 title: "Touch and Hold Switches (\(side == .left ? "Left" : "Right"))",
                                 filtersByAvailable: false)
        }

        switch id {
        case Self.doubleTapLinkedID where model.doubleTap?.linked == true,
             Self.doubleTapLeftID where model.doubleTap?.linked != true:
            return tap(model.doubleTap, read: HuaweiCommands.doubleTapRead, write: HuaweiCommands.doubleTapWrite,
                       name: "Double Tap", side: .left)
        case Self.doubleTapRightID where model.doubleTap?.linked != true:
            return tap(model.doubleTap, read: HuaweiCommands.doubleTapRead, write: HuaweiCommands.doubleTapWrite,
                       name: "Double Tap", side: .right)
        case Self.doubleTapInCallID:
            return tap(model.doubleTap, read: HuaweiCommands.doubleTapRead, write: HuaweiCommands.doubleTapWrite,
                       name: "Double Tap", side: .inCall)
        case Self.tripleTapLeftID:
            return tap(model.tripleTap, read: HuaweiCommands.tripleTapRead, write: HuaweiCommands.tripleTapWrite,
                       name: "Triple Tap", side: .left)
        case Self.tripleTapRightID:
            return tap(model.tripleTap, read: HuaweiCommands.tripleTapRead, write: HuaweiCommands.tripleTapWrite,
                       name: "Triple Tap", side: .right)
        case Self.longTapLeftID: return longTap(.left)
        case Self.longTapRightID: return longTap(.right)
        case Self.longTapInCallID: return longTap(.inCall)
        case Self.longTapNoiseLeftID: return noiseCycle(.left)
        case Self.longTapNoiseRightID: return noiseCycle(.right)
        case Self.longTapBothID where model.legacyLongTap:
            // action_long_tap.py: both sides, waits for the reply.
            return GestureTarget(read: HuaweiCommands.longTapRead, write: HuaweiCommands.longTapWrite,
                                 sides: [.left, .right], reportSide: .left, actions: HuaweiActions.legacyLongTap,
                                 waitsForReply: true, title: "Touch and Hold", filtersByAvailable: false)
        case Self.swipeID where model.swipe:
            return GestureTarget(read: HuaweiCommands.swipeRead, write: HuaweiCommands.swipeWrite,
                                 sides: [.left, .right], reportSide: .left, actions: HuaweiActions.swipe,
                                 waitsForReply: true, title: "Swipe", filtersByAvailable: false)
        case Self.powerButtonID where model.powerButton:
            return GestureTarget(read: HuaweiCommands.doubleTapRead, write: HuaweiCommands.doubleTapWrite,
                                 sides: [.left, .right], reportSide: .left, actions: HuaweiActions.powerButton,
                                 waitsForReply: true, title: "Power Button Double Press", filtersByAvailable: false)
        default:
            return nil
        }
    }

    /// The gesture settings in display order.
    private static let gestureIDs = [doubleTapLinkedID, doubleTapLeftID, doubleTapRightID, doubleTapInCallID,
                                     tripleTapLeftID, tripleTapRightID, longTapLeftID, longTapRightID,
                                     longTapInCallID, longTapNoiseLeftID, longTapNoiseRightID, longTapBothID,
                                     swipeID, powerButtonID]

    private func gestureSetting(_ id: String) -> HeadsetSetting? {
        guard let target = gestureTarget(id), let report = gestures[target.read] else { return nil }
        let current: Int8?
        switch target.reportSide {
        case .left: current = report.left
        case .right: current = report.right
        case .inCall: current = report.inCall
        }
        guard let code = current else { return nil }
        var actions = target.actions
        if target.filtersByAvailable, let available = report.available, !available.isEmpty {
            // The codes the buds offer, in their order, that the source names.
            actions = available.compactMap { code in target.actions.first { $0.code == code } }
            var seen = Set<Int8>()
            actions = actions.filter { seen.insert($0.code).inserted }
        }
        var options = actions.map { HeadsetChoiceOption(id: String($0.code), title: $0.title) }
        if !options.contains(where: { $0.id == String(code) }) {
            options.append(HeadsetChoiceOption(id: String(code), title: "Other (\(code))"))
        }
        return HeadsetSetting(id: id, title: target.title, page: .controls,
                              value: .choice(id: String(code), options: options))
    }

    /// Shows a gesture write at once (the source does the same).
    private func updateGesture(_ id: String, code: Int8) {
        guard let target = gestureTarget(id), var report = gestures[target.read] else { return }
        for side in target.sides {
            switch side {
            case .left: report.left = code
            case .right: report.right = code
            case .inCall: report.inCall = code
            }
        }
        gestures[target.read] = report
        rebuildExtras()
    }

    // MARK: Extras

    /// The extras the buds have reported, in a fixed order.
    private func rebuildExtras() {
        guard let model = model else {
            snapshot.extras = []
            return
        }
        var extras: [HeadsetSetting] = []
        if model.noise?.voiceBoost == true, let on = voiceBoost {
            extras.append(HeadsetSetting(id: Self.voiceBoostSettingID, title: "Voice Boost", page: .sound,
                                         value: .toggle(on)))
        }
        if model.soundQuality, let preference = soundQuality {
            let options = HuaweiSoundQuality.allCases.map { HeadsetChoiceOption(id: String($0.rawValue), title: $0.title) }
            extras.append(HeadsetSetting(id: Self.soundQualitySettingID, title: "Audio Priority", page: .sound,
                                         value: .choice(id: String(preference.rawValue), options: options)))
        }
        if model.lowLatency, let on = lowLatency {
            extras.append(HeadsetSetting(id: Self.lowLatencySettingID, title: "Low Latency", page: .sound,
                                         value: .toggle(on)))
        }
        if model.autoPause, let on = autoPause {
            extras.append(HeadsetSetting(id: Self.autoPauseSettingID, title: "Pause When Removed", page: .controls,
                                         value: .toggle(on)))
        }
        extras += Self.gestureIDs.compactMap(gestureSetting)
        if model.dualConnect, let on = dualConnect {
            extras.append(HeadsetSetting(id: Self.dualConnectSettingID, title: "Dual-Device Connection", page: .device,
                                         value: .toggle(on)))
        }
        snapshot.extras = extras
    }

    // MARK: Ready

    private func checkReady() {
        guard snapshot.isHandshakeComplete, !hasAnnouncedReady, batteryReported else { return }
        if model?.noise != nil, !noiseReported { return }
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
        for timer in [replyTimer, settleTimer, readyTimer, refreshTimer, readBackTimer] { timer?.cancel() }
        replyTimer = nil
        settleTimer = nil
        readyTimer = nil
        refreshTimer = nil
        readBackTimer = nil
    }

    private func trace(_ message: String) { log?(message) }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    static func describe(_ selection: HeadsetNoiseSelection) -> String {
        selection.mode.rawValue + (selection.level.map { "/\($0.rawValue)" } ?? "")
    }
}
