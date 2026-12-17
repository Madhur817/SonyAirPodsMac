//
//  XiaomiProtocol.swift
//  OpenSoundLink
//
//  Wire format of the Xiaomi / Redmi earbuds control channel (Bluetooth
//  Classic RFCOMM on the "MIWEAR" service, Xiaomi's 16-bit UUID 0xFD2D):
//  the service UUID, the name rule, the frame and the stream parser. The
//  authentication transform is in XiaomiAuthentication.swift; opcodes,
//  config ids and payloads in XiaomiCommands.swift.
//
//  It is a derivative of JieLi's RCSP, as Xiaomi's earphone app uses it.
//  Facts (re-implemented here, no code copied) from:
//    G  Gadgetbridge's Redmi Buds 5 Pro support (AGPL-3.0, read as
//       documentation only): protocol/Message.java, MessageType.java,
//       Opcode.java, RedmiBuds5ProProtocol.java.
//    C  redmi-buds-linux (github.com/creeperkafasi/redmi-buds-linux, MIT,
//       Deniz Tunç): PROTOCOL.md, from the earphone app and HCI captures
//       of a Redmi Buds 6 Play and 6 Lite.
//    K  redmibuds-app (github.com/clsasa1/redmibuds-app, AGPL-3.0,
//       documentation only): docs/PROTOCOL.md, verbatim frames from three
//       HCI captures of a Redmi Buds 8 Pro with the vendor app.
//  docs/multi-brand.md section 1f lists them and what each confirms.
//
//  Frame (all fields big-endian; no checksum, no escaping):
//      FE DC BA <type> <opcode> <len u16> [<status>] <seq> <payload> EF
//  `len` counts everything between it and EF (status, seq, payload). The
//  status byte is only in responses. [G C K]
//
//  Foundation-only.
//

import Foundation

enum XiaomiProtocol {

    /// The control service ("MIWEAR"), Xiaomi's SIG-assigned 16-bit UUID on
    /// the Bluetooth base. Its RFCOMM channel differs by model (6 on the
    /// Buds 6 Play, 29 on the 6 Lite, 28 on the 8 Pro), so it's found
    /// through SDP. Xiaomi's own, so it is detection evidence. [G C K]
    static let serviceUUID = "0000FD2D-0000-1000-8000-00805F9B34FB"

    /// "Redmi Buds 5 Pro", "REDMI Buds 8 Pro", "Xiaomi Buds 5". Compared
    /// without case, anywhere in the name (the buds can carry an owner's
    /// prefix). [G C K]
    static func nameLooksLikeFamily(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("redmi buds") || lower.contains("xiaomi buds")
    }

    static let header: [UInt8] = [0xFE, 0xDC, 0xBA]
    static let trailer: UInt8 = 0xEF
    /// Header, type, opcode, length.
    static let prefixLength = 7
    /// A length beyond this is a false header (the largest frames, OTA
    /// blocks, are about 4 KB [K]).
    static let maximumLength = 0x2000
}

/// The type byte. Bit 7 = a command (it carries no status byte), bit 6 =
/// the sender expects a response, bits 0–2 = an app id. [G C K]
enum XiaomiFrameType {
    /// From us: a command that expects a response, app id 4 (the earphone
    /// app). [G K]
    static let phoneRequest: UInt8 = 0xC4
    /// From the buds: a command that expects a response (their half of the
    /// authentication). [G K]
    static let budsRequest: UInt8 = 0xC0
    /// From the buds: a notification we acknowledge. [G K]
    static let budsNotify: UInt8 = 0xC7
    /// A response, either way. [G K]
    static let response: UInt8 = 0x04

    static let commandFlag: UInt8 = 0x80
}

/// The status byte of a response. [C]
enum XiaomiStatus {
    static let ok: UInt8 = 0x00
    static let failed: UInt8 = 0x01
    static let unknownCommand: UInt8 = 0x02
    static let busy: UInt8 = 0x03
    static let parameterError: UInt8 = 0x07
    static let notSupported: UInt8 = 0x09
}

// MARK: - Frame

struct XiaomiFrame: Equatable {
    var type: UInt8
    var opcode: UInt8
    var sequence: UInt8
    /// Responses only.
    var status: UInt8
    var payload: [UInt8]

