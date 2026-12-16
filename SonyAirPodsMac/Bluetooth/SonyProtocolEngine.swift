//
//  SonyProtocolEngine.swift
//  SonyAirPodsMac
//
//  Sony MDR framing (header/trailer, byte-stuffing, checksum), a streaming
//  frame parser, and the stop-and-wait ACK state machine.
//
//  Foundation-only: no IOBluetooth here. The Bluetooth manager plugs in a
//  `transmit` closure and feeds received bytes into `receive(_:)`.
//
//  Frame layout (before escaping):
//
//    3E | type | seq | len(4, BE) | payload… | checksum | 3C
//
//  checksum = (type + seq + len bytes + payload bytes) & 0xFF
//  Escaping applies to everything between the markers (checksum included):
//    3C -> 3D 2C,  3D -> 3D 2D,  3E -> 3D 2E   (escaped byte = byte & 0xEF)
//

import Foundation

// MARK: - Frame

struct MDRFrame: Equatable {
    var dataType: UInt8
    var sequence: UInt8
    var payload: [UInt8]

    init(dataType: UInt8, sequence: UInt8, payload: [UInt8]) {
        self.dataType = dataType
        self.sequence = sequence
        self.payload = payload
    }

    init(type: MDRDataType, sequence: UInt8, payload: [UInt8]) {
        self.init(dataType: type.rawValue, sequence: sequence, payload: payload)
    }

    var type: MDRDataType? { MDRDataType(rawValue: dataType) }
}

enum MDRFramingError: Error, Equatable {
    case missingMarkers
    case tooShort(Int)
    case danglingEscape
    case invalidEscape(UInt8)
    case lengthMismatch(declared: Int, actual: Int)
    case checksumMismatch(expected: UInt8, actual: UInt8)
    case frameTooLarge
}

// MARK: - Codec

enum MDRCodec {
    static let header: UInt8 = 0x3E
    static let trailer: UInt8 = 0x3C
    static let escape: UInt8 = 0x3D
    static let escapeMask: UInt8 = 0xEF

    /// type + seq + 4 length bytes + checksum
    static let minimumUnescapedBodyLength = 7

    static func checksum<S: Sequence>(_ bytes: S) -> UInt8 where S.Element == UInt8 {
        bytes.reduce(UInt8(0)) { $0 &+ $1 }
    }

    static func needsEscaping(_ byte: UInt8) -> Bool {
        byte == header || byte == trailer || byte == escape
    }

    static func escape(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + 4)
        for b in bytes {
            if needsEscaping(b) {
                out.append(escape)
                out.append(b & escapeMask)
            } else {
                out.append(b)
            }
        }
        return out
    }

    static func unescape(_ bytes: [UInt8]) throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == escape {
                i += 1
                guard i < bytes.count else { throw MDRFramingError.danglingEscape }
                let restored = bytes[i] | ~escapeMask
                guard needsEscaping(restored) else { throw MDRFramingError.invalidEscape(bytes[i]) }
                out.append(restored)
            } else {
                out.append(b)
            }
            i += 1
        }
        return out
    }

    /// Builds a complete on-the-wire frame, markers included.
    static func encode(_ frame: MDRFrame) -> [UInt8] {
        let length = UInt32(frame.payload.count)
        var body: [UInt8] = [frame.dataType, frame.sequence,
                             UInt8(truncatingIfNeeded: length >> 24),
                             UInt8(truncatingIfNeeded: length >> 16),
                             UInt8(truncatingIfNeeded: length >> 8),
                             UInt8(truncatingIfNeeded: length)]
        body.append(contentsOf: frame.payload)
        body.append(checksum(body))
        return [header] + escape(body) + [trailer]
    }

    /// Decodes a complete on-the-wire frame, markers included.
    static func decode(_ raw: [UInt8]) throws -> MDRFrame {
        guard raw.count >= 2, raw.first == header, raw.last == trailer else {
            throw MDRFramingError.missingMarkers
        }
        let body = try unescape(Array(raw[1..<(raw.count - 1)]))
        guard body.count >= minimumUnescapedBodyLength else {
            throw MDRFramingError.tooShort(body.count)
        }

        let expected = checksum(body[0..<(body.count - 1)])
        let actual = body[body.count - 1]
        guard expected == actual else {
            throw MDRFramingError.checksumMismatch(expected: expected, actual: actual)
        }

        let declared = Int(body[2]) << 24 | Int(body[3]) << 16 | Int(body[4]) << 8 | Int(body[5])
        let payload = Array(body[6..<(body.count - 1)])
        guard declared == payload.count else {
            throw MDRFramingError.lengthMismatch(declared: declared, actual: payload.count)
        }
        return MDRFrame(dataType: body[0], sequence: body[1], payload: payload)
    }
}

