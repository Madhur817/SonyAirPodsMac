//
//  SonyBluetoothManager.swift
//  SonyAirPodsMac
//
//  IOBluetooth adapter: finds a connected Sony headset, discovers and opens
//  its MDR RFCOMM control channel, and hosts a SonyDeviceSession (all
//  protocol logic lives there, testable without Bluetooth). Mirrors the
//  session's status into SonyHeadphoneState for the UI.
//
//  Threading: IOBluetooth delivers connect notifications and RFCOMM delegate
//  callbacks on the main run loop, so this class is used only from the main
//  thread.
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

    private let maxOpenAttempts = 3
    private var candidates: [ChannelCandidate] = []
    private var candidateIndex = 0
    private var openAttempts = 0
    private var sdpQueryInFlight = false
    /// An RFCOMM open is in flight. IOBluetooth may report its completion
    /// before `openRFCOMMChannelAsync` returns, i.e. before `channel` is set.
    private var isOpeningChannel = false
    private var openTimeout: DispatchWorkItem?
    private var sdpTimeout: DispatchWorkItem?
    private let channelOpenTimeout: TimeInterval = 15
    private let openPollInterval: TimeInterval = 0.5
    private var openStartedAt: Date?
    private let sdpQueryTimeout: TimeInterval = 10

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

    // Button controls
    func setButtonFunctions(_ assignment: ButtonAssignment) { session?.setButtonFunctions(assignment) }
    func setAmbientButtonCycle(_ cycle: AmbientButtonCycle) { session?.setAmbientButtonCycle(cycle) }
    func setTouchSensor(_ enabled: Bool) { session?.setTouchSensor(enabled) }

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
        header.append("SonyAirPodsMac \(appVersion) on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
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

        let name = newDevice.name ?? "Sony Headphones"
        state.resetForNewDevice(name: name, address: newDevice.addressString ?? "")
        state.isDeviceConnected = true
        log("attached \(name)")

        let session = SonyDeviceSession(deviceName: name, transport: self)
        session.localAddress = IOBluetoothHostController.default()?.addressAsString()
        state.localDeviceAddress = session.localAddress
        session.log = { DiagnosticLog.shared.log($0) }
        session.onStatusChange = { [weak self] status in self?.state.apply(status) }
        session.onReady = { [weak self] in
            guard let self = self, self.state.isDeviceConnected else { return }
            self.onDeviceReady?()
        }
        self.session = session
        state.apply(session.status)

        session.refreshStatus()
    }

    private func detach() {
        disconnectNotification?.unregister()
        disconnectNotification = nil
        if let channel = channel {
            channel.setDelegate(nil)
            if channel.isOpen() { channel.close() }
        }
        channel = nil
        device = nil
        session = nil
        candidates = []
        candidateIndex = 0
        openAttempts = 0
        sdpQueryInFlight = false
        isOpeningChannel = false
        openTimeout?.cancel()
        sdpTimeout?.cancel()
        backgroundRetry?.cancel()
        backgroundRetries = 0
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
        guard device == self.device, sdpQueryInFlight else { return }
        sdpQueryInFlight = false
        sdpTimeout?.cancel()
        candidates = Self.channelCandidates(for: device)
        candidateIndex = 0
        if candidates.isEmpty {
            session?.transportDidFailToOpen(status == kIOReturnSuccess
                ? "This device doesn't expose Sony's control service."
                : "Service discovery failed (\(status)).")
        } else {
            openNextCandidate()
        }
    }

    // MARK: RFCOMM opening

    private func openNextCandidate() {
        guard let device = device, device.isConnected() else {
            session?.transportDidFailToOpen("Headset is not connected.")
            return
        }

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
                session?.transportDidFailToOpen("Service discovery failed (\(status)).")
            } else {
                let timeout = DispatchWorkItem { [weak self] in
                    guard let self = self, self.sdpQueryInFlight else { return }
                    self.sdpQueryInFlight = false
                    self.log("SDP query timed out")
                    self.session?.transportDidFailToOpen("The headset didn't answer service discovery.")
                }
                sdpTimeout = timeout
                DispatchQueue.main.asyncAfter(deadline: .now() + sdpQueryTimeout, execute: timeout)
            }
            return
        }

        let candidate = candidates[candidateIndex]
        openAttempts += 1
        session?.versionHint = candidate.versionHint
        log("opening RFCOMM channel \(candidate.channelID) (SDP hint \(candidate.versionHint.rawValue)), attempt \(openAttempts)")

        channel = nil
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
            // Already open (e.g. kept by macOS after an idle close): no
            // completion callback may follow.
            log("RFCOMM channel was already open")
            channelDidOpen(open)
            return
        }
        armOpenTimeout()
    }

    /// Waits for the open to finish. Besides the delegate callback, polls
    /// `isOpen()`: on some systems the completion callback never arrives
    /// even though the channel opened.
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
            if let stale = self.channel {
                stale.setDelegate(nil)
                stale.close()
            }
            self.channelOpenFailed(status: kIOReturnTimeout)
        }
        openTimeout = poll
        DispatchQueue.main.asyncAfter(deadline: .now() + openPollInterval, execute: poll)
    }

    /// After giving up, try again quietly while the headset stays connected:
    /// the control channel often frees up a little later.
    private var backgroundRetry: DispatchWorkItem?
    private var backgroundRetries = 0
    private let maxBackgroundRetries = 4

    private func scheduleBackgroundRetry() {
        backgroundRetry?.cancel()
        guard backgroundRetries < maxBackgroundRetries else { return }
        backgroundRetries += 1
        let delay = 10.0 * Double(backgroundRetries)
        log("will retry the control channel in \(Int(delay)) s")
        let retry = DispatchWorkItem { [weak self] in
            guard let self = self, let device = self.device, device.isConnected(),
                  self.channel == nil, !self.isOpeningChannel else { return }
            self.session?.refreshStatus()
        }
        backgroundRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: retry)
    }

    private func channelDidOpen(_ rfcommChannel: IOBluetoothRFCOMMChannel) {
        backgroundRetry?.cancel()
        backgroundRetries = 0
        isOpeningChannel = false
        openTimeout?.cancel()
        channel = rfcommChannel
        openAttempts = 0
        log("RFCOMM channel open (MTU \(rfcommChannel.getMTU()))")
        session?.transportDidOpen()
    }

    private func channelOpenFailed(status: IOReturn) {
        log("RFCOMM open failed (\(status))")
        isOpeningChannel = false
        openTimeout?.cancel()
        channel = nil
        if candidateIndex + 1 < candidates.count {
            // The other MDR service may be the one this model answers on.
            candidateIndex += 1
            openNextCandidate()
        } else if openAttempts < maxOpenAttempts {
            candidateIndex = 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.openNextCandidate()
            }
        } else {
            openAttempts = 0
            candidateIndex = 0
            let busy = status == kIOReturnTimeout
                ? "The headset didn't answer. If the Sony app is open on your phone, close it, then click Reconnect."
                : "Couldn't open the headset's control channel (\(status))."
            session?.transportDidFailToOpen(busy)
            scheduleBackgroundRetry()
        }
    }

    /// The channel being opened, even if IOBluetooth hands back a different
    /// object for it than `openRFCOMMChannelAsync` did.
    private func isExpected(_ rfcommChannel: IOBluetoothRFCOMMChannel) -> Bool {
        if channel == nil { return true }
        guard candidates.indices.contains(candidateIndex) else { return false }
        return rfcommChannel.getChannelID() == candidates[candidateIndex].channelID
            && rfcommChannel.getDevice() == device
    }

    private func log(_ message: String) {
        DiagnosticLog.shared.log(message)
    }
}

// MARK: - SonyTransport

extension SonyBluetoothManager: SonyTransport {

    var isOpen: Bool { channel?.isOpen() ?? false }

    func openChannel() {
        openAttempts = 0
        openNextCandidate()
    }

    func write(_ bytes: [UInt8]) -> Bool {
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
}

// MARK: - IOBluetoothRFCOMMChannelDelegate

extension SonyBluetoothManager: IOBluetoothRFCOMMChannelDelegate {

    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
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
        guard rfcommChannel === channel, let dataPointer = dataPointer, dataLength > 0 else { return }
        session?.receive(Array(UnsafeRawBufferPointer(start: dataPointer, count: dataLength)))
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        guard rfcommChannel === channel else { return }
        // Sony closes idle control channels while A2DP stays up. Keep the
        // device "connected"; the session reopens on the next interaction.
        channel = nil
        session?.transportDidClose()
        state.isDeviceConnected = device?.isConnected() ?? false
    }
}
