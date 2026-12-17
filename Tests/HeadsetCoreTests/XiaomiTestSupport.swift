//
//  XiaomiTestSupport.swift
//  HeadsetCoreTests
//
//  Simulated Xiaomi / Redmi earbuds that speak the protocol, built from the
//  documented frames (docs/multi-brand.md section 1f): the Redmi Buds 8 Pro
//  HCI captures in redmibuds-app's notes, Gadgetbridge's Redmi Buds 5 Pro
//  support and redmi-buds-linux's notes. The authentication answers come
//  from challenge/response pairs recorded from real buds, not from the code
//  under test. Uses HeadsetManualScheduler from OPPOTestSupport.
//

import Foundation
import XCTest
@testable import HeadsetCore

enum XiaomiCaptures {
    static func bytes(_ hex: String) -> [UInt8] {
        hex.split(separator: " ").flatMap { chunk -> [UInt8] in
            stride(from: 0, to: chunk.count, by: 2).map { offset in
                let start = chunk.index(chunk.startIndex, offsetBy: offset)
                return UInt8(chunk[start..<chunk.index(start, offsetBy: 2)], radix: 16)!
            }
        }
    }

    /// Challenge → response pairs recorded from real buds: the first two from
    /// a Redmi Buds 8 Pro HCI capture (redmibuds-app, docs/PROTOCOL.md
    /// section 3: the phone's challenge, then the buds'), the other three
    /// from a Redmi Buds 6 Play (redmi-buds-linux, src/auth.rs KNOWN_ANSWERS).
    static let recordedAuth: [(challenge: [UInt8], response: [UInt8])] = [
        ("abb2cdc69bb454110e827441213ddc87", "25721bd38bd8685e0c96843f6ca2eb2b"),
        ("1edd21d1aefcdfabc31ca55d806cc8aa", "bd8dd81133b3f22080b918f8122d9e59"),
        ("385c2aecb03bfb32af3c54ec18db5c02", "99a16782b8e05df000099bc2cb3417bf"),
        ("1afe43fbfaaa3afb29d1e6053c7c9475", "f011ccd271c9d429d14bd4887d825611"),
        ("acbb8a57b2d58c8aa24d2fb232cbddb7", "e696a4c36f460b55ca6f5b8fb0a4c7f8")
    ].map { (bytes($0.0), bytes($0.1)) }

    /// The challenge the session sends in the tests (from the 8 Pro capture).
    static var phoneChallenge: [UInt8] { recordedAuth[0].challenge }
    /// The challenge the fake buds send (from the 8 Pro capture).
    static var budsChallenge: [UInt8] { recordedAuth[1].challenge }

    /// The 8 Pro's `getDeviceInfo` attributes, from the capture (section 3).
    static let budsPro8DeviceInfo = bytes("10 00") + Array("vela os earbuds".utf8)
        + bytes("05 01 1236 1236  05 03 2717 50E3  04 07 E4 E4 32  02 02 E4  02 04 01  02 05 00  03 06 1236"
                + "  02 08 01  02 0D 02  02 0E 03  02 0F 01  03 10 0101")
}

/// Plays the buds on the far end of the RFCOMM channel. Answers the
/// handshake and the queries, applies writes, acknowledges like the
/// captures show, and pushes what a real pair pushes. Frames wait in
/// `outbox` until `run()`, like asynchronous Bluetooth callbacks.
final class FakeXiaomiBuds: HeadsetTransport {