// MARK: - Stream parser

/// Splits an RFCOMM byte stream into frames. RFCOMM delivers arbitrary
/// chunks: one callback may hold half a frame or several frames.
/// Markers never appear inside an escaped body, so splitting on them is safe.
struct MDRStreamParser {
    static let maximumFrameLength = 4096

    private var buffer: [UInt8] = []
    private var inFrame = false

    mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        inFrame = false
    }

    mutating func feed(_ bytes: [UInt8]) -> [Result<MDRFrame, MDRFramingError>] {
        var results: [Result<MDRFrame, MDRFramingError>] = []
        for b in bytes {
            if b == MDRCodec.header {
                // A header while already in a frame means the previous one was
                // truncated; drop it and start over.
                buffer = [b]
                inFrame = true
            } else if inFrame {
                buffer.append(b)
                if b == MDRCodec.trailer {
                    do {
                        results.append(.success(try MDRCodec.decode(buffer)))
                    } catch let error as MDRFramingError {
                        results.append(.failure(error))
                    } catch {
                        results.append(.failure(.missingMarkers))
                    }
                    buffer.removeAll(keepingCapacity: true)
                    inFrame = false
                } else if buffer.count > Self.maximumFrameLength {
                    results.append(.failure(.frameTooLarge))
                    buffer.removeAll(keepingCapacity: true)
                    inFrame = false
                }
            }
            // Bytes outside a frame are line noise; ignore them.
        }
        return results
    }
}

// MARK: - Scheduling (injectable for tests)

protocol MDRCancellable {
    func cancel()
}

protocol MDRScheduler {
    func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> MDRCancellable
}

extension DispatchWorkItem: MDRCancellable {}

/// Runs timers on the main queue, where IOBluetooth delivers its callbacks.
struct MainQueueScheduler: MDRScheduler {
    func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> MDRCancellable {
        let item = DispatchWorkItem(block: block)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return item
    }
}

// MARK: - ACK state machine

/// Stop-and-wait transport: one command in flight; the next is sent when the
/// device ACKs. The sequence number toggles between 0 and 1 and the device
/// tells us the next one in its ACK frame.
///
/// - Outgoing: command sent with `sequence`; device replies with an ACK whose
///   sequence is the value to use for our next command.
/// - Incoming: for every data/command frame from the device we immediately
///   send an empty ACK whose sequence is `1 - receivedSequence`.
///
/// Not thread-safe: use it from one queue (the main queue in this app).
final class SonyProtocolEngine {
    struct Configuration {
        var ackTimeout: TimeInterval = 1.0
        var maxRetransmissions: Int = 2
    }

    /// Writes raw bytes to the transport. Return false if the write failed.
    var transmit: (([UInt8]) -> Bool)?
    /// A command/data frame from the device (already ACKed).
    var onFrame: ((MDRFrame) -> Void)?
    /// A frame failed to parse (bad checksum, bad escape...).
    var onFramingError: ((MDRFramingError) -> Void)?
    /// A command was never ACKed after all retransmissions.
    var onCommandDropped: (([UInt8]) -> Void)?
    /// The device ACKed this command payload.
    var onCommandAcknowledged: (([UInt8]) -> Void)?

