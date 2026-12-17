//
//  OPPOTestSupport.swift
//  HeadsetCoreTests
//
//  A manual timer scheduler and simulated OPPO / OnePlus / realme earbuds
//  that speak the protocol, so the session can be tested without Bluetooth.
//

import Foundation
import XCTest
@testable import HeadsetCore

// MARK: - Manual scheduler

final class HeadsetManualScheduler: HeadsetScheduler {
    final class Token: HeadsetCancellable {
        var cancelled = false
        func cancel() { cancelled = true }
    }

    private(set) var pending: [(delay: TimeInterval, token: Token, block: () -> Void)] = []

    func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> HeadsetCancellable {
        let token = Token()
        pending.append((delay, token, block))
        return token
    }

    /// Fires every active timer (as if all their delays elapsed).
    func fireAll() {
        let timers = pending
        pending.removeAll()
        for timer in timers where !timer.token.cancelled { timer.block() }
    }

    /// Fires only active timers with exactly this delay.
    func fire(delay: TimeInterval) {
        let due = pending.filter { $0.delay == delay && !$0.token.cancelled }
        pending.removeAll { $0.delay == delay }
        for timer in due { timer.block() }
    }

    var activeDelays: [TimeInterval] { pending.filter { !$0.token.cancelled }.map { $0.delay } }
}

// MARK: - Simulated buds

/// Plays the buds on the far end of the RFCOMM channel. Answers the queries
/// its configuration supports, applies noise-control writes using its own
/// bit table, and pushes what a real pair pushes. Replies wait in `outbox`
/// until `run()`, like asynchronous Bluetooth callbacks.
final class FakeOPPOBuds: HeadsetTransport {

    struct Config {
        /// `0x8103` payload after the status byte (3 bytes LE).
        var productIDBytes: [UInt8] = [0x14, 0x54, 0x06]  // 065414, OnePlus Buds 4
        /// `0x8100` bitmap bytes; nil = never answers the handshake.
        var bitmap: [UInt8]? = [0xFF, 0x77, 0x5A, 0xEA, 0x67, 0x0E, 0x20, 0x07]
        var offeredEvents: [UInt8] = [0x01, 0x02, 0x03, 0x04, 0x08, 0x0B, 0xF1, 0xF2, 0xF3]
        var answersSubscribe = true
        /// Answer with our own sequence instead of echoing (realme T110).
        var seqless = false
        /// SET bit → the mask it reports (Buds 4: Off 0x0008, Transparency 0x0100).
        var reports: [Int: UInt32] = [0: 0x0008, 1: 0x0010, 2: 0x0100, 4: 0x0010, 5: 0x0020,
                                      6: 0x0040, 7: 0x0080, 11: 0x0800]
        var initialNoiseMask: UInt32 = 0x0008
        var batteries: [UInt8] = [0x01, 0x5A, 0x02, 0xD5, 0x03, 0x00]  // L 90, R 85 charging, case unknown
        var wearing: [UInt8] = [0x01, 0x07, 0x02, 0x05, 0x03, 0x04]
        var firmware = "1,2,138,2,2,138,3,1,01,3,2,105"
        var equalizerID: UInt8 = 0
        var budInEar = true
        /// Send a time request (0x0500) right after the channel opens.
        var asksForTime = false
        /// Never answer these commands (silent firmware).
        var silentCommands: Set<UInt16> = []
        /// Feature switches the buds have (`0x010D` / `0x0403`), id → value.
        var features: [UInt8: UInt8] = [0x05: 0x00, 0x06: 0x00]
        /// Status of a `0x0403` write (00 accepted).
        var featureWriteStatus: UInt8 = 0x00
        /// After an accepted game-mode write, push `05 <state>` (most models;
        /// T110 / T300 / T310 don't).
        var pushesGameMode = false
        /// The gesture table (`0x8108`), `[dev, button, act, fn]` each; nil =
        /// never answers `0x0108`. Default: the Buds 4 capture (§15).
        var gestureTable: [[UInt8]]? = FakeOPPOBuds.budsFourGestures
        /// Status of a `0x0401` write (00 accepted; 02 = refused).
        var gestureWriteStatus: UInt8 = 0x00
        /// Functions the firmware lacks: accepted with 00 and stored as none
        /// (Buds 4 firmware, §15).
        var unsupportedGestureFunctions: Set<UInt8> = []
    }

