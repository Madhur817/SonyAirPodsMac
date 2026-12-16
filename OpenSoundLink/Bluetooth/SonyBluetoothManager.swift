//
//  SonyBluetoothManager.swift
//  OpenSoundLink
//
//  IOBluetooth adapter: finds a connected Sony headset, discovers and opens
//  its MDR RFCOMM control channel, and hosts a SonyDeviceSession (all
//  protocol logic lives there, testable without Bluetooth). Mirrors the
//  session's status into SonyHeadphoneState for the UI.
//
//  Threading: this class is used from the main thread. IOBluetooth can deliver
//  delegate callbacks on its own queue, so every callback hops to main first.
//
//  Connection policy (as in Open Sound Connect): keep the control channel
//  open while the headset is connected. When it drops or fails to open,
//  reconnect on our own with growing delays (1, 2, 4, 8, 15, 30 s) instead of
//  waiting for the user to click something.
//

import Foundation
import IOBluetooth

final class SonyBluetoothManager: NSObject {

    // MARK: Callbacks (main thread)

    /// A supported headset connected and its first status is in (or timed out):
    /// time to show the connection HUD.
    var onDeviceReady: (() -> Void)?
    /// The headset disconnected.
    var onDeviceDisconnected: (() -> Void)?

    // MARK: State

    let state: SonyHeadphoneState
    private var session: SonyDeviceSession?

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
    private var sdpQueryInFlight = false
    /// An RFCOMM open is in flight. IOBluetooth may report its completion
    /// before `openRFCOMMChannelAsync` returns, i.e. before `channel` is set.
    private var isOpeningChannel = false
    private var openTimeout: DispatchWorkItem?
    private var sdpTimeout: DispatchWorkItem?
    private let channelOpenTimeout: TimeInterval = 12
    private let openPollInterval: TimeInterval = 0.5
    private var openStartedAt: Date?
    private let sdpQueryTimeout: TimeInterval = 12
    /// When the current channel opened (to tell a flapping channel from one
    /// that was simply idle for a long time).
    private var channelOpenedAt: Date?

    // Automatic reconnection while the headset stays connected.
    private let reconnectDelays: [TimeInterval] = [1, 2, 4, 8, 15, 30]
    private var reconnectAttempt = 0
    private var reconnectWork: DispatchWorkItem?

    /// Buffers handed to `writeAsync`, freed when the write completes.
    private var pendingWrites: [UnsafeMutableRawPointer: Int] = [:]

    // MARK: Init

    init(state: SonyHeadphoneState) {
        self.state = state
        super.init()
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
        reconnectWork?.cancel()
        reconnectWork = nil
        reconnectAttempt = 0
        session?.ensureChannelOpen()
    }

    func refreshStatus() { session?.refreshStatus() }

    func setSoundMode(_ mode: SoundMode) { session?.setSoundMode(mode) }

    /// Advances Noise Cancelling -> Ambient -> Off. Returns the new mode, or
    /// nil if no supported headset is connected.
    @discardableResult
    func cycleSoundMode() -> SoundMode? {
        guard state.isDeviceConnected, let session = session else { return nil }
        return session.cycleSoundMode()
    }

    func setAmbientLevel(_ level: Int) { session?.setAmbientLevel(level) }
    func setFocusOnVoice(_ enabled: Bool) { session?.setFocusOnVoice(enabled) }
    func setDSEE(_ enabled: Bool) { session?.setDSEE(enabled) }
    func setSpeakToChat(_ enabled: Bool) { session?.setSpeakToChat(enabled) }
    func setEqualizer(_ preset: SonyEQPreset) { session?.setEqualizer(preset) }

    func setEqualizerPreset(id: UInt8) { session?.setEqualizerPreset(id: id) }
    func setEqualizerBands(_ bands: [Int], clearBass: Int?) { session?.setEqualizerBands(bands, clearBass: clearBass) }
    func setConnectionPriority(_ value: ConnectionPriority) { session?.setConnectionPriority(value) }
    func setSpeakToChatOptions(_ options: SpeakToChatOptions) { session?.setSpeakToChatOptions(options) }

    /// Sends the settings of `scene` this headset has and skips the rest.
    /// Does nothing without a headset; while the control channel reconnects
    /// the changes wait in the session's queue, like the setters above.
    func applyScene(_ scene: SoundScene) {
        guard state.isDeviceConnected, let session = session else { return }
        ensureControlChannel()
        session.apply(scene)
    }

