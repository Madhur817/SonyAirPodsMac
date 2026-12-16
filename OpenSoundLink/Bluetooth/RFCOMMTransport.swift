//
//  RFCOMMTransport.swift
//  OpenSoundLink
//
//  The IOBluetooth RFCOMM channel to one connected headset, for any brand
//  whose driver asks for `.rfcomm(serviceUUIDs:)`: finds the services in the
//  device's (cached) SDP records, opens one channel at a time, writes with
//  `writeAsync`, hands received bytes to the driver on the main thread, and
//  reconnects on its own while the headset stays connected.
//
//  Threading: used from the main thread. IOBluetooth can deliver delegate
//  callbacks on its own queue, so every callback hops to main first.
//
//  Connection policy (as in Open Sound Connect, CLAUDE.md 4.6): keep the
//  control channel open while the headset is connected. When it drops or
//  fails to open, reconnect on our own with growing delays (1, 2, 4, 8, 15,
//  30 s) instead of waiting for the user to click something.
//

import Foundation
import IOBluetooth

final class RFCOMMTransport: NSObject {

    /// What the transport needs to know about a brand's control service.
    struct Service {
        /// SDP service UUIDs, tried in this order. Plain SPP is used only when
        /// the device lists none of the others.
        var uuids: [String]
        /// For services whose UUID depends on the model (Soundcore): reads
        /// the UUIDs to try from the device's SDP records, again after an SDP
        /// query. nil = `uuids` is fixed.
        var resolveUUIDs: ((IOBluetoothDevice) -> [String])? = nil
        /// For the trace: "MDR", "OPPO"…
        var name: String
        /// Shown when the device has none of the services.
        var missingMessage: String
        /// Shown when the open timed out.
        var noAnswerMessage: String
    }

    static let serialPortUUID = "00001101-0000-1000-8000-00805F9B34FB"

    // MARK: Callbacks (main thread)

    /// The channel closed while the device stayed (or didn't stay) connected.
    var onChannelClosed: ((_ deviceStillConnected: Bool) -> Void)?

    // MARK: State

    let device: IOBluetoothDevice
    let service: Service
    weak var driver: HeadsetDriver?

    private var channel: IOBluetoothRFCOMMChannel?

    private struct ChannelCandidate {
        let channelID: BluetoothRFCOMMChannelID
        let uuid: String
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
    private var isClosed = false

    // MARK: Init

    init(device: IOBluetoothDevice, service: Service) {
        self.device = device
        self.service = service
        super.init()
    }

    deinit {
        // Not parked: an object being freed can't be kept. The controller
        // always calls close() first, which parks it during an SDP query.
        sdpQueryInFlight = false
        close()
    }

    /// Stops everything: closes the channel without callbacks, cancels the
    /// timers and frees the write buffers. The transport can't be reused.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        // IOBluetooth doesn't retain an SDP query's target and can't cancel
        // the query: keep this object alive until its answer (or well past
        // its timeout), so the callback never reaches freed memory. The
        // callback does nothing on a closed transport.
        if sdpQueryInFlight {
            Self.awaitingSDPAnswer.insert(self)
            DispatchQueue.main.asyncAfter(deadline: .now() + sdpQueryTimeout + Self.sdpAnswerMargin) { [self] in
                Self.awaitingSDPAnswer.remove(self)
            }
        }
        tearDownChannel()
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

    /// Closed transports whose SDP query hasn't answered yet (main thread).
    private static var awaitingSDPAnswer = Set<RFCOMMTransport>()
    private static let sdpAnswerMargin: TimeInterval = 60

    /// A user action: stop waiting for the next automatic try; the driver's
    /// `ensureChannelOpen` (called next) reopens at once.
    func restartReconnectSeries() {
        reconnectWork?.cancel()
        reconnectWork = nil
        reconnectAttempt = 0
    }

    /// "ch3/956C7B26…": the channels found, for the diagnostics report.
    var candidatesDescription: String {
        candidates.map { "ch\($0.channelID)/\(Self.shortName(of: $0.uuid))" }.joined(separator: ", ")
    }