    private(set) var sequence: UInt8 = 0
    private(set) var queuedCount = 0

    private struct Outgoing {
        let type: MDRDataType
        let payload: [UInt8]
    }

    private let configuration: Configuration
    private let scheduler: MDRScheduler
    private var parser = MDRStreamParser()
    private var queue: [Outgoing] = []
    private var inFlight: Outgoing?
    private var inFlightBytes: [UInt8] = []
    private var retransmissions = 0
    private var ackTimer: MDRCancellable?

    init(configuration: Configuration = Configuration(), scheduler: MDRScheduler = MainQueueScheduler()) {
        self.configuration = configuration
        self.scheduler = scheduler
    }

    /// True when nothing is waiting for an ACK and nothing is queued.
    var isIdle: Bool { inFlight == nil && queue.isEmpty }

    /// Clears all state. Call when the RFCOMM channel opens or closes.
    func reset() {
        ackTimer?.cancel()
        ackTimer = nil
        queue.removeAll()
        queuedCount = 0
        inFlight = nil
        inFlightBytes = []
        retransmissions = 0
        sequence = 0
        parser.reset()
    }

    /// Queues a command payload. It is sent as soon as the previous one is ACKed.
    func send(_ payload: [UInt8], type: MDRDataType = .command1) {
        queue.append(Outgoing(type: type, payload: payload))
        queuedCount = queue.count
        pump()
    }

    /// Feeds raw bytes received from the RFCOMM channel.
    func receive(_ bytes: [UInt8]) {
        for result in parser.feed(bytes) {
            switch result {
            case .success(let frame): handle(frame)
            case .failure(let error): onFramingError?(error)
            }
        }
    }

    /// Builds the ACK frame for a received frame. Exposed for tests.
    static func ackFrame(forReceivedSequence received: UInt8) -> MDRFrame {
        MDRFrame(type: .ack, sequence: received == 0 ? 1 : 0, payload: [])
    }

    // MARK: Private

    private func handle(_ frame: MDRFrame) {
        if frame.dataType == MDRDataType.ack.rawValue {
            handleAck(frame)
            return
        }

        // Every data/command frame must be ACKed, even ones we don't understand,
        // or the device keeps resending it.
        _ = transmit?(MDRCodec.encode(Self.ackFrame(forReceivedSequence: frame.sequence)))

        guard !frame.payload.isEmpty else { return }
        onFrame?(frame)
    }

    private func handleAck(_ frame: MDRFrame) {
        // An ACK repeating our current sequence is stale (duplicate); ignore it.
        guard frame.sequence != sequence else { return }
        sequence = frame.sequence
        ackTimer?.cancel()
        ackTimer = nil
        let acknowledged = inFlight
        inFlight = nil
        inFlightBytes = []
        retransmissions = 0
        if let acknowledged = acknowledged { onCommandAcknowledged?(acknowledged.payload) }
        pump()
    }

    private func pump() {
        guard inFlight == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        queuedCount = queue.count
        inFlight = next
        inFlightBytes = MDRCodec.encode(MDRFrame(type: next.type, sequence: sequence, payload: next.payload))
        retransmissions = 0
        writeInFlight()
    }

    private func writeInFlight() {
        // Arm the timer first: a transport that delivers the ACK synchronously
        // inside `transmit` must not leave a stale timer behind.
        ackTimer?.cancel()
        ackTimer = scheduler.schedule(after: configuration.ackTimeout) { [weak self] in
            self?.ackTimedOut()
        }
        _ = transmit?(inFlightBytes)
    }

    private func ackTimedOut() {
        guard let pending = inFlight else { return }
        if retransmissions < configuration.maxRetransmissions {
            retransmissions += 1
            writeInFlight()
        } else {
            inFlight = nil
            inFlightBytes = []
            retransmissions = 0
            ackTimer = nil
            onCommandDropped?(pending.payload)
            pump()
        }
    }
}
