//
//  SoundcoreTestSupport.swift
//  HeadsetCoreTests
//
//  Simulated Soundcore buds that speak the protocol, built from state
//  packets recorded from real devices (OpenSCQ30's tests,
//  github.com/Oppzippy/OpenSCQ30, GPL-3.0-or-later), so the session can be
//  tested without Bluetooth. Uses HeadsetManualScheduler from
//  OPPOTestSupport.swift.
//

import Foundation
import XCTest
@testable import HeadsetCore

// MARK: - Recorded state replies (bodies of `01 01`)

enum SoundcoreRecorded {
    /// Life Q30, OpenSCQ30 a3028 test "it_parses_packet_from_github_issue_141":
    /// battery 5, not charging; EQ preset 0x000E; modes 00 00 00 00 (noise
    /// cancelling); firmware 04.33; serial 30286DC893444798.
    static let lifeQ30Frame: [UInt8] = [
        9, 255, 0, 0, 1, 1, 1, 77, 0,
        5, 0,
        14, 0, 120, 150, 150, 140, 160, 170, 150, 160,
        0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0,
        48, 52, 46, 51, 51,
        51, 48, 50, 56, 54, 68, 67, 56, 57, 51, 52, 52, 52, 55, 57, 56,
        0, 0, 1, 1, 1, 1, 1,
        138,
    ]
    static var lifeQ30: [UInt8] { body(lifeQ30Frame) }

    /// Life Q30, OpenSCQ30 a3028 test "it_parses_packet_from_flathub_issue_34"
    /// (body only): modes 01 01 00 00 (transparency).
    static let lifeQ30Transparency: [UInt8] = [
        5, 0, 0, 0, 120, 120, 120, 120, 120, 120, 120, 120, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 0, 0, 48, 53, 46, 49, 57, 51, 48, 50, 56, 66,
        51, 66, 67, 50, 52, 56, 53, 48, 69, 56, 56, 0, 1, 1, 1, 0, 1, 1, 3, 4, 3,
    ]

    /// Space Q45, OpenSCQ30 a3040 "test_with_known_good_packet": level 3;
    /// modes 00 50 00 01 00 05 (noise cancelling, adaptive).
    static let spaceQ45: [UInt8] = [
        3, 255, 48, 50, 46, 51, 52, 51, 48, 52, 48, 49, 65, 49, 65, 50, 70, 67, 67,
        69, 69, 69, 56, 17, 0, 150, 140, 110, 110, 130, 150, 160, 170, 120, 0, 122,
        122, 118, 119, 121, 122, 122, 126, 120, 0, 4, 4, 7, 7, 0, 0x50, 0, 1, 0, 5,
        255, 0, 0, 255, 0, 49, 0, 1, 255, 0, 1, 0, 0, 90, 0, 1, 1, 1, 0, 17, 50, 1,
        1, 143, 143, 128, 138, 150, 150, 143, 143, 60, 60, 143, 143, 128, 138, 150,
        150, 143, 143, 60, 60, 100, 152, 140, 205, 0, 143, 143, 128, 138, 150, 150,
        143, 143, 60, 60, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 122, 122, 119, 121, 122,
        122, 121, 123, 114, 0, 17, 0, 0, 0, 0, 0, 0, 0, 0,
    ]

    /// Space A40, OpenSCQ30 a3936 "it_parses_a_known_good_packet": L 5, R 5,
    /// both charging; modes 02 32 00 01 00 00 (normal); case 4 of 10.
    static let spaceA40Frame: [UInt8] = [
        0x9, 0xff, 0x0, 0x0, 0x1, 0x1, 0x1, 0x99, 0x0, 0x1, 0x1, 0x5, 0x5, 0x1, 0x1, 0x30,
        0x34, 0x2e, 0x31, 0x39, 0x30, 0x34, 0x2e, 0x31, 0x39, 0x33, 0x39, 0x33, 0x36, 0x61,
        0x34, 0x37, 0x37, 0x35, 0x38, 0x34, 0x37, 0x30, 0x33, 0x36, 0x36, 0x0, 0x0, 0x78, 0x78,
        0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x3c, 0x78, 0x78, 0x78, 0x78, 0x78, 0x78,
        0x78, 0x78, 0x78, 0x3c, 0x1, 0x0, 0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x3c,
        0x3c, 0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x3c, 0x3c, 0x65, 0x26, 0x8d,
        0xaf, 0x2, 0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x3c, 0x3c, 0x78, 0x78,
        0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x3c, 0x3c, 0x0, 0x0, 0xe, 0x1, 0x11, 0x1, 0x0,
        0x11, 0x63, 0x11, 0x66, 0x11, 0x49, 0x11, 0x44, 0x7, 0x2, 0x32, 0x0, 0x1, 0x0, 0x0,
        0x0, 0x4, 0x31, 0x0, 0x1, 0x1, 0x0, 0x0, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0xff, 0xff, 0xff, 0xff, 0xff, 0xdd,
    ]
    static var spaceA40: [UInt8] { body(spaceA40Frame) }