    // Device settings
    func setAutoPowerOff(_ id: UInt8) { session?.setAutoPowerOff(id) }
    func setAutoPause(_ enabled: Bool) { session?.setAutoPause(enabled) }
    func setVoiceGuidance(_ enabled: Bool) { session?.setVoiceGuidance(enabled) }
    func setVoiceGuidanceVolume(_ value: Int) { session?.setVoiceGuidanceVolume(value) }
    func setGeneralSetting(slot: UInt8, value: Bool) { session?.setGeneralSetting(slot: slot, value: value) }
    func setPairingMode(_ enabled: Bool) { session?.setPairingMode(enabled) }
    func powerOff() { session?.powerOff() }
    func forgetPairedDevice(_ address: String) { session?.forgetPairedDevice(address) }

    /// Multipoint: switch audio back to this Mac when another device takes it.
    /// Persisted; applied to every session.
    var pinPlaybackToThisMac: Bool {
        get { UserDefaults.standard.bool(forKey: Self.pinKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.pinKey)
            session?.pinPlaybackToLocalDevice = newValue
        }
    }
    private static let pinKey = "pinPlaybackToThisMac"

    // Button controls
    func setButtonFunctions(_ assignment: ButtonAssignment) { session?.setButtonFunctions(assignment) }
    func setAmbientButtonCycle(_ cycle: AmbientButtonCycle) { session?.setAmbientButtonCycle(cycle) }
    func setTouchSensor(_ enabled: Bool) { session?.setTouchSensor(enabled) }

    // Adaptive sound, NC Optimizer, listening mode, playback
    func selectAmbientSound(adaptive: Bool) { session?.selectAmbientSound(adaptive: adaptive) }
    func setAdaptiveSensitivity(_ sensitivity: AdaptiveSensitivity) { session?.setAdaptiveSensitivity(sensitivity) }
    func startNCOptimizer() { session?.startNCOptimizer() }
    func cancelNCOptimizer() { session?.cancelNCOptimizer() }
    func setListeningMode(_ mode: ListeningMode) { session?.setListeningMode(mode) }
    func setBackgroundMusicRoom(_ room: BGMRoomSize) { session?.setBackgroundMusicRoom(room) }
    func setVolume(_ volume: Int) { session?.setVolume(volume) }
    func sendPlaybackControl(_ control: PlaybackControl) { session?.sendPlaybackControl(control) }
    /// Sound pressure, playback and volume, while a page showing them is open.
    func refreshLiveReadings() { session?.refreshLiveReadings() }

    // Multipoint
    func switchPlaybackSource(to address: String) { session?.switchPlaybackSource(to: address) }
    func connectPairedDevice(_ address: String) { session?.connectPairedDevice(address) }
    func disconnectPairedDevice(_ address: String) { session?.disconnectPairedDevice(address) }

