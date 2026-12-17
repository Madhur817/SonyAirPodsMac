//
//  HuaweiProtocol.swift
//  OpenSoundLink
//
//  Wire format of the control channel of Huawei FreeBuds / FreeClip /
//  FreeLace and Honor Earbuds (Bluetooth Classic RFCOMM): the service, the
//  name rule, framing, the CRC and the stream parser. Command ids, payloads
//  and reply decoders are in HuaweiCommands.swift.
//
//  Ported from OpenFreebuds (github.com/melianmiko/OpenFreebuds, GPL-3.0,
//  MelianMiko and contributors): openfreebuds/driver/huawei/package.py
//  (`HuaweiSppPackage.to_bytes` / `from_bytes`), utils.py (`crc16_xmodem`),
//  driver/generic.py (`__recv_pacakge`) and the darwin backend's _sdp.py
//  (`find_spp_channel`). Gadgetbridge's Huawei support (AGPL-3.0) was read
//  as documentation only. docs/multi-brand.md (Huawei section) lists the
//  evidence.
//
//  Frame (no escaping):
//      5A <length u16 BE> 00 <service> <command> {<type> <len> <value>}… <crc u16 BE>
//  length = 1 (the 00) + 2 (service, command) + the parameters. The CRC is
//  CRC-16/XMODEM over everything before it, from the 5A on.
//
//  Foundation-only.
//

import Foundation

enum HuaweiProtocol {

    /// The buds answer on their Serial Port Profile service (OpenFreebuds'
    /// macOS backend looks for the SPP record first; its per-model fallback
    /// channels are 1 and 16). Huawei lists no vendor service of its own, so
    /// detection goes by name: plain SPP is never evidence of a brand.
    static let serialPortServiceUUID = "00001101-0000-1000-8000-00805F9B34FB"

    static let startByte: UInt8 = 0x5A
    /// Start byte and the two length bytes.
    static let headerLength = 3
    /// The 00, service and command: the shortest body a frame can have.
    static let minimumLength = 3
    static let crcLength = 2
    /// Longer than any frame in the sources (the device-info reply, the
    /// custom EQ records). A longer "length" is noise, not a frame to wait for.
    static let maximumLength = 1024

    /// Name fallback for detection. The buds ship as "HUAWEI FreeBuds 5i",
    /// "HUAWEI FreeClip", "HUAWEI FreeLace Pro", "FreeBuds 3",
    /// "HONOR Earbuds 2 Lite", "荣耀Earbuds S2" (OpenFreebuds'
    /// `DEVICE_TO_DRIVER_MAP`). Huawei phones, watches and laptops don't match.
    static func nameLooksLikeHuawei(_ name: String) -> Bool {
        let lower = name.lowercased().trimmingCharacters(in: .whitespaces)
        let prefixes = ["huawei freebuds", "huawei freeclip", "huawei freelace", "freebuds",
                        "honor earbuds", "荣耀earbuds"]
        return prefixes.contains { lower.hasPrefix($0) }
    }
}

// MARK: - CRC

enum HuaweiCRC {
    /// CRC-16/XMODEM: polynomial 0x1021, init 0, not reflected, no final
    /// XOR (check value for "123456789": 0x31C3). OpenFreebuds' table starts
    /// 0, 4129 (0x1021), 8258…
    static func xmodem<C: Collection>(_ bytes: C) -> UInt16 where C.Element == UInt8 {
        var crc: UInt16 = 0
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1
            }
        }
        return crc
    }
}

// MARK: - Frame

/// A command id: service and command, e.g. `01 08` (battery).
struct HuaweiCommand: Equatable, Hashable, CustomStringConvertible {
    var service: UInt8
    var command: UInt8

    init(_ service: UInt8, _ command: UInt8) {
        self.service = service
        self.command = command
    }

    var description: String { String(format: "%02X %02X", service, command) }
}

/// One TLV parameter: type, then a value of at most 255 bytes.
struct HuaweiParameter: Equatable {
    var type: UInt8
    var value: [UInt8]

    init(_ type: UInt8, _ value: [UInt8] = []) {
        self.type = type
        self.value = value
    }
}

struct HuaweiFrame: Equatable {
    var command: HuaweiCommand
    /// In wire order. A read request lists the types it wants with empty values.
    var parameters: [HuaweiParameter]