    /// Buds 4 table [§15 CAPTURE]: left/01 `01:00 02:11 03:00 04:08 06:00 05:07`,
    /// left/06 `02:00 03:00 06:00`, the same on the right without `02:11`.
    static let budsFourGestures: [[UInt8]] = {
        var table: [[UInt8]] = []
        for dev: UInt8 in [1, 2] {
            for (act, fn) in [(1, 0x00), (2, dev == 1 ? 0x11 : 0x00), (3, 0x00), (4, 0x08), (6, 0x00), (5, 0x07)] {
                table.append([dev, 0x01, UInt8(act), UInt8(fn)])
            }
            for act: UInt8 in [2, 3, 6] { table.append([dev, 0x06, act, 0x00]) }
        }
        return table
    }()

    /// A realme table: double, triple tap and hold per bud (`dev` 1 / 2,
    /// `btn 01`), and holding both buds (`04 01 04`). [§21.4]
    static let realmeGestures: [[UInt8]] = [
        [1, 1, 2, 0x01], [1, 1, 3, 0x06], [1, 1, 4, 0x0B],
        [2, 1, 2, 0x01], [2, 1, 3, 0x05], [2, 1, 4, 0x0C],
        [4, 1, 4, 0x00]
    ]

    /// realme Buds T110 as QuickBuds report #151 shows it: seqless replies,
    /// commands 0105-0108, 0403 (bit 7), 0406 / 010F (bit 10), 0407, 0401 /
    /// 0416 (bit 3); no wearing, no 0205, no noise control. Switches 05 06 28.
    static func t110Config() -> Config {
        var config = Config()
        config.seqless = true
        config.productIDBytes = [0x12, 0x28, 0x06]
        config.bitmap = [0x8F, 0x0C]
        config.offeredEvents = [0x01, 0x02, 0x05]
        config.equalizerID = 0x02
        config.features = [0x05: 0x00, 0x06: 0x00, 0x28: 0x00]
        config.gestureTable = realmeGestures
        return config
    }

    var config: Config
    var isOpen = false
    var opensSucceed = true
    private(set) var openCalls = 0
    /// Every frame the session wrote, decoded.
    private(set) var received: [OPPOFrame] = []
    private var outbox: [[UInt8]] = []
    private let parser = OPPOStreamParser()
    private(set) var noiseMask: UInt32
    private var ownSequence: UInt8 = 0x40

    weak var session: OPPODeviceSession?

