//
//  NothingProtocol.swift
//  OpenSoundLink
//
//  Wire format of the Nothing / CMF earbud control channel (Bluetooth
//  Classic RFCOMM): transport constants, framing, the CRC and the stream
//  parser. Command ids and payloads are in NothingCommands.swift.
//
//  Sources (protocol facts; our own code): Gadgetbridge's Nothing support
//  (AGPL-3.0, documentation only), BudsLink (github.com/maniacx/BudsLink,
//  GPL-3.0), EarA (github.com/oneydef/EarA-linux, GPL-3.0), something-x
//  (github.com/SoaOaoS/something-x, MIT), nada (github.com/chukfinley/nada,
//  MIT). docs/multi-brand.md lists what each one confirms.
//
//  Frame (all multi-byte fields little-endian):
//      55 <control u16> <command u16> <length u16> <fsn> <payload> [<crc u16>]
//  The CRC is present when control bit 0x20 is set. It is CRC-16/MODBUS over
//  every byte from 55 to the end of the payload. No escaping.
//
//  Foundation-only.
//

import Foundation

enum NothingProtocol {

    /// The control service, the same on every model in the sources (Nothing
    /// X calls it "nt_link"). There is no fallback: plain SPP on these buds is
    /// another service.
    static let serviceUUID = "AEAC4A03-DFF5-498F-843A-34487CF133EB"

    /// Name fallback for detection when SDP isn't cached. Nothing ships its
    /// earbuds as "Nothing ear (1)", "Ear (2)", "Ear (stick)", "Nothing Ear
    /// (a)" and so on, CMF products as "CMF Buds …".
    static func nameLooksLikeFamily(_ name: String) -> Bool {
        let lower = name.lowercased().trimmingCharacters(in: .whitespaces)
        if ["nothing ear", "nothing headphone", "cmf buds", "cmf headphone", "cmf neckband"]
            .contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        // "Ear (2)", "Ear (stick)": the parenthesised name with nothing after it.
        return lower.hasPrefix("ear (") && lower.hasSuffix(")")
    }

    static let frameStart: UInt8 = 0x55
    /// 55, control, command, length, fsn.
    static let headerLength = 8
    static let crcLength = 2
    /// The parser treats a longer payload as a false start.
    static let maxPayloadLength = 4096

    /// Control word we send, as the vendor app and every open client do:
    /// CRC present (0x20), 0x40, device type 1 (TWS headset).
    static let hostControl: UInt16 = 0x0160
    static let controlCRCBit: UInt16 = 0x20
    /// Low 5 bits of a reply's control word: 0 = accepted.
    static let responseCodeMask: UInt16 = 0x1F

    /// A request has bit 15 set; its reply carries the same command with bit
    /// 15 cleared (`C007` → `4007`, `F00F` → `700F`). Pushes from the buds
    /// keep bit 15 (`E001`).
    static let requestBit: UInt16 = 0x8000
}

// MARK: - CRC

enum NothingCRC {
    /// CRC-16/MODBUS: reflected polynomial 0x8005 (0xA001), init 0xFFFF, no
    /// final XOR. Check value for "123456789" is 0x4B37.
    static func modbus<C: Collection>(_ bytes: C) -> UInt16 where C.Element == UInt8 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                crc = crc & 1 != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1
            }
        }
        return crc
    }
}

// MARK: - Frame

struct NothingFrame: Equatable {
    var control: UInt16
    var command: UInt16
    /// Frame sequence number. The buds echo it in a reply.
    var fsn: UInt8
    var payload: [UInt8]

    init(control: UInt16 = NothingProtocol.hostControl, command: UInt16, fsn: UInt8, payload: [UInt8] = []) {
        self.control = control
        self.command = command
        self.fsn = fsn
        self.payload = payload
    }

    var hasCRC: Bool { control & NothingProtocol.controlCRCBit != 0 }
    /// A reply to one of our requests (bit 15 clear).
    var isReply: Bool { command & NothingProtocol.requestBit == 0 }
    /// The request this frame answers, or the frame's own command for a push.
    var requestCommand: UInt16 { command | NothingProtocol.requestBit }
    /// The reply's status from the control word; 0 = accepted.
    var responseCode: UInt8 { UInt8(control & NothingProtocol.responseCodeMask) }

    func encoded() -> [UInt8] {
        var bytes: [UInt8] = [NothingProtocol.frameStart]
        bytes += Self.le(control) + Self.le(command) + Self.le(UInt16(payload.count))
        bytes.append(fsn)
        bytes += payload
        if hasCRC { bytes += Self.le(NothingCRC.modbus(bytes)) }
        return bytes
    }

    static func le(_ value: UInt16) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8(value >> 8)]
    }
}

// MARK: - Stream parser

/// Turns the RFCOMM byte stream into frames: skips bytes before `55`, waits
/// for the whole frame, handles several frames in one read, and drops a frame
/// whose CRC is wrong (resyncing one byte later, in case its length was the
/// corrupt part).
final class NothingStreamParser {
    enum Problem: Equatable {
        case skippedBytes(Int)
        case badLength(Int)
        case badCRC(command: UInt16)
    }

    var onProblem: ((Problem) -> Void)?

    private var buffer: [UInt8] = []

    func reset() { buffer.removeAll() }

    func append(_ bytes: [UInt8]) -> [NothingFrame] {
        buffer += bytes
        var frames: [NothingFrame] = []
        while true {
            guard let start = buffer.firstIndex(of: NothingProtocol.frameStart) else {
                if !buffer.isEmpty { onProblem?(.skippedBytes(buffer.count)) }
                buffer.removeAll()
                break
            }
            if start > 0 {
                onProblem?(.skippedBytes(start))
                buffer.removeFirst(start)
            }
            guard buffer.count >= NothingProtocol.headerLength else { break }
            let control = UInt16(buffer[1]) | UInt16(buffer[2]) << 8
            let command = UInt16(buffer[3]) | UInt16(buffer[4]) << 8
            let length = Int(buffer[5]) | Int(buffer[6]) << 8
            guard length <= NothingProtocol.maxPayloadLength else {
                onProblem?(.badLength(length))
                buffer.removeFirst()
                continue
            }
            let hasCRC = control & NothingProtocol.controlCRCBit != 0
            let total = NothingProtocol.headerLength + length + (hasCRC ? NothingProtocol.crcLength : 0)
            guard buffer.count >= total else { break } // wait for more
            let payloadEnd = NothingProtocol.headerLength + length
            let payload = Array(buffer[NothingProtocol.headerLength..<payloadEnd])
            if hasCRC {
                let received = UInt16(buffer[payloadEnd]) | UInt16(buffer[payloadEnd + 1]) << 8
                let isReply = command & NothingProtocol.requestBit == 0
                // Some firmware (CMF Buds Pro 2) checksums only a reply's
                // payload; EarA has a captured battery reply that does.
                guard received == NothingCRC.modbus(buffer[0..<payloadEnd])
                        || (isReply && received == NothingCRC.modbus(payload)) else {
                    onProblem?(.badCRC(command: command))
                    buffer.removeFirst()
                    continue
                }
            }
            frames.append(NothingFrame(control: control, command: command, fsn: buffer[7], payload: payload))
            buffer.removeFirst(total)
        }
        return frames
    }
}
