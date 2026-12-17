//
//  HuaweiTestSupport.swift
//  HeadsetCoreTests
//
//  Simulated Huawei / Honor buds, built from the device dumps in
//  OpenFreebuds' test suite (openfreebuds/driver/huawei/test/, GPL-3.0) and
//  its handlers, so the session can be tested without Bluetooth. Uses
//  HeadsetManualScheduler from OPPOTestSupport.
//

import Foundation
import XCTest
@testable import HeadsetCore

/// Device dumps from OpenFreebuds' tests, verbatim.
enum HuaweiDumps {
    // test_battery.py
    static let batteryRequest = "5a0009000108010002000300fbb9"
    static let batteryReply = "5a0014000108010140020310203003030001000402140a1461"
    static let batteryReplyLegacy = "5a0009000108010140030100ed2e"
    // test_config.py
    static let autoPauseRead = "5a0005002b110100772a"
    static let autoPauseReplyOff = "5a0006002b11010100cfc3"
    static let autoPauseWriteOn = "5a0006002b10010101a956"
    static let autoPauseWriteReply = "5a0009002b107f04000186a0729d"
    // test_buds7.py
    static let soundQualityRead = "5a0005002ba30100e7b5"
    static let soundQualityReplyConnectivity = "5a0006002ba30201008a2a"
    static let soundQualityWriteQuality = "5a0006002ba2010101b5ef"
    static let soundQualityWriteReply = "5a0006002ba2020101ecbf"
    // test_low_latency.py
    static let lowLatencyRead = "5a0005002b6c0200b820"
    static let lowLatencyReplyOff = "5a0006002b6c020100ed60"
    static let lowLatencyWriteOn = "5a0006002b6c010101a411"
    static let lowLatencyWriteReply = "5a0009002b6c7f04000186a0a497"
    // test_gestures.py
    static let swipeRead = "5a0007002b1f01000200328a"
    static let swipeReply = "5a000a002b1f010100030200ff9e79"
    static let swipeWriteOff = "5a0009002b1e0101ff0201ff9d9b"
    static let swipeWriteReply = "5a0006002b1e030100754d"
    static let doubleTapRead = "5a000700012001000200e897"
    static let doubleTapReply = "5a0017000120010101020102030501070200ff0401ff060200ffcf60"
    static let doubleTapWriteLeftNext = "5a000600011f01010203c1"
    static let doubleTapWriteLeftReply = "5a000600011f0301004de3"
    static let doubleTapWriteInCallAnswer = "5a000600011f040100c873"
    static let doubleTapWriteInCallReply = "5a000600011f060100a613"
    static let longTapRead = "5a0007002b170100020030a7"
    static let longTapReply = "5a001f002b1701010a02010a030d000102030405060708090a0e0f040100060200ff520c"
    static let longTapNoiseRead = "5a0007002b1901000200ff0f"
    static let longTapNoiseReply = "5a0015002b19010102020102030a0102030405060708090a7d45"
    static let longTapNoiseWriteRightOffAware = "5a0006002b180201042560"
    static let longTapNoiseWriteReply = "5a0006002b180301027296"
    static let longTapWriteLeftOff = "5a0006002b160101ff801e"
    static let longTapWriteReply = "5a0006002b16030100f08e"
    // buds_7.py w_raw_packets[0xC9]
    static let freeBuds7Symphony = "5A001D002B490101C902010A050101030AFB141E0A0000E7F60A000403323031C367"
}

extension Array where Element == UInt8 {
    init(hex: String) {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        self = bytes
    }
}

/// Plays the buds on the far end of the RFCOMM channel. Answers the reads
/// its configuration has (with the dumped reply layouts), applies writes,
/// and sends what real buds send on their own. Replies wait in `outbox`
/// until `run()`, like asynchronous Bluetooth callbacks.
final class FakeHuaweiBuds: HeadsetTransport {

    struct Config {
        /// `01 08` reply parameters; the dump's by default (global 0x40, L/R/case 0x10/0x20/0x30, charging).
        var battery: [HuaweiParameter] = HuaweiFrame.decode([UInt8](hex: HuaweiDumps.batteryReply))!.parameters
        var softwareVersion = "1.9.0.196"
        var modelID = "BTFT0027"
        /// `2B 2A` type 1: [level, mode] (nil: never answer).
        var noise: [UInt8]? = [0x00, 0x00]
        /// `2B 4A`: current preset and the listed ones (nil: never answer).
        var equalizerCurrent: UInt8? = 1
        var equalizerAvailable: [UInt8] = []
        var lowLatency: UInt8? = 0
        var autoPause: UInt8? = 0
        var soundQuality: UInt8? = 0
        var dualConnect: UInt8? = 1
        /// Gesture reads, keyed by read command: the reply's parameters.
        var gestures: [HuaweiCommand: [HuaweiParameter]] = [
            HuaweiCommands.doubleTapRead: HuaweiFrame.decode([UInt8](hex: HuaweiDumps.doubleTapReply))!.parameters,
            HuaweiCommands.tripleTapRead: [HuaweiParameter(1, [0x02]), HuaweiParameter(2, [0x07]),
                                           HuaweiParameter(3, [0x02, 0x07, 0xFF])],
            HuaweiCommands.longTapRead: HuaweiFrame.decode([UInt8](hex: HuaweiDumps.longTapReply))!.parameters,
            HuaweiCommands.longTapNoiseRead: HuaweiFrame.decode([UInt8](hex: HuaweiDumps.longTapNoiseReply))!.parameters,
            HuaweiCommands.swipeRead: HuaweiFrame.decode([UInt8](hex: HuaweiDumps.swipeReply))!.parameters
        ]
        /// Never answer frames with these command ids.
        var silent: Set<HuaweiCommand> = []
        /// Deliver each frame in pieces of this many bytes (nil = whole).
        var chunkSize: Int?
    }