    init(_ config: Config = Config()) {
        self.config = config
        self.noiseMask = config.initialNoiseMask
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

    private var pendingOpen = false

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
                    if config.asksForTime {
                        outbox.append(OPPOFrame(command: 0x0500, sequence: 0x10, payload: []).encoded())
                    }
                } else {
                    session?.transportDidFailToOpen("refused")
                }
                continue
            }
            guard !outbox.isEmpty else { break }
            let bytes = outbox.removeFirst()
            session?.receive(bytes)
        }
    }

    /// Channel opened from the outside (the buds connected).
    func connect() {
        isOpen = true
        session?.transportDidOpen()
        if config.asksForTime {
            outbox.append(OPPOFrame(command: 0x0500, sequence: 0x10, payload: []).encoded())
        }
    }

    func close() {
        isOpen = false
        outbox.removeAll()
        session?.transportDidClose()
    }

    /// The buds change mode on their own (a long press).
    func pushNoise(mask: UInt32) {
        noiseMask = mask
        outbox.append(push([0x03, 0x01, 0x01] + le(mask)))
    }

    func pushBattery(_ list: [UInt8]) {
        outbox.append(push([0x01, UInt8(list.count / 2)] + list))
    }

    /// The buds report an EQ change (`0x0504 <id>`), e.g. picked in realme Link.
    func pushEqualizerChanged(_ id: UInt8) {
        config.equalizerID = id
        outbox.append(OPPOFrame(command: 0x0504, sequence: 0xFF, payload: [id]).encoded())
    }

    /// A `0x0503` switch report (a gesture or another app changed it).
    func pushFeatures(_ pairs: [(UInt8, UInt8)]) {
        for (id, value) in pairs { config.features[id] = value }
        outbox.append(OPPOFrame(command: 0x0503, sequence: 0xFF,
                                payload: [UInt8(pairs.count)] + pairs.flatMap { [$0.0, $0.1] }).encoded())
    }

    func pushGameMode(_ on: Bool) {
        config.features[0x06] = on ? 1 : 0
        outbox.append(push([0x05, on ? 1 : 0]))
    }

    /// Another app (the phone) rebinds a gesture while we're connected.
    func rebindGesture(device: UInt8, action: UInt8, function: UInt8) {
        guard var table = config.gestureTable else { return }
        for i in table.indices where table[i][0] == device && table[i][2] == action && table[i][1] != 0x06 {
            table[i][3] = function
        }
        config.gestureTable = table
    }

    func gestureFunction(device: UInt8, action: UInt8) -> UInt8? {
        config.gestureTable?.first { $0[0] == device && $0[2] == action && $0[1] != 0x06 }?[3]
    }

    func sentCommands() -> [UInt16] { received.map { $0.command } }

    func sent(_ command: UInt16) -> [OPPOFrame] { received.filter { $0.command == command } }

    // MARK: Replies

    private func push(_ payload: [UInt8]) -> [UInt8] {
        OPPOFrame(command: 0x0204, sequence: 0xFF, payload: payload).encoded()
    }

    private func reply(_ frame: OPPOFrame, _ payload: [UInt8]) {
        let seq: UInt8
        if config.seqless {
            ownSequence &+= 1
            seq = ownSequence
        } else {
            seq = frame.sequence
        }
        outbox.append(OPPOFrame(command: frame.command | 0x8000, sequence: seq, payload: payload).encoded())
    }

    private func le(_ mask: UInt32) -> [UInt8] {
        var out: [UInt8] = []
        var rest = mask
        repeat { out.append(UInt8(rest & 0xFF)); rest >>= 8 } while rest > 0
        return out
    }

    private func respond(to frame: OPPOFrame) {
        guard !frame.isReply, !config.silentCommands.contains(frame.command) else { return }
        switch frame.command {
        case 0x0100:
            if let bitmap = config.bitmap { reply(frame, [0x00] + bitmap) }
        case 0x0103:
            reply(frame, [0x00] + config.productIDBytes)
        case 0x0200:
            reply(frame, [0x00, UInt8(config.offeredEvents.count)] + config.offeredEvents)
        case 0x0205, 0x0201:
            if config.answersSubscribe { reply(frame, [0x01, 0x00]) }
        case 0x0106:
            reply(frame, [0x00, UInt8(config.batteries.count / 2)] + config.batteries)
        case 0x0109:
            reply(frame, [0x00, UInt8(config.wearing.count / 2)] + config.wearing)
        case 0x0105:
            reply(frame, [0x00, 0x04] + Array(config.firmware.utf8))
        case 0x010C where frame.payload == [0x01, 0x01]:
            reply(frame, [0x00, 0x01, 0x01] + le(noiseMask))
        case 0x010F:
            reply(frame, [0x00, config.equalizerID])
        case 0x010D:
            // `<count> <ids>` → `00 <count> (<id> <value>)…`, only ids it has.
            let ids = frame.payload.dropFirst().filter { config.features[$0] != nil }
            reply(frame, [0x00, UInt8(ids.count)] + ids.flatMap { [$0, config.features[$0]!] })
        case 0x0403:
            guard frame.payload.count == 2, config.features[frame.payload[0]] != nil else {
                reply(frame, [0x01])
                return
            }
            reply(frame, [config.featureWriteStatus])
            guard config.featureWriteStatus == 0x00 else { return }
            config.features[frame.payload[0]] = frame.payload[1]
            if config.pushesGameMode, frame.payload[0] == 0x06 { outbox.append(push([0x05, frame.payload[1]])) }
        case 0x0404:
            guard config.budInEar else { reply(frame, [0x0E]); return }
            let maskBytes = frame.payload.dropFirst(2)
            var setMask: UInt32 = 0
            for (i, b) in maskBytes.enumerated() { setMask |= UInt32(b) << UInt32(8 * i) }
            let bit: Int = (0..<32).first { setMask & (UInt32(1) << UInt32($0)) != 0 } ?? -1
            guard frame.payload.count >= 3, frame.payload[0] == 0x01, let report = config.reports[bit] else {
                reply(frame, [0x01])
                return
            }
            noiseMask = report
            reply(frame, [0x00])
            outbox.append(push([0x03, 0x01, 0x01] + le(report)))
        case 0x0108:
            guard let table = config.gestureTable else { return }
            reply(frame, [0x00, UInt8(table.count)] + table.flatMap { $0 })
        case 0x0401:
            reply(frame, [config.gestureWriteStatus])
            guard config.gestureWriteStatus == 0x00, var table = config.gestureTable,
                  let count = frame.payload.first, frame.payload.count == 1 + 4 * Int(count) else { return }
            for i in 0..<Int(count) {
                var entry = Array(frame.payload[(1 + 4 * i)..<(5 + 4 * i)])
                if config.unsupportedGestureFunctions.contains(entry[3]) { entry[3] = 0x00 }
                if let index = table.firstIndex(where: { Array($0[0..<3]) == Array(entry[0..<3]) }) {
                    table[index] = entry
                } else {
                    table.append(entry)
                }
            }
            config.gestureTable = table
        case 0x0406:
            config.equalizerID = frame.payload.first ?? 0
            reply(frame, [0x00])
            outbox.append(OPPOFrame(command: 0x0504, sequence: 0xFF, payload: [config.equalizerID]).encoded())
        default:
            break
        }
    }
}
