//
//  OPPOProtocol.swift
//  OpenSoundLink
//
//  Wire format of the OPPO / OnePlus / realme earbud control channel
//  (Bluetooth Classic RFCOMM): transport constants, framing and the stream
//  parser. Command ids and payloads are in OPPOCommands.swift.
//
//  Sources (protocol facts, not code): QuickBuds docs/OPPO-PROTOCOL.md
//  (github.com/spizganed/QuickBuds, GPL-3.0), Gadgetbridge's Oppo headphones
//  support (AGPL-3.0). See docs/multi-brand.md for what is verified and how.
//
//  Frame:
//      AA <TotalLen LEB128> <Slice> 00 [<Fsn>] <Cmd u16 LE> <Seq> <PayLen u16 LE> <Payload>
//  TotalLen counts every byte after itself. No checksum, no escaping.
//
//  Foundation-only.
//

import Foundation

enum OPPOProtocol {

    /// SDP service UUIDs, in the order to try them. Only `079A` carries the
    /// protocol on the OnePlus Buds 4 / Buds Pro 3 / Nord Buds 4 Pro firmware;
    /// `1107` is kept for other models.
    static let vendorServiceUUIDs = ["0000079A-D102-11E1-9B23-00025B00A5A5",
                                     "00001107-D102-11E1-9B23-00025B00A5A5"]
    /// Plain SPP. Many realme models use it (realme Link picks it per model),
    /// so try it last, and only when the buds list neither vendor UUID.
    static let serialPortServiceUUID = "00001101-0000-1000-8000-00805F9B34FB"

    /// The RFCOMM services to try for a device that lists `listed` in SDP.
    static func serviceCandidates(listed: [String]) -> [String] {
        let upper = Set(listed.map { $0.uppercased() })
        let vendor = vendorServiceUUIDs.filter { upper.contains($0) }
        if !vendor.isEmpty { return vendor }
        // An empty list means "not known": don't fall back to SPP blindly.
        if upper.contains(serialPortServiceUUID) { return [serialPortServiceUUID] }
        return upper.isEmpty ? vendorServiceUUIDs : []
    }

    /// BLE manufacturer-data company ids in the buds' advertisements: OPPO,
    /// OnePlus. (realme uses another layout; not used for detection.)
    static let bleCompanyIdentifiers: [UInt16] = [0x079A, 0x072F]

    /// Name fallback for detection when SDP isn't cached.
    static func nameLooksLikeFamily(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ["oneplus", "oppo", "realme", "dizo"].contains { lower.hasPrefix($0) }
    }

    static let frameStart: UInt8 = 0xAA
    /// Header bytes after the length in a whole message: slice, 00, cmd (2),
    /// seq, paylen (2).
    static let messageHeaderLength = 7
    /// The parser drops frames that claim more than this.
    static let maxFrameLength = 4096
    /// Sequence number the buds use for pushes.
    static let pushSequence: UInt8 = 0xFF
    /// Bit 15 marks a reply: request 0x0106 → reply 0x8106.
    static let replyBit: UInt16 = 0x8000
}

// MARK: - Frame

struct OPPOFrame: Equatable {
    var command: UInt16
    var sequence: UInt8
    var payload: [UInt8]

    init(command: UInt16, sequence: UInt8, payload: [UInt8] = []) {
        self.command = command
        self.sequence = sequence
        self.payload = payload
    }

    var isReply: Bool { command & OPPOProtocol.replyBit != 0 }
    /// The request this frame answers (reply bit cleared).
    var requestCommand: UInt16 { command & ~OPPOProtocol.replyBit }

    /// Encodes a whole (unsliced) message.
    func encoded() -> [UInt8] {
        let length = OPPOProtocol.messageHeaderLength + payload.count
        var bytes: [UInt8] = [OPPOProtocol.frameStart]
        bytes += OPPOFraming.leb128(length)
        bytes += [0x00, 0x00,
                  UInt8(command & 0xFF), UInt8(command >> 8),
                  sequence,
                  UInt8(payload.count & 0xFF), UInt8((payload.count >> 8) & 0xFF)]
        bytes += payload
        return bytes
    }
}

enum OPPOFraming {
    /// Unsigned LEB128: 7 bits per byte, low bits first, bit 7 = more.
    static func leb128(_ value: Int) -> [UInt8] {
        var remaining = max(value, 0)
        var out: [UInt8] = []
        repeat {
            var byte = UInt8(remaining & 0x7F)
            remaining >>= 7
            if remaining > 0 { byte |= 0x80 }
            out.append(byte)
        } while remaining > 0
        return out
    }

