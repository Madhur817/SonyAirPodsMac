//
//  SamsungTestSupport.swift
//  HeadsetCoreTests
//
//  Simulated Galaxy Buds that speak the protocol, built from the documented
//  frames (docs/multi-brand.md section 1d), so the session can be tested
//  without Bluetooth. Each configuration starts from an extended status
//  captured from that model (GalaxyBudsClient's test data, GPL-3.0), and the
//  buds keep their state in that payload at the offsets GalaxyBudsClient's
//  decoder documents, written out here rather than taken from the model
//  table under test. Uses HeadsetManualScheduler from OPPOTestSupport.
//

import Foundation
import XCTest
@testable import HeadsetCore

/// Extended status frames (`0x61`) captured from real buds, whole.
enum SamsungCaptures {
    static func bytes(_ hex: String) -> [UInt8] {
        hex.split(separator: " ").map { UInt8($0, radix: 16)! }
    }

    static let budsPlusRev13 = bytes("fd 1b 10 61 0d 00 57 54 01 00 11 65 00 00 00 03 00 22 01 04 01 04 01 00 00 00 03 00 1e 55 dd")
    static let budsLiveRev9 = bytes("fd 1c 10 61 09 01 0f 61 01 00 11 64 00 00 00 22 01 00 17 01 17 01 00 00 03 00 10 00 00 02 81 dd")
    static let budsProRev10 = bytes("fd 29 0c 61 0a 02 59 5e 01 01 13 64 00 01 00 22 00 00 2a 01 2a 01 01 00 03 55 00 02 01 00 00 02 00 10 00 01 00 00 22 02 00 00 9d 24 dd")
    static let buds2Rev10 = bytes("fd 28 10 61 0a 03 64 64 01 01 11 33 00 03 3f 22 01 00 3c 01 3c 01 02 00 03 66 00 01 00 10 00 00 00 00 11 02 01 01 00 00 00 be a3 dd")
    static let buds2ProRev13 = bytes("fd 31 00 61 0d 04 64 64 01 00 33 58 00 01 bf 22 00 01 46 01 46 01 00 00 03 35 00 03 00 10 01 01 01 01 32 03 01 01 01 00 0c ae 01 00 03 00 01 00 01 01 b6 37 dd")
    static let budsFeRev2 = bytes("fd 31 10 61 02 06 3a 59 01 00 11 00 00 00 8f 33 00 00 4a 01 4a 01 03 00 04 65 00 01 00 10 00 00 01 01 11 03 00 00 00 00 e8 03 00 00 9d 0e 1d 00 50 00 c2 cf dd")
    static let buds4ProRev4 = bytes("fd 41 10 61 04 0d 46 59 01 01 11 00 00 00 ff 22 01 00 67 01 67 01 07 00 04 9a 00 02 04 10 00 00 00 00 11 02 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 01 01 00 00 00 ff 01 01 00 00 00 0c 00 01 38 25 dd")
    /// The 2019 Galaxy Buds, legacy framing.
    static let budsRev3 = bytes("fe 01 12 61 03 00 46 5f 01 00 00 00 00 02 01 07 00 22 01 a5 75 ee")

    /// The payload of a captured standard frame.
    static func payload(_ frame: [UInt8]) -> [UInt8] { Array(frame[4..<(frame.count - 3)]) }
}

/// Plays the buds on the far end of the RFCOMM channel. Pushes its extended
/// status when the channel opens, answers a status request, applies writes
/// to its status payload, acknowledges them with the value in force, and
/// pushes what a real pair pushes. Frames wait in `outbox` until `run()`,
/// like asynchronous Bluetooth callbacks.
final class FakeGalaxyBuds: HeadsetTransport {

    struct Config {
        /// The extended status payload (from a capture); writes change it.
        var status: [UInt8]
        // Offsets into `status`, from GalaxyBudsClient's decoder.
        var noiseModeOffset: Int?
        var ambientOnOffset: Int?
        var noiseReductionOnOffset: Int?
        var noiseLevelOffset: Int?
        var equalizerOffset = 9
        var touchLockOffset: Int?
        /// Mode bytes `0x78` accepts; others get `0x51 78 01`.
        var acceptedModes: Set<UInt8> = [0, 1, 2]
        /// Acknowledge noise writes without applying them (the ack then
        /// carries the old value).
        var ignoresNoiseWrites = false
        /// Push the extended status when the channel opens.
        var pushesStatusOnConnect = true
        /// Answer an empty `0x61` with the extended status.
        var answersStatusRequest = true
        /// Push `0x77` / `0x81` / `0x9B` / `0x91` after applying a write.
        var pushesAfterWrites = false
        /// Never answer these ids.
        var silentIDs: Set<UInt8> = []
        /// Header flags of every frame the buds send (captures show 0x1000 set
        /// on some models and clear on others).
        var flags: UInt16 = 0x1000
        /// Deliver each frame in pieces of this many bytes (nil = whole).
        var chunkSize: Int?