    /// Space A40, OpenSCQ30 a3936 "it_parses_packet_from_github_issue_157":
    /// modes 01 30 00 00 00 00 (transparency); case byte 0x55, beyond the
    /// 0–10 scale.
    static let spaceA40Issue157Frame: [UInt8] = {
        let head: [UInt8] = [0x9, 0xff, 0x0, 0x0, 0x1, 0x1, 0x1, 0x99, 0x0, 1, 1, 5, 5, 1, 1, 48, 53, 46, 51, 51,
                             48, 53, 46, 51, 51, 51, 57, 51, 54, 56, 56, 48, 101, 56, 53, 48, 49, 53, 55, 97, 97, 0, 0]
        let bands = [UInt8](repeating: 120, count: 20)
        let hearID: [UInt8] = [255] + [UInt8](repeating: 0, count: 47)
        let tail: [UInt8] = [0, 14, 0, 17, 0, 0, 17, 99, 17, 102, 17, 68, 17, 68, 7, 1, 48, 0, 0, 0, 0, 0, 85, 49, 0, 1, 1, 0, 0, 0]
        let end: [UInt8] = [UInt8](repeating: 255, count: 11) + [66]
        return head + bands + hearID + tail + end
    }()

    /// Liberty 4 NC, OpenSCQ30 a3947 "test_with_known_good_packet": L 2, R 4;
    /// modes 00 50 01 00 01 01 03 (noise cancelling, manual); case 2.
    static let liberty4NC: [UInt8] = [
        1, 1, 2, 4, 0, 0, 48, 53, 46, 56, 56, 48, 53, 46, 56, 56, 51, 57, 52,
        55, 66, 54, 54, 50, 70, 68, 67, 67, 69, 69, 69, 56, 48, 48, 46, 48, 48,
        254, 254, 120, 120, 120, 120, 120, 120, 120, 120, 120, 120, 255, 255,
        255, 255, 255, 255, 255, 255, 255, 255, 0, 1, 112, 117, 140, 148, 150,
        142, 134, 131, 60, 60, 112, 117, 140, 148, 150, 142, 134, 131, 60, 60,
        104, 100, 34, 64, 0, 112, 117, 140, 148, 150, 142, 134, 131, 60, 60,
        112, 117, 140, 148, 150, 142, 134, 131, 60, 60, 0, 0, 18, 17, 102, 17,
        101, 17, 50, 17, 51, 17, 68, 17, 68, 0, 33, 0, 32, 0x35, 0, 0x50, 1, 0,
        1, 1, 3, 0, 0, 0, 0, 255, 1, 2, 49, 1, 0, 0, 1, 0, 0, 1, 0, 1, 80, 1,
        0, 0, 1, 1, 1, 1, 255,
    ]

    /// Life P3, OpenSCQ30 a3933 "it_parses_packet": L 4, R 4; firmware 02.61;
    /// serial 39392A7FCC2F12AC; EQ Soundcore Signature; modes 00 00 00 0A.
    static let lifeP3Frame: [UInt8] = {
        let head: [UInt8] = [9, 255, 0, 0, 1, 1, 1, 142, 0, 1, 1, 4, 4, 0, 0, 48, 50, 46, 54, 49, 48, 50, 46, 54,
                             49, 51, 57, 51, 57, 50, 65, 55, 70, 67, 67, 50, 70, 49, 50, 65, 67, 0, 0, 120, 120,
                             120, 120, 120, 120, 120, 120, 120, 120]
        let absent = [UInt8](repeating: 255, count: 59)
        let tail: [UInt8] = [1, 99, 1, 82, 1, 102, 1, 84, 1, 1, 1, 0, 7, 0, 0, 0, 10, 255, 255, 0, 255, 0, 0, 0, 51, 255,
                             255, 255, 255, 102]
        return head + absent + tail
    }()
    static var lifeP3: [UInt8] { body(lifeP3Frame) }