    /// Decodes LEB128 at `index`. Returns nil if more bytes are needed or the
    /// value is longer than 3 bytes (no frame is that long).
    static func decodeLEB128(_ bytes: [UInt8], at index: Int) -> (value: Int, length: Int)? {
        var value = 0
        var shift = 0
        var i = index
        while i < bytes.count, i - index < 3 {
            let byte = bytes[i]
            value |= Int(byte & 0x7F) << shift
            i += 1
            if byte & 0x80 == 0 { return (value, i - index) }
            shift += 7
        }
        return nil
    }

    /// Parses the message part (cmd, seq, paylen, payload). A declared length
    /// longer than the bytes present is cut to what is there; extra bytes
    /// after the payload (some firmwares add 2 on pushes) are ignored.
    static func parseMessage(_ body: ArraySlice<UInt8>) -> OPPOFrame? {
        let b = Array(body)
        guard b.count >= 5 else { return nil }
        let command = UInt16(b[0]) | UInt16(b[1]) << 8
        let sequence = b[2]
        let declared = Int(b[3]) | Int(b[4]) << 8
        let available = b.count - 5
        let payload = Array(b[5..<(5 + min(declared, available))])
        return OPPOFrame(command: command, sequence: sequence, payload: payload)
    }
}

// MARK: - Stream parser

/// Turns the RFCOMM byte stream into frames: skips bytes before `AA`, waits
/// for the whole frame, joins sliced messages.
final class OPPOStreamParser {
    enum Problem: Equatable {
        case skippedBytes(Int)
        case badLength(Int)
        case orphanSlice
        case shortMessage
    }

    var onProblem: ((Problem) -> Void)?

    private var buffer: [UInt8] = []
    /// Data of a sliced message being joined (nil = none in progress).
    private var sliceData: [UInt8]?

    func reset() {
        buffer.removeAll()
        sliceData = nil
    }

    func append(_ bytes: [UInt8]) -> [OPPOFrame] {
        buffer += bytes
        var frames: [OPPOFrame] = []
        while true {
            guard let start = buffer.firstIndex(of: OPPOProtocol.frameStart) else {
                if !buffer.isEmpty { onProblem?(.skippedBytes(buffer.count)) }
                buffer.removeAll()
                break
            }
            if start > 0 {
                onProblem?(.skippedBytes(start))
                buffer.removeFirst(start)
            }
            guard let (length, lengthBytes) = OPPOFraming.decodeLEB128(buffer, at: 1) else {
                if buffer.count >= 4 {
                    // Not a length we accept: drop this AA and resync.
                    onProblem?(.badLength(-1))
                    buffer.removeFirst()
                    continue
                }
                break
            }
            guard length >= 2, length <= OPPOProtocol.maxFrameLength else {
                onProblem?(.badLength(length))
                buffer.removeFirst()
                continue
            }
            let bodyStart = 1 + lengthBytes
            guard buffer.count >= bodyStart + length else { break } // wait for more
            let body = buffer[bodyStart..<(bodyStart + length)]
            buffer.removeFirst(bodyStart + length)
            if let frame = handle(body: body) { frames.append(frame) }
        }
        return frames
    }

    private func handle(body: ArraySlice<UInt8>) -> OPPOFrame? {
        let b = Array(body)
        // Low 2 bits: 00 whole, 01 first, 02 middle, 03 last slice. Higher
        // bits flag a message the buds sent on their own (08), or are unknown
        // (04 on some realme firmware); they don't change the layout.
        let slice = b[0] & 0x03
        if slice == 0 {
            guard let frame = OPPOFraming.parseMessage(b[2...]) else {
                onProblem?(.shortMessage)
                return nil
            }
            return frame
        }
        // Sliced: <slice> 00 <fsn> <data>.
        guard b.count >= 3 else { onProblem?(.shortMessage); return nil }
        let data = b[3...]
        switch slice {
        case 1:
            sliceData = Array(data)
            return nil
        case 2:
            guard sliceData != nil else { onProblem?(.orphanSlice); return nil }
            sliceData! += data
            return nil
        default:
            guard var joined = sliceData else { onProblem?(.orphanSlice); return nil }
            joined += data
            sliceData = nil
            guard let frame = OPPOFraming.parseMessage(joined[...]) else {
                onProblem?(.shortMessage)
                return nil
            }
            return frame
        }
    }
}