        static func budsPlus() -> Config {
            Config(status: SamsungCaptures.payload(SamsungCaptures.budsPlusRev13), ambientOnOffset: 8,
                   equalizerOffset: 11, touchLockOffset: 12)
        }
        static func budsLive() -> Config {
            Config(status: SamsungCaptures.payload(SamsungCaptures.budsLiveRev9), noiseReductionOnOffset: 12,
                   touchLockOffset: 10)
        }
        static func budsPro() -> Config {
            Config(status: SamsungCaptures.payload(SamsungCaptures.budsProRev10), noiseModeOffset: 12,
                   noiseLevelOffset: 24, touchLockOffset: 10, flags: 0x0C00)
        }
        static func buds2() -> Config {
            Config(status: SamsungCaptures.payload(SamsungCaptures.buds2Rev10), noiseModeOffset: 12)
        }
        static func buds2Pro() -> Config {
            Config(status: SamsungCaptures.payload(SamsungCaptures.buds2ProRev13), noiseModeOffset: 12, flags: 0)
        }
        static func budsFE() -> Config {
            Config(status: SamsungCaptures.payload(SamsungCaptures.budsFeRev2), noiseModeOffset: 12,
                   noiseLevelOffset: 24)
        }
        static func buds4Pro() -> Config {
            Config(status: SamsungCaptures.payload(SamsungCaptures.buds4ProRev4), noiseModeOffset: 12,
                   acceptedModes: [0, 1, 2, 3])
        }
    }

    var config: Config
    var isOpen = false
    private(set) var openCalls = 0
    /// Every frame the session wrote, decoded.
    private(set) var received: [SamsungFrame] = []
    private var outbox: [[UInt8]] = []
    private var pendingOpen = false
    private let parser = SamsungStreamParser()

    weak var session: SamsungDeviceSession?

    init(_ config: Config) {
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

    /// Delivers queued opens and frames until nothing is left.
    func run() {
        var rounds = 0
        while rounds < 1000 {
            rounds += 1
            if pendingOpen {
                pendingOpen = false
                open()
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
    func connect() { open() }

    private func open() {
        isOpen = true
        if config.pushesStatusOnConnect { outbox.append(statusFrame()) }
        session?.transportDidOpen()
    }

    func close() {
        isOpen = false
        outbox.removeAll()
        session?.transportDidClose()
    }

    /// Raw bytes as if the buds had sent them.
    func inject(_ bytes: [UInt8]) { outbox.append(bytes) }

    /// A frame from the buds.
    func push(_ id: UInt8, _ payload: [UInt8]) { outbox.append(frame(id, payload)) }

    /// A `0x60` status: `<rev> <L> <R> <coupled> <main> <placement> <case> <charging>`.
    func pushStatus(left: UInt8, right: UInt8, chargingCase: UInt8, placement: UInt8, charging: UInt8 = 0) {
        push(SamsungMessage.statusUpdate, [config.status[0], left, right, 0x01, 0x00, placement, chargingCase, charging])
    }

    /// The extended status as it stands, pushed.
    func pushExtendedStatus() { outbox.append(statusFrame()) }

    func sentIDs() -> [UInt8] { received.map { $0.id } }

    func sent(_ id: UInt8) -> [SamsungFrame] { received.filter { $0.id == id } }

    // MARK: Replies

    func frame(_ id: UInt8, _ payload: [UInt8]) -> [UInt8] {
        SamsungFrame(id: id, payload: payload, flags: config.flags).encoded()
    }

    private func statusFrame() -> [UInt8] { frame(SamsungMessage.extendedStatus, config.status) }

    private func respond(to frame: SamsungFrame) {
        guard !config.silentIDs.contains(frame.id) else { return }
        let value = frame.payload.first ?? 0
        switch frame.id {
        case SamsungMessage.extendedStatus:
            if config.answersStatusRequest { outbox.append(statusFrame()) }
        case SamsungMessage.noiseControls:
            guard config.acceptedModes.contains(value) else {
                push(SamsungMessage.response, [frame.id, 0x01])
                return
            }
            applyNoise(value, at: config.noiseModeOffset, ack: frame.id, pushID: SamsungMessage.noiseControlsUpdate)
        case SamsungMessage.noiseReductionLevel:
            applyNoise(value, at: config.noiseLevelOffset, ack: frame.id, pushID: nil)
        case SamsungMessage.setAmbientMode:
            // GalaxyBudsClient doesn't read a value in this acknowledgement;
            // the buds report the change with 0x81.
            if !config.ignoresNoiseWrites, let offset = config.ambientOnOffset { config.status[offset] = value }
            push(SamsungMessage.acknowledgement, [frame.id])
            let current = config.ambientOnOffset.map { config.status[$0] } ?? 0
            push(SamsungMessage.ambientModeUpdated, [current])
        case SamsungMessage.setNoiseReduction:
            applyNoise(value, at: config.noiseReductionOnOffset, ack: frame.id,
                       pushID: SamsungMessage.noiseReductionModeUpdate)
        case SamsungMessage.equalizer:
            config.status[config.equalizerOffset] = value
            push(SamsungMessage.acknowledgement, [frame.id, value])
        case SamsungMessage.lockTouchpad:
            guard let offset = config.touchLockOffset else { return }
            config.status[offset] = value
            push(SamsungMessage.acknowledgement, [frame.id, value])
            if config.pushesAfterWrites { push(SamsungMessage.touchUpdated, [value]) }
        default:
            break  // MANAGER_INFO and the rest: no answer
        }
    }

    private func applyNoise(_ value: UInt8, at offset: Int?, ack id: UInt8, pushID: UInt8?) {
        guard let offset = offset else { return }
        if !config.ignoresNoiseWrites { config.status[offset] = value }
        push(SamsungMessage.acknowledgement, [id, config.status[offset]])
        if config.pushesAfterWrites, let pushID = pushID { push(pushID, [config.status[offset]]) }
    }
}