    /// The driver heard nothing on an open channel: try the next service.
    func tryNextService() {
        guard !isClosed, channel != nil else { return }
        log("no data on \(candidatesDescriptionCurrent); trying the next service")
        tearDownChannel()
        driver?.transportDidClose()
        if candidateIndex + 1 < candidates.count {
            candidateIndex += 1
            driver?.ensureChannelOpen()
        } else {
            candidateIndex = 0
            driver?.transportDidFailToOpen(service.noAnswerMessage)
        }
    }

    private var candidatesDescriptionCurrent: String {
        guard candidates.indices.contains(candidateIndex) else { return "the channel" }
        return "channel \(candidates[candidateIndex].channelID)"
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

    static func sdpUUID(_ string: String) -> IOBluetoothSDPUUID? {
        guard let uuid = UUID(uuidString: string) else { return nil }
        var raw = uuid.uuid
        return withUnsafeBytes(of: &raw) { buffer in
            IOBluetoothSDPUUID(bytes: buffer.baseAddress, length: buffer.count)
        }
    }

    private static func shortName(of uuid: String) -> String {
        String(uuid.prefix(8))
    }

    /// RFCOMM channels for the services found in the device's (cached) SDP
    /// records, in `service.uuids` order. Plain SPP only when none of the
    /// others is there: too many devices list it.
    private func channelCandidates() -> [ChannelCandidate] {
        var result: [ChannelCandidate] = []
        let uuids = currentUUIDs
        let specific = uuids.filter { $0.uppercased() != Self.serialPortUUID }
        let fallback = uuids.filter { $0.uppercased() == Self.serialPortUUID }
        for group in [specific, fallback] where result.isEmpty {
            for uuidString in group {
                guard let uuid = Self.sdpUUID(uuidString),
                      let record = device.getServiceRecord(for: uuid) else { continue }
                var channelID: BluetoothRFCOMMChannelID = 0
                if record.getRFCOMMChannelID(&channelID) == kIOReturnSuccess,
                   !result.contains(where: { $0.channelID == channelID }) {
                    result.append(ChannelCandidate(channelID: channelID, uuid: uuidString))
                }
            }
        }
        return result
    }

    private var currentUUIDs: [String] {
        service.resolveUUIDs?(device) ?? service.uuids
    }

    /// IOBluetoothDevice async SDP callback (informal protocol).
    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        onMain { [weak self] in
            guard let self = self else { return }
            Self.awaitingSDPAnswer.remove(self)
            self.handleSDPComplete(device, status: status)
        }
    }

    private func handleSDPComplete(_ device: IOBluetoothDevice?, status: IOReturn) {
        guard !isClosed, let device = device, device == self.device, sdpQueryInFlight else { return }
        sdpQueryInFlight = false
        sdpTimeout?.cancel()
        candidates = channelCandidates()
        candidateIndex = 0
        if candidates.isEmpty {
            openFailed(status == kIOReturnSuccess
                ? service.missingMessage
                : "Service discovery failed (\(status)).", retry: status != kIOReturnSuccess)
        } else {
            openNextCandidate()
        }
    }

    // MARK: RFCOMM opening