    /// Snapshot of the connection plus the recent packet trace, for bug reports.
    func diagnosticsReport() -> String {
        let info = Bundle.main.infoDictionary
        let appVersion = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        let device = state.deviceName.isEmpty ? "none" : state.deviceName
        let battery = "Battery: single=\(describe(state.battery)) L=\(describe(state.leftBattery)) "
            + "R=\(describe(state.rightBattery)) case=\(describe(state.caseBattery))"
        let channels: [String] = candidates.map { "ch\($0.channelID)/\($0.versionHint.rawValue)" }
        var header: [String] = []
        header.append("\(AppInfo.name) \(appVersion) on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        header.append("Device: \(device)  connected: \(state.isDeviceConnected)")
        header.append(session?.diagnosticsSummary ?? "No session")
        header.append("UI state: mode=\(state.soundMode.rawValue) ambient=\(state.ambientLevel) voice=\(state.focusOnVoice)")
        header.append(battery)
        header.append(controlsSummary())
        header.append("RFCOMM candidates: " + channels.joined(separator: ", "))
        if let error = state.lastError { header.append("Last error: \(error)") }
        return header.joined(separator: "\n") + "\n\n--- trace (TX = Mac to headset, RX = headset to Mac) ---\n"
            + DiagnosticLog.shared.text
    }

    private func controlsSummary() -> String {
        var buttons = "-"
        if let b = state.buttonFunctions { buttons = b.left.rawValue + "/" + b.right.rawValue }
        var ambient = "-"
        if let c = state.ambientButtonCycle { ambient = String(describing: c) }
        var touch = "-"
        if let t = state.touchSensorEnabled { touch = String(t) }
        var paired = "-"
        if let d = state.pairedDevices { paired = String(d.count) }
        return "Controls: buttons=" + buttons + " ambientButton=" + ambient
            + " touch=" + touch + " pairedDevices=" + paired
    }

    private func describe(_ reading: BatteryReading?) -> String {
        guard let r = reading else { return "-" }
        return "\(r.level)%\(r.isCharging ? "+" : "")"
    }

    // MARK: Device discovery

    @objc private func bluetoothDeviceConnected(_ notification: IOBluetoothUserNotification,
                                                device: IOBluetoothDevice) {
        onMain { [weak self] in
            guard let self = self, self.device == nil, Self.isSonyHeadset(device) else { return }
            self.attach(device)
        }
    }

    @objc private func bluetoothDeviceDisconnected(_ notification: IOBluetoothUserNotification,
                                                   device: IOBluetoothDevice) {
        onMain { [weak self] in
            guard let self = self, device == self.device else { return }
            self.log("device disconnected")
            self.detach()
            self.state.markDisconnected()
            self.onDeviceDisconnected?()
            // Another Sony device may still be connected.
            self.attachToFirstConnectedSonyDevice()
        }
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

        let name = newDevice.name ?? "Sony Headphones"
        state.resetForNewDevice(name: name, address: newDevice.addressString ?? "")
        state.isDeviceConnected = true
        log("attached \(name)")

        reconnectAttempt = 0
        let session = SonyDeviceSession(deviceName: name, transport: self, timing: .live)
        session.localAddress = IOBluetoothHostController.default()?.addressAsString()
        state.localDeviceAddress = session.localAddress
        session.log = { DiagnosticLog.shared.log($0) }
        session.onStatusChange = { [weak self] status in self?.state.apply(status) }
        session.onReady = { [weak self] in
            guard let self = self, self.state.isDeviceConnected, self.state.isHandshakeComplete else { return }
            self.onDeviceReady?()
        }
        session.pinPlaybackToLocalDevice = pinPlaybackToThisMac
        self.session = session
        state.apply(session.status)

        session.refreshStatus()
    }

    private func detach() {
        disconnectNotification?.unregister()
        disconnectNotification = nil
        tearDownChannel()
        device = nil
        session = nil
        candidates = []
        candidateIndex = 0
        sdpQueryInFlight = false
        isOpeningChannel = false
        openTimeout?.cancel()
        sdpTimeout?.cancel()
        reconnectWork?.cancel()
        reconnectWork = nil
        reconnectAttempt = 0
    }

    /// Closes our channel object (if any) without callbacks and frees any
    /// write buffers still queued on it.
    private func tearDownChannel() {
        if let channel = channel {
            channel.setDelegate(nil)
            if channel.isOpen() { channel.close() }
        }
        channel = nil
        channelOpenedAt = nil
        for (pointer, _) in pendingWrites { pointer.deallocate() }
        pendingWrites.removeAll()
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
        return ["WH-1000XM", "WF-1000XM", "WH-CH", "WF-C", "LINKBUDS"].contains { name.contains($0) }
    }

    /// IOBluetoothDevice async SDP callback (informal protocol).
    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        onMain { [weak self] in self?.handleSDPComplete(device, status: status) }
    }

    private func handleSDPComplete(_ device: IOBluetoothDevice?, status: IOReturn) {
        guard let device = device, device == self.device, sdpQueryInFlight else { return }
        sdpQueryInFlight = false
        sdpTimeout?.cancel()
        candidates = Self.channelCandidates(for: device)
        candidateIndex = 0
        if candidates.isEmpty {
            openFailed(status == kIOReturnSuccess
                ? "This device doesn't expose Sony's control service."
                : "Service discovery failed (\(status)).", retry: status != kIOReturnSuccess)
        } else {
            openNextCandidate()
        }
    }

    // MARK: RFCOMM opening

