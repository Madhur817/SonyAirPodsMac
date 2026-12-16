//
//  BoseProtocol.swift
//  OpenSoundLink
//
//  Wire format of Bose's control protocol, BMAP, over Bluetooth Classic
//  RFCOMM: transport constants, framing and the stream parser. Addresses,
//  payloads and reply decoders are in BoseCommands.swift.
//
//  Sources (protocol facts; our own code): based-connect
//  (github.com/Denton-L/based-connect, GPL-3.0), bose-rfcomm
//  (github.com/kaledcorona/bose-rfcomm, tools MIT, documentation CC BY 4.0),
//  bosectl (github.com/aaronsb/bosectl, MIT), BoseBar
//  (github.com/mschoenbein/bosebar, MIT). docs/multi-brand.md lists what each
//  one confirms.
//
//  Frame (no start byte, no checksum, no escaping: RFCOMM carries those):
//      <function block> <function> <flags> <length> <payload>
//  The low nibble of `flags` is the operator. Length is one byte.
//
//  Foundation-only.
//

import Foundation

enum BoseProtocol {

    /// Bose's own SDP service. Every model in the sources lists it, which
    /// makes it evidence for detection, but it is not the control channel:
    /// on the NC 700 it only repeats a status beacon, on the QC Ultra models
    /// it sits on a channel that doesn't answer BMAP. [bosectl, bose-rfcomm]
    static let vendorServiceUUID = "00000000-DECA-FADE-DECA-DEAFDECACAFF"

    /// BMAP answers on the device's Serial Port Profile service on every
    /// model in the sources (QC35 and NC 700 on channel 8, QC Ultra on 1 or
    /// 2), which is why the transport opens SPP and only SPP. Plain SPP is
    /// never evidence of a brand.
    static let serialPortServiceUUID = "00001101-0000-1000-8000-00805F9B34FB"

    /// Name fallback for detection when SDP isn't cached: "Bose QC35 II",
    /// "Bose QC45", "Bose NC 700 HP", "Bose QC Ultra Earbuds"… Bose's
    /// speakers ("Bose SoundLink Flex", "Bose Smart Soundbar") speak BMAP too
    /// but aren't headphones, so their names are left out.
    static func nameLooksLikeBose(_ name: String) -> Bool {
        let lower = name.lowercased().trimmingCharacters(in: .whitespaces)
        guard lower.hasPrefix("bose ") || lower == "bose" else { return false }
        return !["soundlink", "soundbar", "speaker", "home ", "music amplifier", "portable"]
            .contains { lower.contains($0) }
    }

    /// <block> <function> <flags> <length>.
    static let headerLength = 4
    /// The highest function block in the vendor's table (AudioModes, `1F`).
    /// A first byte above it is not the start of a frame.
    static let maxFunctionBlock: UInt8 = 0x1F
    static let operatorMask: UInt8 = 0x0F
    /// Bits 4–5 of the flags: the port. It is non-zero only after a
    /// DeviceManagement.Routing setup, which this driver never sends, so a
    /// header with a port is not a frame. Bits 6–7 (device id) may be set.
    static let portMask: UInt8 = 0x30

    /// The operator of a flags byte that can start a frame from the headset.
    static func operatorOf(flags: UInt8) -> BoseOperator? {
        guard flags & portMask == 0 else { return nil }
        return BoseOperator(rawValue: flags & operatorMask)
    }
}

/// The operator in the low nibble of a frame's flags byte. [bose-rfcomm:
/// the vendor's own enum]
enum BoseOperator: UInt8, Equatable {
    /// Write without a reply. From the headset: an unsolicited update.
    case set = 0x00
    case get = 0x01
    /// Write and return the new value.
    case setGet = 0x02
    /// A value (a reply, or an update the headset sends on its own).
    case status = 0x03
    /// A refusal; payload byte 0 is the reason.
    case error = 0x04
    /// Begin an operation or a listing.
    case start = 0x05
    /// The operation or listing finished.
    case result = 0x06
    /// Accepted, working.
    case processing = 0x07
}

// MARK: - Frame

struct BoseFrame: Equatable {
    var block: UInt8
    var function: UInt8
    var op: BoseOperator
    var payload: [UInt8]

    init(_ block: UInt8, _ function: UInt8, _ op: BoseOperator, _ payload: [UInt8] = []) {
        self.block = block
        self.function = function
        self.op = op
        self.payload = payload
    }

    init(_ address: BoseAddress, _ op: BoseOperator, _ payload: [UInt8] = []) {
        self.init(address.block, address.function, op, payload)
    }

    var address: BoseAddress { BoseAddress(block, function) }

    /// Our frames carry device id 0 and port 0 in the flags' high bits, as
    /// every open client sends them. A payload is at most 255 bytes.
    func encoded() -> [UInt8] {
        let body = payload.prefix(255)
        return [block, function, op.rawValue, UInt8(body.count)] + body
    }
}

/// A function-block / function pair, e.g. `02 02` (battery).
struct BoseAddress: Equatable, Hashable, CustomStringConvertible {
    var block: UInt8
    var function: UInt8

    init(_ block: UInt8, _ function: UInt8) {
        self.block = block
        self.function = function
    }

    var description: String { String(format: "%02X %02X", block, function) }
}

// MARK: - Stream parser

/// Turns the RFCOMM byte stream into frames. BMAP has no start marker and
/// no checksum, so a frame is recognised by its header: a known function
/// block, port 0 and a defined operator. The parser waits for a whole frame, handles
/// several frames in one read, and skips bytes that can't start a frame
/// (resyncing one byte later).
final class BoseStreamParser {
    enum Problem: Equatable {
        case skippedBytes(Int)
    }

    var onProblem: ((Problem) -> Void)?

    private var buffer: [UInt8] = []
    private var skipped = 0

    func reset() {
        buffer.removeAll()
        skipped = 0
    }

    func append(_ bytes: [UInt8]) -> [BoseFrame] {
        buffer += bytes
        var frames: [BoseFrame] = []
        while let first = buffer.first {
            // Checked as soon as the byte is there, so a short tail that
            // can't start a frame doesn't wait for the next read.
            let badOperator = buffer.count >= 3 && BoseProtocol.operatorOf(flags: buffer[2]) == nil
            if first > BoseProtocol.maxFunctionBlock || badOperator {
                buffer.removeFirst()
                skipped += 1
                continue
            }
            guard buffer.count >= BoseProtocol.headerLength,
                  let op = BoseProtocol.operatorOf(flags: buffer[2]) else { break }
            let total = BoseProtocol.headerLength + Int(buffer[3])
            guard buffer.count >= total else { break } // wait for more
            reportSkipped()
            frames.append(BoseFrame(buffer[0], buffer[1], op, Array(buffer[BoseProtocol.headerLength..<total])))
            buffer.removeFirst(total)
        }
        reportSkipped()
        return frames
    }

    private func reportSkipped() {
        guard skipped > 0 else { return }
        onProblem?(.skippedBytes(skipped))
        skipped = 0
    }
}