    struct Config {
        var deviceName = "Redmi Buds 5 Pro"
        /// nil = no VID/PID attribute.
        var productID: UInt16? = 0x5099
        var firmware: [UInt8] = [0x12, 0x36, 0x12, 0x36]
        /// Left, right, case (bit 7 = charging, FF = not known).
        var batteries: [UInt8] = [0x5A, 0xD5, 0x40]
        var noiseMode: UInt8 = 0x00
        /// Config 0x0B level per mode.
        var levels: [UInt8: UInt8] = [0x01: 0x02, 0x02: 0x00]
        /// Run info 0x0A: 00 = detection on.
        var inEarDetection: UInt8 = 0x00
        /// Config values by id (EQ preset, switches).
        var configs: [UInt16: [UInt8]] = [0x0007: [0x05], 0x0025: [0x01], 0x0029: [0x00],
                                          0x0003: [0x01], 0x0004: [0x00]]
        /// Challenge and confirm us after our confirmation is answered.
        var challengesBack = true
        /// Answer our challenge at all.
        var answersAuth = true
        /// Accept writes but don't apply them (the firmware does this for
        /// ids it doesn't have [C]).
        var ignoresWrites = false
        /// Answer writes to these with status 09 (not supported).
        var refusedConfigIDs: Set<UInt16> = []
        var refusesNoiseModes = false
        /// Push the new state after applying a write (C7 0E / C7 F4).
        var pushesAfterWrites = false
        /// Never answer these opcodes.
        var silentOpcodes: Set<UInt8> = []
        /// Deliver each frame in pieces of this many bytes (nil = whole).
        var chunkSize: Int?
    }

    var config: Config
    var isOpen = false
    var opensSucceed = true
    private(set) var openCalls = 0
    /// Every frame the session wrote, decoded.
    private(set) var received: [XiaomiFrame] = []
    /// Whether the session's answer to our challenge matched the recording.
    private(set) var sessionAnsweredChallenge: Bool?
    private var outbox: [[UInt8]] = []
    private var pendingOpen = false
    private var budsSequence: UInt8 = 0
    private let parser = XiaomiStreamParser()

    weak var session: XiaomiDeviceSession?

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

    /// Delivers queued opens and frames until nothing is left.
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

    // MARK: Pushes

    /// `C7 0E` with a battery entry.
    func pushBatteries(_ raw: [UInt8]) {
        config.batteries = raw
        outbox.append(command(XiaomiFrameType.budsNotify, 0x0E, [0x04, 0x00] + raw))
    }

    /// `C7 0E 02 04 <mode>`: a pinch changed the mode.
    func pushNoiseMode(_ mode: UInt8) {
        config.noiseMode = mode
        outbox.append(command(XiaomiFrameType.budsNotify, 0x0E, [0x02, 0x04, mode]))
    }

    /// `C7 F4 04 00 0B <mode> <level>`.
    func pushNoiseLevel(mode: UInt8, level: UInt8) {
        config.noiseMode = mode
        config.levels[mode] = level
        outbox.append(command(XiaomiFrameType.budsNotify, 0xF4, [0x04, 0x00, 0x0B, mode, level]))
    }

    /// Raw bytes as if the buds had sent them.
    func inject(_ bytes: [UInt8]) { outbox.append(bytes) }

    // MARK: Inspection

    /// Requests from the session (not its responses).
    var requests: [XiaomiFrame] { received.filter { $0.isCommand } }
    var responses: [XiaomiFrame] { received.filter { $0.isResponse } }

    func requestOpcodes() -> [UInt8] { requests.map { $0.opcode } }

    func sent(_ opcode: UInt8) -> [XiaomiFrame] { requests.filter { $0.opcode == opcode } }

    // MARK: Frames

    func command(_ type: UInt8, _ opcode: UInt8, _ payload: [UInt8]) -> [UInt8] {
        let frame = XiaomiFrame(type: type, opcode: opcode, sequence: budsSequence, payload: payload)
        budsSequence &+= 1
        return frame.encoded()
    }

    private func reply(_ request: XiaomiFrame, _ payload: [UInt8] = [], status: UInt8 = 0) {
        outbox.append(XiaomiFrame(type: XiaomiFrameType.response, opcode: request.opcode,
                                  sequence: request.sequence, status: status, payload: payload).encoded())
    }

