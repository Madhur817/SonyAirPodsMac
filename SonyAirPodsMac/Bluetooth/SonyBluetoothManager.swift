//
//  SonyBluetoothManager.swift
//  SonyAirPodsMac
//
//  Finds a connected Sony headset, opens the MDR RFCOMM control channel,
//  runs the Init handshake and turns user intents into MDR commands.
//
//  Threading: IOBluetooth delivers connect notifications and RFCOMM delegate
//  callbacks on the main run loop, so this class is used only from the main
//  thread.
//

import Foundation
import IOBluetooth

/// Something the user asked for. Resolved to bytes at send time, because the
/// payload depends on the protocol version learned in the handshake.
enum SonyIntent {
    case applySoundMode
    case setUpscaling(Bool)
    case setSpeakToChat(Bool)
    case setEqualizer(SonyEQPreset)
    case refreshStatus

    /// Intents with the same key replace each other while queued.
    fileprivate var coalescingKey: String {
        switch self {
        case .applySoundMode: return "soundMode"
        case .setUpscaling: return "upscaling"
        case .setSpeakToChat: return "speakToChat"
        case .setEqualizer: return "equalizer"
        case .refreshStatus: return "refresh"
        }
    }
}

final class SonyBluetoothManager: NSObject {

    // MARK: Callbacks (main thread)

    /// A supported headset connected and its first status is in (or timed out):
    /// time to show the connection HUD.
    var onDeviceReady: (() -> Void)?
    /// The headset disconnected.
    var onDeviceDisconnected: (() -> Void)?

    // MARK: Tunables

    private let handshakeTimeout: TimeInterval = 2.5
    private let readyAnnouncementTimeout: TimeInterval = 2.0
    private let maxOpenAttempts = 3

    // MARK: State

    let state: SonyHeadphoneState
    private let engine: SonyProtocolEngine

    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotification: IOBluetoothUserNotification?

    private var device: IOBluetoothDevice?
    private var channel: IOBluetoothRFCOMMChannel?

    private struct ChannelCandidate {
        let channelID: BluetoothRFCOMMChannelID
        let versionHint: SonyProtocolVersion
    }

    private var candidates: [ChannelCandidate] = []
    private var candidateIndex = 0
    private var openAttempts = 0
    private var isOpening = false
    private var sdpQueryInFlight = false

    private var ancLayout: SonyANCLayout?
    /// A sound-mode change waiting for the first ANC reply, because the
    /// payload layout differs between models and isn't known yet.
    private var soundModeAwaitingLayout = false
    private var layoutFallbackTimer: DispatchWorkItem?
    private var pendingIntents: [SonyIntent] = []
    private var handshakeTimer: DispatchWorkItem?
    private var readyTimer: DispatchWorkItem?
    private var hasAnnouncedConnection = false

    // MARK: Init

    init(state: SonyHeadphoneState) {
        self.state = state
        self.engine = SonyProtocolEngine()
        super.init()

        engine.transmit = { [weak self] bytes in
            guard let self = self else { return false }
            let ok = self.write(bytes)
            self.log("TX \(DiagnosticLog.hex(bytes))\(ok ? "" : "  (write failed)")")
            return ok
        }
        engine.onFrame = { [weak self] frame in self?.handle(frame) }
        engine.onFramingError = { [weak self] error in
            self?.log("dropped malformed frame: \(error)")
        }
        engine.onCommandDropped = { [weak self] payload in
            self?.log("no ACK after retries, dropped: \(DiagnosticLog.hex(payload))")
        }
    }

    deinit {
        stop()
    }

    // MARK: Lifecycle