    private func openNextCandidate() {
        guard !isClosed else { return }
        guard device.isConnected() else {
            openFailed("Headset is not connected.", retry: false)
            return
        }
        guard !isOpeningChannel else { return } // one open at a time per channel object

        if candidates.isEmpty {
            candidates = channelCandidates()
            candidateIndex = 0
        }
        guard candidateIndex < candidates.count else {
            guard !sdpQueryInFlight else { return }
            sdpQueryInFlight = true
            log("no cached \(service.name) service record; running SDP query")
            let uuids = currentUUIDs.compactMap(Self.sdpUUID)
            // A model-specific service can't be named before its record is
            // known: then ask for every record.
            let status = uuids.isEmpty ? device.performSDPQuery(self) : device.performSDPQuery(self, uuids: uuids)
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
        driver?.transportWillOpen(serviceUUID: candidate.uuid)
        log("opening RFCOMM channel \(candidate.channelID) (SDP \(serviceLabel(candidate.uuid)))")

        tearDownChannel()
        isOpeningChannel = true
        var newChannel: IOBluetoothRFCOMMChannel?
        let status = device.openRFCOMMChannelAsync(&newChannel,
                                                   withChannelID: candidate.channelID,
                                                   delegate: self)
        guard status == kIOReturnSuccess else {
            isOpeningChannel = false
            // The call may have made a channel object even though it failed:
            // don't leave this transport as its delegate.
            if let failed = newChannel, failed !== channel {
                failed.setDelegate(nil)
                if failed.isOpen() { failed.close() }
            }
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

    /// "hint v2" for Sony's services (as the trace always said), else the
    /// UUID's first part.
    private func serviceLabel(_ uuid: String) -> String {
        switch uuid.uppercased() {
        case SonyServiceUUID.mdrV2: return "hint v2"
        case SonyServiceUUID.mdrV1: return "hint v1"
        default: return Self.shortName(of: uuid)
        }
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
        driver?.transportDidOpen()
    }

    private func channelOpenFailed(status: IOReturn) {
        log("RFCOMM open failed (\(status))")
        isOpeningChannel = false
        openTimeout?.cancel()
        tearDownChannel()
        if candidateIndex + 1 < candidates.count {
            // The next service (a different channel) may be the one this
            // model answers on.
            candidateIndex += 1
            openNextCandidate()
            return
        }
        candidateIndex = 0
        openFailed(status == kIOReturnTimeout
            ? service.noAnswerMessage
            : "Couldn't open the headset's control channel (\(status)).", retry: true)
    }

    /// Reports the failure to the driver and, while the headset is still
    /// connected, schedules another try.
    private func openFailed(_ message: String, retry: Bool) {
        driver?.transportDidFailToOpen(message)
        if retry { scheduleReconnect(reason: message) }
    }

    /// Reconnects on our own with growing delays while the headset stays
    /// connected. A user action (`restartReconnectSeries`) restarts the series.
    private func scheduleReconnect(reason: String) {
        reconnectWork?.cancel()
        reconnectWork = nil
        guard !isClosed, device.isConnected() else { return }
        guard reconnectAttempt < reconnectDelays.count else {
            log("stopped reconnecting after \(reconnectAttempt) tries; will retry when the menu is opened")
            return
        }
        let delay = reconnectDelays[reconnectAttempt]
        reconnectAttempt += 1
        log("reconnecting in \(Int(delay)) s")
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isClosed, self.device.isConnected(),
                  self.channel == nil, !self.isOpeningChannel else { return }
            self.reconnectWork = nil
            self.driver?.ensureChannelOpen()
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

// MARK: - HeadsetTransport

extension RFCOMMTransport: HeadsetTransport {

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

extension RFCOMMTransport: IOBluetoothRFCOMMChannelDelegate {

    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        onMain { [weak self] in self?.handleOpenComplete(rfcommChannel, status: error) }
    }

    private func handleOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel?, status error: IOReturn) {
        // May arrive before openRFCOMMChannelAsync has returned the channel.
        guard !isClosed, let rfcommChannel = rfcommChannel,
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
            self.driver?.receive(bytes)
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
            guard let self = self, !self.isClosed, rfcommChannel === self.channel else { return }
            if self.isOpeningChannel {
                // Closed before it ever opened: that's a failed open.
                self.isOpeningChannel = false
                self.channelOpenFailed(status: kIOReturnNotOpen)
                return
            }
            let openFor = self.channelOpenedAt.map { Date().timeIntervalSince($0) } ?? 0
            self.log("RFCOMM channel closed by the headset after \(Int(openFor)) s")
            self.tearDownChannel()
            self.driver?.transportDidClose()
            let stillConnected = self.device.isConnected()
            self.onChannelClosed?(stillConnected)
            // A channel that stayed up a while starts a fresh series; one that
            // keeps dropping right after opening keeps backing off.
            if openFor > 20 { self.reconnectAttempt = 0 }
            if stillConnected { self.scheduleReconnect(reason: "channel closed") }
        }
    }
}