    init(_ command: HuaweiCommand, _ parameters: [HuaweiParameter] = []) {
        self.command = command
        self.parameters = parameters
    }

    /// The value of the first parameter of `type`, nil if absent.
    func value(_ type: UInt8) -> [UInt8]? {
        parameters.first { $0.type == type }?.value
    }

    func encoded() -> [UInt8] {
        var body: [UInt8] = [0x00, command.service, command.command]
        for parameter in parameters {
            let value = parameter.value.prefix(255)
            body += [parameter.type, UInt8(value.count)] + value
        }
        let length = UInt16(body.count)
        var bytes: [UInt8] = [HuaweiProtocol.startByte, UInt8(length >> 8), UInt8(length & 0xFF)] + body
        let crc = HuaweiCRC.xmodem(bytes)
        bytes += [UInt8(crc >> 8), UInt8(crc & 0xFF)]
        return bytes
    }

    /// Decodes one whole frame (start byte through CRC); nil if malformed.
    static func decode(_ bytes: [UInt8]) -> HuaweiFrame? {
        guard bytes.count >= HuaweiProtocol.headerLength + HuaweiProtocol.minimumLength + HuaweiProtocol.crcLength,
              bytes[0] == HuaweiProtocol.startByte, bytes[3] == 0x00 else { return nil }
        let length = Int(bytes[1]) << 8 | Int(bytes[2])
        guard bytes.count == HuaweiProtocol.headerLength + length + HuaweiProtocol.crcLength else { return nil }
        let crcStart = bytes.count - HuaweiProtocol.crcLength
        let received = UInt16(bytes[crcStart]) << 8 | UInt16(bytes[crcStart + 1])
        guard received == HuaweiCRC.xmodem(bytes[0..<crcStart]) else { return nil }
        var parameters: [HuaweiParameter] = []
        var index = 6
        // A parameter whose length runs past the frame ends the list, as in
        // OpenFreebuds' parser (which takes what is there).
        while index + 1 < crcStart {
            let type = bytes[index]
            let count = Int(bytes[index + 1])
            let end = min(index + 2 + count, crcStart)
            parameters.append(HuaweiParameter(type, Array(bytes[(index + 2)..<end])))
            index += 2 + count
        }
        return HuaweiFrame(HuaweiCommand(bytes[4], bytes[5]), parameters)
    }
}

// MARK: - Stream parser

/// Turns the RFCOMM byte stream into frames: skips bytes before a start
/// byte, waits for the whole frame, handles several frames in one read, and
/// drops a frame with a bad length, marker or CRC (resyncing one byte later,
/// since 5A can occur inside a payload).
final class HuaweiStreamParser {
    enum Problem: Equatable {
        case skippedBytes(Int)
        case badLength(Int)
        case badFrame
    }

    var onProblem: ((Problem) -> Void)?

    private var buffer: [UInt8] = []

    func reset() { buffer.removeAll() }

    func append(_ bytes: [UInt8]) -> [HuaweiFrame] {
        buffer += bytes
        var frames: [HuaweiFrame] = []
        while true {
            guard let start = buffer.firstIndex(of: HuaweiProtocol.startByte) else {
                if !buffer.isEmpty { onProblem?(.skippedBytes(buffer.count)) }
                buffer.removeAll()
                break
            }
            if start > 0 {
                onProblem?(.skippedBytes(start))
                buffer.removeFirst(start)
            }
            guard buffer.count >= HuaweiProtocol.headerLength + 1 else { break }
            let length = Int(buffer[1]) << 8 | Int(buffer[2])
            guard (HuaweiProtocol.minimumLength...HuaweiProtocol.maximumLength).contains(length), buffer[3] == 0x00 else {
                onProblem?(.badLength(length))
                buffer.removeFirst()
                continue
            }
            let total = HuaweiProtocol.headerLength + length + HuaweiProtocol.crcLength
            guard buffer.count >= total else { break } // wait for more
            guard let frame = HuaweiFrame.decode(Array(buffer[0..<total])) else {
                onProblem?(.badFrame)
                buffer.removeFirst()
                continue
            }
            frames.append(frame)
            buffer.removeFirst(total)
        }
        return frames
    }
}