    func start() {
        guard connectNotification == nil else { return }
        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(bluetoothDeviceConnected(_:device:))
        )
        // Pick up a headset that was already connected when the app launched.
        attachToFirstConnectedSonyDevice()
    }

    func stop() {
        connectNotification?.unregister()
        connectNotification = nil
        detach()
    }

    // MARK: Public API (main thread)

    /// Opens the control channel if Sony closed it while idle. Call when the
    /// popover opens or before any user-triggered command.
    func ensureControlChannel() {
        guard let device = device, device.isConnected() else { return }
        if let channel = channel, channel.isOpen() { return }
        guard !isOpening else { return }

        if candidates.isEmpty {
            candidates = Self.channelCandidates(for: device)
            candidateIndex = 0
        }
        guard candidateIndex < candidates.count else {
            if !sdpQueryInFlight {
                sdpQueryInFlight = true
                state.isConnecting = true
                let status = device.performSDPQuery(self, uuids: Self.sonyServiceUUIDs)
                if status != kIOReturnSuccess {
                    sdpQueryInFlight = false
                    state.isConnecting = false
                    state.lastError = "Service discovery failed (\(status))."
                }
            }
            return
        }
        openChannel(on: device, candidate: candidates[candidateIndex])
    }

    func refreshStatus() {
        perform(.refreshStatus)
    }

    func setSoundMode(_ mode: SoundMode) {
        log("user: sound mode -> \(mode.rawValue) (channel open: \(state.isRFCOMMChannelOpen), handshake: \(state.isHandshakeComplete))")
        state.soundMode = mode
        perform(.applySoundMode)
    }

    /// Advances Noise Cancelling -> Ambient -> Off. Returns the new mode, or
    /// nil if no supported headset is connected.
    @discardableResult
    func cycleSoundMode() -> SoundMode? {
        guard state.isDeviceConnected else { return nil }
        let next = state.soundMode.next
        setSoundMode(next)
        return next
    }

    func setAmbientLevel(_ level: Int) {
        state.ambientLevel = min(max(level, SonyCommand.ambientLevelRange.lowerBound),
                                 SonyCommand.ambientLevelRange.upperBound)
        if state.soundMode == .ambientSound { perform(.applySoundMode) }
    }

    func setFocusOnVoice(_ enabled: Bool) {
        state.focusOnVoice = enabled
        if state.soundMode == .ambientSound { perform(.applySoundMode) }
    }

    func setDSEE(_ enabled: Bool) {
        state.dseeEnabled = enabled
        perform(.setUpscaling(enabled))
    }

    func setSpeakToChat(_ enabled: Bool) {
        state.speakToChatEnabled = enabled
        perform(.setSpeakToChat(enabled))
    }

    func setEqualizer(_ preset: SonyEQPreset) {
        state.equalizerPreset = preset
        perform(.setEqualizer(preset))
    }

    // MARK: Intent dispatch

    private func perform(_ intent: SonyIntent) {
        guard state.isDeviceConnected else { return }
        if state.isHandshakeComplete, let channel = channel, channel.isOpen(), let version = state.protocolVersion {
            send(intent, version: version)
        } else {
            // Silent reconnect: queue the command and fire it after the handshake.
            pendingIntents.removeAll { $0.coalescingKey == intent.coalescingKey }
            pendingIntents.append(intent)
            ensureControlChannel()
        }
    }

    private func send(_ intent: SonyIntent, version: SonyProtocolVersion) {
        let layout = ancLayout ?? .defaultLayout(for: version)
        switch intent {
        case .applySoundMode:
            if ancLayout == nil {
                deferSoundModeUntilLayoutKnown()
                return
            }
            engine.send(SonyCommand.setSoundMode(state.soundMode,
                                                 focusOnVoice: state.focusOnVoice,
                                                 ambientLevel: state.ambientLevel,
                                                 layout: layout))
        case .setUpscaling(let enabled):
            engine.send(SonyCommand.setUpscaling(enabled, version: version))
        case .setSpeakToChat(let enabled):
            engine.send(SonyCommand.setSpeakToChat(enabled, version: version))
        case .setEqualizer(let preset):
            engine.send(SonyCommand.setEqualizerPreset(preset, version: version))
        case .refreshStatus:
            sendStatusQueries(version: version)
        }
    }

    private func deferSoundModeUntilLayoutKnown() {
        guard !soundModeAwaitingLayout else { return }
        soundModeAwaitingLayout = true
        layoutFallbackTimer?.cancel()
        let fallback = DispatchWorkItem { [weak self] in
            guard let self = self, self.soundModeAwaitingLayout,
                  let version = self.state.protocolVersion else { return }
            // The headset never reported its ANC state; use the default layout.
            self.soundModeAwaitingLayout = false
            self.ancLayout = .defaultLayout(for: version)
            self.send(.applySoundMode, version: version)
        }
        layoutFallbackTimer = fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: fallback)
    }

    private func sendStatusQueries(version: SonyProtocolVersion) {
        if state.deviceForm == .earbuds {
            engine.send(SonyCommand.batteryRequest(.dual, version: version))
            engine.send(SonyCommand.batteryRequest(.chargingCase, version: version))
        } else {
            engine.send(SonyCommand.batteryRequest(.single, version: version))
        }

        switch version {
        case .v1:
            engine.send(SonyCommand.soundModeRequest(layout: ancLayout ?? .defaultLayout(for: .v1)))
        case .v2:
            if let layout = ancLayout {
                engine.send(SonyCommand.soundModeRequest(layout: layout))
            } else {
                // v2 models use one of two ANC sub-commands. Ask with both; the
                // reply tells us which one this headset speaks (0x17 wins).
                engine.send(SonyCommand.soundModeRequest(layout: .v2(subcode: 0x15, hasWindByte: false)))
                engine.send(SonyCommand.soundModeRequest(layout: .v2(subcode: 0x17, hasWindByte: false)))
            }
        }

        engine.send(SonyCommand.upscalingRequest(version: version))
        engine.send(SonyCommand.speakToChatRequest(version: version))
        engine.send(SonyCommand.equalizerRequest(version: version))
    }

    // MARK: Device discovery

    @objc private func bluetoothDeviceConnected(_ notification: IOBluetoothUserNotification,
                                                device: IOBluetoothDevice) {
        guard self.device == nil else { return }
        if Self.isSonyHeadset(device) {
            attach(device)
        }
    }

    @objc private func bluetoothDeviceDisconnected(_ notification: IOBluetoothUserNotification,
                                                   device: IOBluetoothDevice) {
        guard device == self.device else { return }
        log("device disconnected")
        detach()
        state.markDisconnected()
        onDeviceDisconnected?()
        // Another Sony device may still be connected.
        attachToFirstConnectedSonyDevice()
    }

    private func attachToFirstConnectedSonyDevice() {
        guard device == nil,
              let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return }
        if let sony = paired.first(where: { $0.isConnected() && Self.isSonyHeadset($0) }) {
            attach(sony)
        }
    }

    private func attach(_ newDevice: IOBluetoothDevice) {
        detach()
        device = newDevice
        disconnectNotification = newDevice.register(
            forDisconnectNotification: self,
            selector: #selector(bluetoothDeviceDisconnected(_:device:))
        )

        state.resetForNewDevice(name: newDevice.name ?? "Sony Headphones",
                                address: newDevice.addressString ?? "")
        log("attached \(state.deviceName) [\(state.deviceForm)]")
        state.isDeviceConnected = true
        hasAnnouncedConnection = false

        // Show the HUD as soon as the first battery reading arrives, or after
        // a short timeout with whatever we have.
        let ready = DispatchWorkItem { [weak self] in self?.announceConnectionIfNeeded() }
        readyTimer = ready
        DispatchQueue.main.asyncAfter(deadline: .now() + readyAnnouncementTimeout, execute: ready)

        perform(.refreshStatus)
    }

    private func detach() {
        handshakeTimer?.cancel()
        handshakeTimer = nil
        readyTimer?.cancel()
        readyTimer = nil
        disconnectNotification?.unregister()
        disconnectNotification = nil
        if let channel = channel {
            channel.setDelegate(nil)
            if channel.isOpen() { channel.close() }
        }
        channel = nil
        device = nil
        candidates = []
        candidateIndex = 0
        openAttempts = 0
        isOpening = false
        sdpQueryInFlight = false
        ancLayout = nil
        soundModeAwaitingLayout = false
        layoutFallbackTimer?.cancel()
        layoutFallbackTimer = nil
        pendingIntents.removeAll()
        engine.reset()
    }

    private func announceConnectionIfNeeded() {
        guard !hasAnnouncedConnection, state.isDeviceConnected else { return }
        hasAnnouncedConnection = true
        readyTimer?.cancel()
        readyTimer = nil
        onDeviceReady?()
    }

    // MARK: SDP

    private static let sonyServiceUUIDs: [IOBluetoothSDPUUID] = [
        sdpUUID(SonyServiceUUID.mdrV2),
        sdpUUID(SonyServiceUUID.mdrV1)
    ].compactMap { $0 }

    private static func sdpUUID(_ string: String) -> IOBluetoothSDPUUID? {
        guard let uuid = UUID(uuidString: string) else { return nil }
        var raw = uuid.uuid
        return withUnsafeBytes(of: &raw) { buffer in
            IOBluetoothSDPUUID(bytes: buffer.baseAddress, length: buffer.count)
        }
    }

    /// RFCOMM channels for the MDR services found in the device's (cached)
    /// SDP records, v2 first.
    private static func channelCandidates(for device: IOBluetoothDevice) -> [ChannelCandidate] {
        var result: [ChannelCandidate] = []
        let services: [(String, SonyProtocolVersion)] = [(SonyServiceUUID.mdrV2, .v2),
                                                         (SonyServiceUUID.mdrV1, .v1)]
        for (uuidString, version) in services {
            guard let uuid = sdpUUID(uuidString),
                  let record = device.getServiceRecord(for: uuid) else { continue }
            var channelID: BluetoothRFCOMMChannelID = 0
            if record.getRFCOMMChannelID(&channelID) == kIOReturnSuccess,
               !result.contains(where: { $0.channelID == channelID }) {
                result.append(ChannelCandidate(channelID: channelID, versionHint: version))
            }
        }
        return result
    }

    private static func isSonyHeadset(_ device: IOBluetoothDevice) -> Bool {
        if sonyServiceUUIDs.contains(where: { device.getServiceRecord(for: $0) != nil }) {
            return true
        }
        // SDP records may not be cached yet for a freshly paired device; fall
        // back to Sony's model naming and let the SDP query confirm later.
        let name = (device.name ?? "").uppercased()
        return ["WH-1000XM", "WF-1000XM", "WH-CH720N", "LINKBUDS"].contains { name.contains($0) }
    }

    /// IOBluetoothDevice async SDP callback (informal protocol).
    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        guard device == self.device else { return }
        sdpQueryInFlight = false
        candidates = Self.channelCandidates(for: device)
        candidateIndex = 0
        if candidates.isEmpty {
            state.isConnecting = false
            state.lastError = status == kIOReturnSuccess
                ? "This device doesn't expose Sony's control service."
                : "Service discovery failed (\(status))."
            pendingIntents.removeAll()
        } else {
            ensureControlChannel()
        }
    }

    // MARK: RFCOMM

    private func openChannel(on device: IOBluetoothDevice, candidate: ChannelCandidate) {
        log("opening RFCOMM channel \(candidate.channelID) (SDP hint \(candidate.versionHint.rawValue))")
        isOpening = true
        openAttempts += 1
        state.isConnecting = true

        var newChannel: IOBluetoothRFCOMMChannel?
        let status = device.openRFCOMMChannelAsync(&newChannel,
                                                   withChannelID: candidate.channelID,
                                                   delegate: self)
        if status == kIOReturnSuccess {
            channel = newChannel
        } else {
            channelOpenFailed(status: status)
        }
    }

    private func channelOpenFailed(status: IOReturn) {
        log("RFCOMM open failed (\(status))")
        isOpening = false
        channel = nil
        if candidateIndex + 1 < candidates.count {
            // The other MDR service may be the one this model answers on.
            candidateIndex += 1
            ensureControlChannel()
        } else if openAttempts < maxOpenAttempts {
            candidateIndex = 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.ensureControlChannel()
            }
        } else {
            openAttempts = 0
            candidateIndex = 0
            state.isConnecting = false
            state.lastError = "Couldn't open the headset's control channel (\(status))."
            pendingIntents.removeAll()
        }
    }

    private func write(_ bytes: [UInt8]) -> Bool {
        guard let channel = channel, channel.isOpen() else { return false }
        var buffer = bytes
        let mtu = max(Int(channel.getMTU()), 1)
        var offset = 0
        var ok = true
        buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { ok = false; return }
            while offset < raw.count {
                let chunk = min(mtu, raw.count - offset)
                if channel.writeSync(base + offset, length: UInt16(chunk)) != kIOReturnSuccess {
                    ok = false
                    return
                }
                offset += chunk
            }
        }
        return ok
    }

    // MARK: Handshake

    private func beginHandshake() {
        engine.reset()
        engine.send(SonyCommand.initRequest())

        handshakeTimer?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self = self, !self.state.isHandshakeComplete else { return }
            // No Init reply. Fall back to what the SDP record suggested.
            let hint = self.candidates.indices.contains(self.candidateIndex)
                ? self.candidates[self.candidateIndex].versionHint : .v1
            self.log("no Init reply; assuming protocol \(hint.rawValue)")
            self.completeHandshake(version: self.state.protocolVersion ?? hint)
        }
        handshakeTimer = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + handshakeTimeout, execute: timeout)
    }

    private func completeHandshake(version: SonyProtocolVersion) {
        handshakeTimer?.cancel()
        handshakeTimer = nil
        if state.protocolVersion != version { ancLayout = nil }
        log("handshake complete: protocol \(version.rawValue), queued intents \(pendingIntents.count)")
        state.protocolVersion = version
        state.isHandshakeComplete = true
        state.isConnecting = false
        state.lastError = nil
        openAttempts = 0

        let queued = pendingIntents
        pendingIntents.removeAll()
        // Status first so the UI fills in, then the user's queued changes.
        // The device answers commands in order, so a queued change always
        // lands after the status replies and wins.
        let hasRefresh = queued.contains { if case .refreshStatus = $0 { return true } else { return false } }
        if !hasRefresh { sendStatusQueries(version: version) }
        for intent in queued { send(intent, version: version) }
    }

    // MARK: Incoming

    private func handle(_ frame: MDRFrame) {
        guard let event = SonyPayloadDecoder.decode(frame.payload, version: state.protocolVersion) else {
            log("   payload not decoded: \(DiagnosticLog.hex(frame.payload))")
            return
        }
        log("   decoded \(event)")
        switch event {
        case .protocolInfo(let version):
            if !state.isHandshakeComplete { completeHandshake(version: version) }

        case let .battery(kind, level, charging, rightLevel, rightCharging):
            switch kind {
            case .single:
                state.battery = BatteryReading(level: level, isCharging: charging)
            case .dual:
                state.deviceForm = .earbuds
                state.leftBattery = level > 0 ? BatteryReading(level: level, isCharging: charging) : nil
                if let r = rightLevel, r > 0 {
                    state.rightBattery = BatteryReading(level: r, isCharging: rightCharging ?? false)
                } else {
                    state.rightBattery = nil
                }
            case .chargingCase:
                state.caseBattery = BatteryReading(level: level, isCharging: charging)
            }
            announceConnectionIfNeeded()

        case let .soundMode(mode, focusOnVoice, level, layout):
            if ancLayout != layout { log("ANC layout learned: \(layout)") }
            ancLayout = layout
            if soundModeAwaitingLayout {
                // The user already picked a mode; apply it instead of
                // showing the headset's old one.
                soundModeAwaitingLayout = false
                layoutFallbackTimer?.cancel()
                layoutFallbackTimer = nil
                if let version = state.protocolVersion { send(.applySoundMode, version: version) }
                return
            }
            state.soundMode = mode
            state.focusOnVoice = focusOnVoice
            if SonyCommand.ambientLevelRange.contains(level) {
                state.ambientLevel = level
            }

        case .upscaling(let enabled):
            state.supportsDSEE = true
            state.dseeEnabled = enabled

        case .speakToChat(let enabled):
            state.supportsSpeakToChat = true
            state.speakToChatEnabled = enabled

        case .equalizer(let preset):
            state.supportsEqualizer = true
            state.equalizerPreset = preset
        }
    }

    // MARK: Helpers

    private func log(_ message: String) {
        DiagnosticLog.shared.log(message)
    }

    /// Snapshot of the connection plus the recent packet trace, for bug reports.
    func diagnosticsReport() -> String {
        let info = Bundle.main.infoDictionary
        let appVersion = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        var header = [
            "SonyAirPodsMac \(appVersion) on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Device: \(state.deviceName.isEmpty ? "none" : state.deviceName) [\(state.deviceForm)]",
            "Connected: \(state.isDeviceConnected)  RFCOMM open: \(state.isRFCOMMChannelOpen)  handshake: \(state.isHandshakeComplete)",
            "Protocol: \(state.protocolVersion?.rawValue ?? "unknown")  ANC layout: \(ancLayout.map { "\($0)" } ?? "unknown")",
            "UI state: mode=\(state.soundMode.rawValue) ambient=\(state.ambientLevel) voice=\(state.focusOnVoice)",
            "RFCOMM candidates: " + candidates.map { "ch\($0.channelID)/\($0.versionHint.rawValue)" }.joined(separator: ", ")
        ]
        if let error = state.lastError { header.append("Last error: \(error)") }
        return header.joined(separator: "\n") + "\n\n--- trace (TX = Mac to headset, RX = headset to Mac) ---\n"
            + DiagnosticLog.shared.text
    }
}