    init(type: UInt8, opcode: UInt8, sequence: UInt8, status: UInt8 = XiaomiStatus.ok, payload: [UInt8] = []) {
        self.type = type
        self.opcode = opcode
        self.sequence = sequence
        self.status = status
        self.payload = payload
    }

    /// A request from us.
    static func request(_ opcode: UInt8, sequence: UInt8, _ payload: [UInt8]) -> XiaomiFrame {
        XiaomiFrame(type: XiaomiFrameType.phoneRequest, opcode: opcode, sequence: sequence, payload: payload)
    }

    /// Our response to one of the buds' commands: same opcode and sequence.
    static func response(to frame: XiaomiFrame, _ payload: [UInt8] = []) -> XiaomiFrame {
        XiaomiFrame(type: XiaomiFrameType.response, opcode: frame.opcode, sequence: frame.sequence, payload: payload)
    }

    var isCommand: Bool { type & XiaomiFrameType.commandFlag != 0 }
    var isResponse: Bool { !isCommand }

    func encoded() -> [UInt8] {
        let body = (isCommand ? [] : [status]) + [sequence] + payload
        let length = UInt16(body.count)
        return XiaomiProtocol.header + [type, opcode, UInt8(length >> 8), UInt8(length & 0xFF)]
            + body + [XiaomiProtocol.trailer]
    }
}

// MARK: - Stream parser

/// Turns the RFCOMM byte stream into frames: skips bytes before a header,
/// waits for the whole frame, handles several frames in one read (the buds
/// often send two at once [G]), and drops a frame whose length or trailer
/// is wrong (resyncing one byte later).
final class XiaomiStreamParser {
    enum Problem: Equatable {
        case skippedBytes(Int)
        case badLength(Int)
        case badTrailer(opcode: UInt8)
    }

    var onProblem: ((Problem) -> Void)?

    private var buffer: [UInt8] = []

    func reset() { buffer.removeAll() }

    func append(_ bytes: [UInt8]) -> [XiaomiFrame] {
        buffer += bytes
        var frames: [XiaomiFrame] = []
        while true {
            guard let start = headerStart() else {
                // Keep a possible partial header at the end.
                let keep = partialHeaderLength()
                if buffer.count > keep { onProblem?(.skippedBytes(buffer.count - keep)) }
                buffer.removeFirst(buffer.count - keep)
                break
            }
            if start > 0 {
                onProblem?(.skippedBytes(start))
                buffer.removeFirst(start)
            }
            guard buffer.count >= XiaomiProtocol.prefixLength else { break }
            let type = buffer[3]
            let opcode = buffer[4]
            let length = Int(buffer[5]) << 8 | Int(buffer[6])
            let isCommand = type & XiaomiFrameType.commandFlag != 0
            let minimum = isCommand ? 1 : 2
            guard length >= minimum, length <= XiaomiProtocol.maximumLength else {
                onProblem?(.badLength(length))
                buffer.removeFirst()
                continue
            }
            let total = XiaomiProtocol.prefixLength + length + 1
            guard buffer.count >= total else { break } // wait for more
            guard buffer[total - 1] == XiaomiProtocol.trailer else {
                onProblem?(.badTrailer(opcode: opcode))
                buffer.removeFirst()
                continue
            }
            var body = Array(buffer[XiaomiProtocol.prefixLength..<(total - 1)])
            let status = isCommand ? XiaomiStatus.ok : body.removeFirst()
            let sequence = body.removeFirst()
            frames.append(XiaomiFrame(type: type, opcode: opcode, sequence: sequence, status: status, payload: body))
            buffer.removeFirst(total)
        }
        return frames
    }

    private func headerStart() -> Int? {
        guard buffer.count >= 3 else { return nil }
        for index in 0...(buffer.count - 3)
        where buffer[index] == 0xFE && buffer[index + 1] == 0xDC && buffer[index + 2] == 0xBA {
            return index
        }
        return nil
    }

    /// How many bytes at the end could be the start of a header.
    private func partialHeaderLength() -> Int {
        if buffer.count >= 2, buffer[buffer.count - 2] == 0xFE, buffer[buffer.count - 1] == 0xDC { return 2 }
        if buffer.last == 0xFE { return 1 }
        return 0
    }
}