    private func respond(to frame: XiaomiFrame) {
        if frame.isResponse {
            checkResponse(frame)
            return
        }
        guard !config.silentOpcodes.contains(frame.opcode) else { return }
        switch frame.opcode {
        case 0x50:
            guard config.answersAuth, frame.payload.count == 17 else { return }
            let theirs = Array(frame.payload[1...])
            let answer = XiaomiCaptures.recordedAuth.first { $0.challenge == theirs }?.response
                ?? [UInt8](repeating: 0, count: 16)
            reply(frame, [0x01] + answer)
        case 0x51:
            reply(frame, [0x01])
            if config.challengesBack {
                outbox.append(command(XiaomiFrameType.budsRequest, 0x50, [0x01] + XiaomiCaptures.budsChallenge))
            }
        case 0x02:
            reply(frame, deviceInfo())
        case 0x09:
            reply(frame, [0x07, 0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66,
                          0x03, 0x02, 0x04, 0x00, 0x02, 0x03, 0x01,
                          0x02, 0x09, config.noiseMode, 0x02, 0x0A, config.inEarDetection, 0x02, 0x0B, 0x00])
        case 0xF3:
            var payload: [UInt8] = []
            for index in stride(from: 0, to: frame.payload.count - 1, by: 2) {
                let id = UInt16(frame.payload[index]) << 8 | UInt16(frame.payload[index + 1])
                // Unknown ids answer a one-byte 00 [C].
                let value = configValue(id) ?? [0x00]
                payload += [UInt8(2 + value.count), UInt8(id >> 8), UInt8(id & 0xFF)] + value
            }
            reply(frame, payload)
        case 0x08:
            applyRunAttribute(frame)
        case 0xF2:
            applyConfigs(frame)
        default:
            reply(frame, status: 0x02)
        }
    }

    private func checkResponse(_ frame: XiaomiFrame) {
        switch frame.opcode {
        case 0x50:
            let expected = XiaomiCaptures.recordedAuth[1].response
            sessionAnsweredChallenge = frame.payload == [0x01] + expected
            outbox.append(command(XiaomiFrameType.budsRequest, 0x51, [0x01, 0x00]))
        default:
            break
        }
    }

    private func deviceInfo() -> [UInt8] {
        var info = [UInt8(1 + config.deviceName.utf8.count), 0x00] + Array(config.deviceName.utf8)
        info += [UInt8(1 + config.firmware.count), 0x01] + config.firmware
        if let pid = config.productID { info += [0x05, 0x03, 0x27, 0x17, UInt8(pid >> 8), UInt8(pid & 0xFF)] }
        info += [0x04, 0x07] + config.batteries
        info += [0x02, 0x02, 0xE4]
        return info
    }

    private func configValue(_ id: UInt16) -> [UInt8]? {
        if id == 0x000B { return [config.noiseMode, config.levels[config.noiseMode] ?? 0x00] }
        return config.configs[id]
    }

    private func applyRunAttribute(_ frame: XiaomiFrame) {
        guard frame.payload.count == 3, frame.payload[0] == 0x02 else {
            reply(frame, status: 0x07)
            return
        }
        switch frame.payload[1] {
        case 0x04:
            guard !config.refusesNoiseModes, frame.payload[2] <= 2 else {
                reply(frame, status: 0x09)
                return
            }
            reply(frame)
            if !config.ignoresWrites {
                config.noiseMode = frame.payload[2]
                if config.pushesAfterWrites { pushNoiseMode(config.noiseMode) }
            }
        case 0x06:
            reply(frame)
            if !config.ignoresWrites { config.inEarDetection = frame.payload[2] }
        default:
            reply(frame, status: 0x09)
        }
    }

    private func applyConfigs(_ frame: XiaomiFrame) {
        let entries = XiaomiReply.configs(frame.payload)
        if entries.contains(where: { config.refusedConfigIDs.contains($0.id) }) {
            reply(frame, status: 0x09)
            return
        }
        reply(frame)
        guard !config.ignoresWrites else { return }
        for entry in entries {
            if entry.id == 0x000B, entry.value.count == 2 {
                config.levels[entry.value[0]] = entry.value[1]
                if config.pushesAfterWrites { pushNoiseLevel(mode: config.noiseMode, level: config.levels[config.noiseMode] ?? 0) }
            } else {
                config.configs[entry.id] = entry.value
            }
        }
    }
}