// MARK: - IOBluetoothRFCOMMChannelDelegate

extension SonyBluetoothManager: IOBluetoothRFCOMMChannelDelegate {

    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        guard rfcommChannel === channel else { return }
        isOpening = false
        if error == kIOReturnSuccess {
            state.isRFCOMMChannelOpen = true
            beginHandshake()
        } else {
            channelOpenFailed(status: error)
        }
    }

    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!,
                           data dataPointer: UnsafeMutableRawPointer!,
                           length dataLength: Int) {
        guard rfcommChannel === channel, let dataPointer = dataPointer, dataLength > 0 else { return }
        let bytes = Array(UnsafeRawBufferPointer(start: dataPointer, count: dataLength))
        log("RX \(DiagnosticLog.hex(bytes))")
        engine.receive(bytes)
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        guard rfcommChannel === channel else { return }
        log("RFCOMM channel closed by headset (device still connected: \(device?.isConnected() ?? false))")
        // Sony closes idle control channels while A2DP stays up. Keep the
        // device "connected" and reopen lazily on the next interaction.
        channel = nil
        isOpening = false
        handshakeTimer?.cancel()
        handshakeTimer = nil
        engine.reset()
        if soundModeAwaitingLayout {
            soundModeAwaitingLayout = false
            layoutFallbackTimer?.cancel()
            layoutFallbackTimer = nil
            pendingIntents.append(.applySoundMode)
        }
        state.isRFCOMMChannelOpen = false
        state.isHandshakeComplete = false
        state.isConnecting = false
        state.isDeviceConnected = device?.isConnected() ?? false
    }
}