    /// The body of a whole buds → host frame (checked).
    static func body(_ frame: [UInt8]) -> [UInt8] {
        let parser = SoundcoreStreamParser()
        let frames = parser.append(frame)
        precondition(frames.count == 1, "recorded frame does not parse")
        return frames[0].body
    }
}

// MARK: - Simulated buds

/// Plays the buds on the far end of the RFCOMM channel: answers the state
/// and firmware requests from its state body, applies sound-mode and EQ
/// writes to it, and pushes what real buds push. Replies wait in `outbox`
/// until `run()`, like asynchronous Bluetooth callbacks.
final class FakeSoundcoreBuds: HeadsetTransport {

    struct Config {
        var state: [UInt8] = SoundcoreRecorded.spaceA40
        /// Where the sound-mode group and EQ sit in `state` (nil = absent).
        var noiseOffset: Int? = 117
        var noiseLength = 6
        var equalizerOffset: Int?
        /// `01 05` reply body (nil = never answers it).
        var firmwareReply: [UInt8]?
        /// Push `06 01` after a sound-mode write, as the buds do.
        var pushesSoundModes = true
        /// Never answer these commands (silent firmware).
        var silentCommands: Set<SoundcoreCommand> = []
        /// Take a noise-cancelling sub-field only while noise cancelling is
        /// on (enforced models): otherwise the write keeps the old sub-field.
        var enforced = false
    }

    var config: Config
    var isOpen = false
    var opensSucceed = true
    private(set) var openCalls = 0
    /// Every frame the session wrote, decoded.
    private(set) var received: [SoundcoreFrame] = []
    private var outbox: [[UInt8]] = []
    private let parser = SoundcoreStreamParser(readingFromBuds: false)
    private var pendingOpen = false

    weak var session: SoundcoreDeviceSession?

    init(_ config: Config = Config()) {
        self.config = config
    }

    var noiseGroup: [UInt8]? {
        guard let offset = config.noiseOffset else { return nil }
        return Array(config.state[offset..<(offset + config.noiseLength)])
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
        pendingOpen = true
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
            session?.receive(outbox.removeFirst())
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

    /// A push from the buds (battery, charging, a long press).
    func push(_ command: SoundcoreCommand, _ body: [UInt8]) {
        outbox.append(SoundcoreFrame(command: command, body: body, fromBuds: true).encoded())
    }

    /// The buds change their sound mode on their own.
    func pushSoundModes(_ group: [UInt8]) {
        if let offset = config.noiseOffset { config.state.replaceSubrange(offset..<(offset + group.count), with: group) }
        push(SoundcoreCommands.soundModes, group)
    }

    func sentCommands() -> [SoundcoreCommand] { received.map { $0.command } }

    func sent(_ command: SoundcoreCommand) -> [SoundcoreFrame] { received.filter { $0.command == command } }

    // MARK: Replies

    private func reply(_ command: SoundcoreCommand, _ body: [UInt8] = []) {
        outbox.append(SoundcoreFrame(command: command, body: body, fromBuds: true).encoded())
    }

    private func respond(to frame: SoundcoreFrame) {
        guard !config.silentCommands.contains(frame.command) else { return }
        switch frame.command {
        case SoundcoreCommands.state:
            reply(frame.command, config.state)
        case SoundcoreCommands.firmware:
            if let body = config.firmwareReply { reply(frame.command, body) }
        case SoundcoreCommands.setSoundModes:
            guard let offset = config.noiseOffset, frame.body.count == config.noiseLength else { return }
            var group = frame.body
            let current = Array(config.state[offset..<(offset + config.noiseLength)])
            if config.enforced, current[0] != 0 {
                // Sub-fields of noise cancelling only change while it's on.
                group[1] = current[1]
                group[3] = current[3]
            }
            config.state.replaceSubrange(offset..<(offset + group.count), with: group)
            reply(frame.command)
            if config.pushesSoundModes { push(SoundcoreCommands.soundModes, group) }
        case SoundcoreCommands.setEqualizer:
            guard let offset = config.equalizerOffset else { return }
            let count = min(frame.body.count, config.state.count - offset)
            config.state.replaceSubrange(offset..<(offset + count), with: frame.body.prefix(count))
            reply(frame.command)
        default:
            break
        }
    }
}