    private func openNextCandidate() {
        guard let device = device, device.isConnected() else {
            openFailed("Headset is not connected.", retry: false)
            return
        }
        guard !isOpeningChannel else { return } // one open at a time per channel object

        if candidates.isEmpty {
            candidates = Self.channelCandidates(for: device)
            candidateIndex = 0
        }
        guard candidateIndex < candidates.count else {
            guard !sdpQueryInFlight else { return }
            sdpQueryInFlight = true
            log("no cached MDR service record; running SDP query")
            let status = device.performSDPQuery(self, uuids: Self.sonyServiceUUIDs)
            if status != kIOReturnSuccess {
                sdpQueryInFlight = false
                openFailed("Service discovery failed (\(status)).", retry: true)
            } else {
                let timeout = DispatchWorkItem { [weak self] in
                    guard let self = self, self.sdpQueryInFlight else { return }
                    self.sdpQueryInFlight = false
                    self.log("SDP query timed out")
                    self.openFailed("The headset didn't answer service discovery.", retry: true)
                }
                sdpTimeout = timeout
                DispatchQueue.main.asyncAfter(deadline: .now() + sdpQueryTimeout, execute: timeout)
            }
            return
        }

        let candidate = candidates[candidateIndex]
        session?.versionHint = candidate.versionHint
        log("opening RFCOMM channel \(candidate.channelID) (SDP hint \(candidate.versionHint.rawValue))")

        tearDownChannel()
        isOpeningChannel = true
        var newChannel: IOBluetoothRFCOMMChannel?
        let status = device.openRFCOMMChannelAsync(&newChannel,
                                                   withChannelID: candidate.channelID,
                                                   delegate: self)
        guard status == kIOReturnSuccess else {
            isOpeningChannel = false
            channelOpenFailed(status: status)
            return
        }
        if channel == nil { channel = newChannel }
        guard isOpeningChannel else { return } // completion already arrived synchronously
        if let open = newChannel, open.isOpen() {
            // Already open (macOS may keep one per device and channel ID):
            // no completion callback may follow.
            log("RFCOMM channel was already open")
            channelDidOpen(open)
            return
        }
        armOpenTimeout()
    }

    /// Waits for the open to finish. Besides the delegate callback, polls
    /// `isOpen()`, in case the completion callback is lost.
    private func armOpenTimeout() {
        openTimeout?.cancel()
        openStartedAt = Date()
        scheduleOpenPoll()
    }

    private func scheduleOpenPoll() {
        let poll = DispatchWorkItem { [weak self] in
            guard let self = self, self.isOpeningChannel else { return }
            if let open = self.channel, open.isOpen() {
                self.log("RFCOMM channel is open (completion callback missed)")
                self.channelDidOpen(open)
                return
            }
            let waited = Date().timeIntervalSince(self.openStartedAt ?? Date())
            guard waited >= self.channelOpenTimeout else {
                self.scheduleOpenPoll()
                return
            }
            self.log("RFCOMM open timed out after \(Int(self.channelOpenTimeout)) s")
            self.isOpeningChannel = false
            self.tearDownChannel()
            self.channelOpenFailed(status: kIOReturnTimeout)
        }
        openTimeout = poll
        DispatchQueue.main.asyncAfter(deadline: .now() + openPollInterval, execute: poll)
    }

    private func channelDidOpen(_ rfcommChannel: IOBluetoothRFCOMMChannel) {
        isOpeningChannel = false
        openTimeout?.cancel()
        reconnectWork?.cancel()
        reconnectWork = nil
        channel = rfcommChannel
        channelOpenedAt = Date()
        log("RFCOMM channel open (MTU \(rfcommChannel.getMTU()))")
        session?.transportDidOpen()
    }

    private func channelOpenFailed(status: IOReturn) {
        log("RFCOMM open failed (\(status))")
        isOpeningChannel = false
        openTimeout?.cancel()
        tearDownChannel()
        if candidateIndex + 1 < candidates.count {
            // The other MDR service (a different channel) may be the one this
            // model answers on.
            candidateIndex += 1
            openNextCandidate()
            return
        }
        candidateIndex = 0
        openFailed(status == kIOReturnTimeout
            ? "The headset didn't answer. If the Sony app is open on your phone, close it."
            : "Couldn't open the headset's control channel (\(status)).", retry: true)
    }

    /// Reports the failure to the session and, while the headset is still
    /// connected, schedules another try.
    private func openFailed(_ message: String, retry: Bool) {
        session?.transportDidFailToOpen(message)
        if retry { scheduleReconnect(reason: message) }
    }