    var config: Config
    var isOpen = false
    var opensSucceed = true
    private(set) var openCalls = 0
    /// Every frame the session wrote, decoded, and the raw bytes.
    private(set) var received: [HuaweiFrame] = []
    private(set) var receivedBytes: [[UInt8]] = []
    private var outbox: [[UInt8]] = []
    private var pendingOpen = false
    private let parser = HuaweiStreamParser()

    weak var session: HuaweiDeviceSession?

    init(_ config: Config = Config()) {
        self.config = config
    }

    var sentCommands: [HuaweiCommand] { received.map(\.command) }

    func clearLog() {
        received.removeAll()
        receivedBytes.removeAll()
    }

    // MARK: HeadsetTransport

    func write(_ bytes: [UInt8]) -> Bool {
        guard isOpen else { return false }
        receivedBytes.append(bytes)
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
                    session?.receive(Array(bytes[start..<Swift.min(start + size, bytes.count)]))
                }
            } else {
                session?.receive(bytes)
            }
        }
    }

    func connect() {
        isOpen = true
        session?.transportDidOpen()
    }

    func close() {
        isOpen = false
        outbox.removeAll()
        session?.transportDidClose()
    }

    /// Raw bytes as if the buds had sent them.
    func push(_ bytes: [UInt8]) { outbox.append(bytes) }

    func push(_ command: HuaweiCommand, _ parameters: [HuaweiParameter]) {
        push(HuaweiFrame(command, parameters).encoded())
    }

    // MARK: Answers

    private func reply(_ command: HuaweiCommand, _ parameters: [HuaweiParameter]) {
        push(command, parameters)
    }

    /// The write status the dumps show for auto-pause and low latency.
    private static let writeOK = [HuaweiParameter(0x7F, [0x00, 0x01, 0x86, 0xA0])]

    private func respond(to frame: HuaweiFrame) {
        guard !config.silent.contains(frame.command) else { return }
        func byte(_ type: UInt8) -> UInt8? { frame.value(type).flatMap { $0.count == 1 ? $0[0] : nil } }
        switch frame.command {
        case HuaweiCommands.battery:
            reply(frame.command, config.battery)
        case HuaweiCommands.deviceInfo:
            reply(frame.command, [HuaweiParameter(3, Array("HL1SAKM_Ver.A".utf8)),
                                  HuaweiParameter(7, Array(config.softwareVersion.utf8)),
                                  HuaweiParameter(15, Array(config.modelID.utf8))])
        case HuaweiCommands.noiseControlRead:
            guard let noise = config.noise else { return }
            reply(frame.command, [HuaweiParameter(1, noise)])
        case HuaweiCommands.noiseControlWrite:
            guard let value = frame.value(1), value.count == 2, config.noise != nil else { return }
            if value[1] == 0xFF {
                config.noise = [config.noise![0], value[0]]
            } else {
                config.noise = [value[1], value[0]]
            }
            reply(frame.command, [HuaweiParameter(2, [0x00])])
        case HuaweiCommands.equalizerRead:
            guard let current = config.equalizerCurrent else { return }
            var parameters = [HuaweiParameter(2, [current])]
            if !config.equalizerAvailable.isEmpty { parameters.append(HuaweiParameter(3, config.equalizerAvailable)) }
            reply(frame.command, parameters)
        case HuaweiCommands.equalizerWrite:
            if let id = byte(1) { config.equalizerCurrent = id }
            reply(frame.command, [HuaweiParameter(2, [0x00])])
        case HuaweiCommands.lowLatency:
            if let on = byte(1) {
                config.lowLatency = on
                reply(frame.command, Self.writeOK)
            } else if let value = config.lowLatency {
                reply(frame.command, [HuaweiParameter(2, [value])])
            }
        case HuaweiCommands.autoPauseRead:
            if let value = config.autoPause { reply(frame.command, [HuaweiParameter(1, [value])]) }
        case HuaweiCommands.autoPauseWrite:
            if let on = byte(1) { config.autoPause = on }
            reply(frame.command, Self.writeOK)
        case HuaweiCommands.soundQualityRead:
            if let value = config.soundQuality { reply(frame.command, [HuaweiParameter(2, [value])]) }
        case HuaweiCommands.soundQualityWrite:
            if let value = byte(1) { config.soundQuality = value }
            reply(frame.command, [HuaweiParameter(2, [byte(1) ?? 0])])
        case HuaweiCommands.dualConnectRead:
            if let value = config.dualConnect { reply(frame.command, [HuaweiParameter(1, [value])]) }
        case HuaweiCommands.dualConnectWrite:
            if let value = byte(1) { config.dualConnect = value }
            reply(frame.command, [HuaweiParameter(2, [0x00])])
        case HuaweiCommands.doubleTapRead, HuaweiCommands.tripleTapRead, HuaweiCommands.longTapRead,
             HuaweiCommands.longTapNoiseRead, HuaweiCommands.swipeRead:
            if let parameters = config.gestures[frame.command] { reply(frame.command, parameters) }
        case HuaweiCommands.doubleTapWrite, HuaweiCommands.tripleTapWrite, HuaweiCommands.longTapWrite,
             HuaweiCommands.longTapNoiseWrite, HuaweiCommands.swipeWrite:
            let read = HuaweiCommand(frame.command.service, frame.command.command + 1)
            var stored = config.gestures[read] ?? []
            for parameter in frame.parameters {
                stored.removeAll { $0.type == parameter.type }
                stored.append(parameter)
            }
            config.gestures[read] = stored
            reply(frame.command, [HuaweiParameter(3, [0x00])])
        default:
            break
        }
    }
}
