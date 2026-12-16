//
//  NothingTestSupport.swift
//  HeadsetCoreTests
//
//  Simulated Nothing / CMF earbuds that speak the protocol, built from the
//  documented frames (docs/multi-brand.md), so the session can be tested
//  without Bluetooth. Uses HeadsetManualScheduler from OPPOTestSupport.
//

import Foundation
import XCTest
@testable import HeadsetCore

/// Plays the buds on the far end of the RFCOMM channel. Answers the queries
/// its configuration supports, applies noise-control and EQ writes, and
/// pushes what a real pair pushes. Replies wait in `outbox` until `run()`,
/// like asynchronous Bluetooth callbacks.
final class FakeNothingBuds: HeadsetTransport {

    struct Config {
        /// `401C` payload; nil = never answers the model-id query.
        var modelIDBytes: [UInt8]? = [0x55, 0xB1]  // B155, Ear (2)
        /// `4001` text; nil = never answers (then no activation follows).
        var protocolVersion: String? = "4.0"
        /// (part, raw) pairs of the battery report.
        var batteries: [(UInt8, UInt8)] = [(0x02, 0x5A), (0x03, 0xD5), (0x04, 0x40)]  // L 90, R 85 charging, case 64
        /// (part, status) pairs of `400A`: bit 2 = in ear.
        var earphoneStatus: [(UInt8, UInt8)] = [(0x02, 0x84), (0x03, 0x81)]  // L in ear, R in the case
        var noiseMode: UInt8 = 0x05   // Off
        var noiseLevel: UInt8 = 0x02  // returns to Mid
        /// Mode bytes this pair accepts; others are refused (response code 1).
        var acceptedNoiseValues: Set<UInt8> = [0x01, 0x02, 0x03, 0x04, 0x05, 0x07]
        var firmware = "2.0.5"
        var equalizerID: UInt8 = 0
        var listeningModeID: UInt8 = 0
        /// Control word of every frame the buds send (CRC bit set).
        var control: UInt16 = 0x0120
        /// Checksum only the payload of a reply (CMF Buds Pro 2 firmware).
        var payloadOnlyCRC = false
        /// Never answer these commands.
        var silentCommands: Set<UInt16> = []
        /// Deliver each frame in pieces of this many bytes (nil = whole).
        var chunkSize: Int?
    }

    var config: Config
    var isOpen = false
    var opensSucceed = true
    private(set) var openCalls = 0
    /// Every frame the session wrote, decoded.
    private(set) var received: [NothingFrame] = []
    private var outbox: [[UInt8]] = []
    private var pendingOpen = false
    private let parser = NothingStreamParser()

    weak var session: NothingDeviceSession?

    init(_ config: Config = Config()) {
        self.config = config
    }

    // HeadsetTransport

    func write(_ bytes: [UInt8]) -> Bool {
        guard isOpen else { return false }
        for frame in parser.append(bytes) {
            received.append(frame)
            respond(to: frame)
        }
        return true
    }

    func openChannel() {
        openCalls += 1
        pendingOpen = true  // run() completes it
    }

    /// Delivers queued opens and replies until nothing is left.
    func run() {
        var rounds = 0
        while rounds < 1000 {
            rounds += 1
            if pendingOpen {
                pendingOpen = false
                if opensSucceed {
                    isOpen = true
                    session?.transportDidOpen()
                } else {
                    session?.transportDidFailToOpen("refused")
                }
                continue
            }
            guard !outbox.isEmpty else { break }
            let bytes = outbox.removeFirst()
            if let size = config.chunkSize {
                for start in stride(from: 0, to: bytes.count, by: size) {
                    session?.receive(Array(bytes[start..<min(start + size, bytes.count)]))
                }
            } else {
                session?.receive(bytes)
            }
        }
    }

    /// Channel opened from the outside (the buds connected).
    func connect() {
        isOpen = true
        session?.transportDidOpen()
    }

    func close() {
        isOpen = false
        outbox.removeAll()
        session?.transportDidClose()
    }

    /// The buds change mode on their own (a pinch).
    func pushNoise(mode: UInt8, level: UInt8) {
        config.noiseMode = mode
        config.noiseLevel = level
        outbox.append(frame(0xE003, fsn: 0, noisePayload()))
    }

    func pushBattery(_ pairs: [(UInt8, UInt8)]) {
        outbox.append(frame(0xE001, fsn: 0, pairsPayload(pairs)))
    }

    func pushEarphoneStatus(_ pairs: [(UInt8, UInt8)]) {
        config.earphoneStatus = pairs
        // The push itself carries stale data; the session re-reads 0xC00A.
        outbox.append(frame(0xE002, fsn: 0, pairsPayload([(0x02, 0x00), (0x03, 0x00)])))
    }

    /// Raw bytes as if the buds had sent them.
    func inject(_ bytes: [UInt8]) { outbox.append(bytes) }

    func sentCommands() -> [UInt16] { received.map { $0.command } }

    func sent(_ command: UInt16) -> [NothingFrame] { received.filter { $0.command == command } }

    // MARK: Replies

    func frame(_ command: UInt16, fsn: UInt8, _ payload: [UInt8], refused: Bool = false) -> [UInt8] {
        let control = config.control | (refused ? 0x01 : 0x00)
        var bytes = NothingFrame(control: control, command: command, fsn: fsn, payload: payload).encoded()
        if config.payloadOnlyCRC, command & 0x8000 == 0 {
            bytes.removeLast(2)
            bytes += NothingFrame.le(NothingCRC.modbus(payload))
        }
        return bytes
    }

    private func reply(_ request: NothingFrame, _ payload: [UInt8] = [], refused: Bool = false) {
        outbox.append(frame(request.command & 0x7FFF, fsn: request.fsn, payload, refused: refused))
    }

    private func pairsPayload(_ pairs: [(UInt8, UInt8)]) -> [UInt8] {
        [UInt8(pairs.count)] + pairs.flatMap { [$0.0, $0.1] }
    }

    private func noisePayload() -> [UInt8] {
        [0x01, config.noiseMode, 0x00, 0x02, config.noiseLevel, 0x00]
    }

    private func respond(to request: NothingFrame) {
        guard !request.isReply, !config.silentCommands.contains(request.command) else { return }
        switch request.command {
        case 0xC001:
            if let version = config.protocolVersion { reply(request, Array(version.utf8)) }
        case 0xF001:
            reply(request)
        case 0xC01C:
            if let id = config.modelIDBytes { reply(request, id) }
        case 0xC007:
            reply(request, pairsPayload(config.batteries))
        case 0xC00A:
            reply(request, pairsPayload(config.earphoneStatus))
        case 0xC01E:
            reply(request, noisePayload())
        case 0xC01F:
            reply(request, [config.equalizerID])
        case 0xC050:
            reply(request, [config.listeningModeID])
        case 0xC042:
            reply(request, Array(config.firmware.utf8) + [0x00])
        case 0xF00F:
            guard request.payload.count == 3, request.payload[0] == 0x01,
                  config.acceptedNoiseValues.contains(request.payload[1]) else {
                reply(request, refused: true)
                return
            }
            config.noiseMode = request.payload[1]
            if (0x01...0x04).contains(config.noiseMode) { config.noiseLevel = config.noiseMode }
            reply(request)
            outbox.append(frame(0xE003, fsn: 0, noisePayload()))
        case 0xF010:
            config.equalizerID = request.payload.first ?? 0
            reply(request)
        case 0xF01D:
            config.listeningModeID = request.payload.first ?? 0
            reply(request)
        default:
            break
        }
    }
}