    /// Reconnects on our own with growing delays while the headset stays
    /// connected. A user action (`ensureControlChannel`) restarts the series.
    private func scheduleReconnect(reason: String) {
        reconnectWork?.cancel()
        reconnectWork = nil
        guard let device = device, device.isConnected() else { return }
        guard reconnectAttempt < reconnectDelays.count else {
            log("stopped reconnecting after \(reconnectAttempt) tries; will retry when the menu is opened")
            return
        }
        let delay = reconnectDelays[reconnectAttempt]
        reconnectAttempt += 1
        log("reconnecting in \(Int(delay)) s")
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let device = self.device, device.isConnected(),
                  self.channel == nil, !self.isOpeningChannel else { return }
            self.reconnectWork = nil
            self.session?.ensureChannelOpen()
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// The channel being opened, even if IOBluetooth hands back a different
    /// object for it than `openRFCOMMChannelAsync` did.
    private func isExpected(_ rfcommChannel: IOBluetoothRFCOMMChannel) -> Bool {
        if channel == nil { return true }
        guard candidates.indices.contains(candidateIndex) else { return false }
        return rfcommChannel.getID() == candidates[candidateIndex].channelID
            && rfcommChannel.getDevice() == device
    }

    /// Runs `body` on the main thread: inline if already there, else async.
    private func onMain(_ body: @escaping () -> Void) {
        if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
    }

    private func log(_ message: String) {
        DiagnosticLog.shared.log(message)
    }
}

// MARK: - SonyTransport

extension SonyBluetoothManager: SonyTransport {

    var isOpen: Bool { channel?.isOpen() ?? false }

    func openChannel() {
        openNextCandidate()
    }

    /// Queues the frame with `writeAsync`, so a slow headset never blocks the
    /// main thread (`writeSync` waits for RFCOMM credits).
    func write(_ bytes: [UInt8]) -> Bool {
        guard let channel = channel, channel.isOpen(), !bytes.isEmpty else { return false }
        let mtu = max(Int(channel.getMTU()), 16)
        var offset = 0
        while offset < bytes.count {
            let length = min(mtu, bytes.count - offset)
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 1)
            bytes.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    buffer.copyMemory(from: base.advanced(by: offset), byteCount: length)
                }
            }
            pendingWrites[buffer] = length
            let status = channel.writeAsync(buffer, length: UInt16(length), refcon: buffer)
            if status != kIOReturnSuccess {
                pendingWrites.removeValue(forKey: buffer)
                buffer.deallocate()
                log("RFCOMM write failed (\(status))")
                return false
            }
            offset += length
        }
        return true
    }
}

// MARK: - IOBluetoothRFCOMMChannelDelegate

extension SonyBluetoothManager: IOBluetoothRFCOMMChannelDelegate {

    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        onMain { [weak self] in self?.handleOpenComplete(rfcommChannel, status: error) }
    }

    private func handleOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel?, status error: IOReturn) {
        // May arrive before openRFCOMMChannelAsync has returned the channel.
        guard let rfcommChannel = rfcommChannel,
              rfcommChannel === channel || (isOpeningChannel && isExpected(rfcommChannel)) else { return }
        guard isOpeningChannel else { return } // already handled
        if error == kIOReturnSuccess {
            channelDidOpen(rfcommChannel)
        } else {
            channelOpenFailed(status: error)
        }
    }

    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!,
                           data dataPointer: UnsafeMutableRawPointer!,
                           length dataLength: Int) {
        guard let dataPointer = dataPointer, dataLength > 0 else { return }
        // The buffer is only valid during this call: copy before hopping.
        let bytes = Array(UnsafeRawBufferPointer(start: dataPointer, count: dataLength))
        onMain { [weak self] in
            guard let self = self, rfcommChannel === self.channel else { return }
            self.session?.receive(bytes)
        }
    }

    func rfcommChannelWriteComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!,
                                    refcon: UnsafeMutableRawPointer!,
                                    status error: IOReturn) {
        onMain { [weak self] in
            guard let self = self else { return }
            if let refcon = refcon, self.pendingWrites.removeValue(forKey: refcon) != nil {
                refcon.deallocate()
            }
            if error != kIOReturnSuccess { self.log("RFCOMM write completed with error \(error)") }
        }
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        onMain { [weak self] in
            guard let self = self, rfcommChannel === self.channel else { return }
            if self.isOpeningChannel {
                // Closed before it ever opened: that's a failed open.
                self.isOpeningChannel = false
                self.channelOpenFailed(status: kIOReturnNotOpen)
                return
            }
            let openFor = self.channelOpenedAt.map { Date().timeIntervalSince($0) } ?? 0
            self.log("RFCOMM channel closed by the headset after \(Int(openFor)) s")
            self.tearDownChannel()
            self.session?.transportDidClose()
            let stillConnected = self.device?.isConnected() ?? false
            self.state.isDeviceConnected = stillConnected
            // A channel that stayed up a while starts a fresh series; one that
            // keeps dropping right after opening keeps backing off.
            if openFor > 20 { self.reconnectAttempt = 0 }
            if stillConnected { self.scheduleReconnect(reason: "channel closed") }
        }
    }
}
