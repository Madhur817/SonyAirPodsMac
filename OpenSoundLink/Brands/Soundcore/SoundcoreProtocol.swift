//
//  SoundcoreProtocol.swift
//  OpenSoundLink
//
//  Wire format of the Anker Soundcore control channel (Bluetooth Classic
//  RFCOMM): service UUIDs, framing, checksum and the stream parser. Commands
//  and payloads are in SoundcoreCommands.swift, the per-model state layouts
//  in SoundcoreModels.swift.
//
//  Ported from OpenSCQ30 (github.com/Oppzippy/OpenSCQ30, GPL-3.0-or-later,
//  Copyright Kyle Scheuing), lib/src/devices/soundcore/common/packet*.
//  Cross-checked with QuickBuds docs/SOUNDCORE-PROTOCOL.md (GPL-3.0).
//  Gadgetbridge (AGPL-3.0) was not used. See docs/multi-brand.md.
//
//  Frame (no escaping):
//      <direction 5> <command 2> <length u16 LE> <body> <checksum>
//  direction: host → buds 08 EE 00 00 00, buds → host 09 FF 00 00 01.
//  length counts the whole frame, direction and checksum included.
//  checksum = sum of every byte before it, mod 256.
//
//  Foundation-only.
//

import Foundation

enum SoundcoreProtocol {

    /// The vendor RFCOMM service: `0CF12D31-FAC3-4553-BD80-D6832E7xxxxx`,
    /// the last 5 hex digits naming the model (e.g. `…2E7B3936` on a Space
    /// A40). This is everything before them.
    static let vendorServiceUUIDPrefix = "0CF12D31-FAC3-4553-BD80-D6832E7"
    /// Plain SPP: only for buds that list no vendor service (OpenSCQ30's
    /// fallback). A Space A40 that lists the vendor service gives no state on
    /// SPP, so never prefer it.
    static let serialPortServiceUUID = "00001101-0000-1000-8000-00805F9B34FB"

    static func isVendorServiceUUID(_ uuid: String) -> Bool {
        let upper = uuid.uppercased()
        return upper.count == 36 && upper.hasPrefix(vendorServiceUUIDPrefix)
    }

    /// The RFCOMM services to try for a device that lists `listed` in SDP:
    /// its vendor services, else plain SPP if listed. An empty list means the
    /// SDP record isn't known yet; the vendor UUID can't be guessed (its
    /// suffix is per model), so nothing is returned and the adapter must run
    /// an SDP query first.
    static func serviceCandidates(listed: [String]) -> [String] {
        let upper = listed.map { $0.uppercased() }
        var vendor: [String] = []
        for uuid in upper where isVendorServiceUUID(uuid) && !vendor.contains(uuid) { vendor.append(uuid) }
        if !vendor.isEmpty { return vendor }
        return upper.contains(serialPortServiceUUID) ? [serialPortServiceUUID] : []
    }

    /// The model suffix of a vendor service UUID: the last 5 hex digits, e.g.
    /// "B3936". nil for any other UUID.
    static func modelSuffix(ofServiceUUID uuid: String) -> String? {
        guard isVendorServiceUUID(uuid) else { return nil }
        return String(uuid.uppercased().suffix(5))
    }

    /// Name fallback for detection when SDP isn't cached: "Soundcore …" (and
    /// "Anker Soundcore …"), or a Soundcore series name followed by a model
    /// ("Liberty 4 NC", "Space A40", "Life Q30"). The series words alone are
    /// too common to count.
    static func nameLooksLikeSoundcore(_ name: String) -> Bool {
        let lower = name.lowercased().trimmingCharacters(in: .whitespaces)
        if lower.hasPrefix("soundcore") || lower.hasPrefix("anker soundcore") { return true }
        let seriesModels = ["liberty 4", "liberty 3", "liberty 2", "liberty 5", "liberty air", "liberty neo",
                            "space a40", "space q45", "space one", "life q", "life p", "life note",
                            "life dot", "life a1", "life a2", "life tune"]
        return seriesModels.contains { lower.hasPrefix($0) }
    }

    static let hostDirection: [UInt8] = [0x08, 0xEE, 0x00, 0x00, 0x00]
    static let budsDirection: [UInt8] = [0x09, 0xFF, 0x00, 0x00, 0x01]
    /// Direction 5 + command 2 + length 2 + checksum 1.
    static let overhead = 10
    /// The parser drops frames that claim more than this (the longest state
    /// reply in the model table is under 200 bytes).
    static let maxFrameLength = 1024
}

// MARK: - Commands

/// A command: two bytes, sent in this order. Written as one UInt16 with the
/// first byte high, so `06 81` is `0x0681`.
typealias SoundcoreCommand = UInt16

extension SoundcoreCommand {
    var soundcoreBytes: [UInt8] { [UInt8(self >> 8), UInt8(self & 0xFF)] }
}

// MARK: - Frame

struct SoundcoreFrame: Equatable {
    var command: SoundcoreCommand
    var body: [UInt8]
    /// true for frames the buds send (`09 FF 00 00 01`).
    var fromBuds: Bool

    init(command: SoundcoreCommand, body: [UInt8] = [], fromBuds: Bool = false) {
        self.command = command
        self.body = body
        self.fromBuds = fromBuds
    }

    func encoded() -> [UInt8] {
        let length = SoundcoreProtocol.overhead + body.count
        var bytes = fromBuds ? SoundcoreProtocol.budsDirection : SoundcoreProtocol.hostDirection
        bytes += command.soundcoreBytes
        bytes += [UInt8(length & 0xFF), UInt8((length >> 8) & 0xFF)]
        bytes += body
        bytes.append(SoundcoreFraming.checksum(bytes))
        return bytes
    }
}

enum SoundcoreFraming {
    static func checksum<S: Sequence>(_ bytes: S) -> UInt8 where S.Element == UInt8 {
        bytes.reduce(0) { $0 &+ $1 }
    }
}

// MARK: - Stream parser

/// Turns the RFCOMM byte stream into frames: skips bytes up to the next
/// direction header, waits for the whole frame, and drops frames with a bad
/// checksum or an impossible length (resyncing on the next header).
final class SoundcoreStreamParser {
    enum Problem: Equatable {
        case skippedBytes(Int)
        case badLength(Int)
        case badChecksum
    }

    var onProblem: ((Problem) -> Void)?
    /// The direction header to look for: the buds' by default; the host's for
    /// a simulated pair of buds reading what the session wrote.
    let header: [UInt8]

    private var buffer: [UInt8] = []

    init(readingFromBuds: Bool = true) {
        header = readingFromBuds ? SoundcoreProtocol.budsDirection : SoundcoreProtocol.hostDirection
    }

    func reset() { buffer.removeAll() }

    func append(_ bytes: [UInt8]) -> [SoundcoreFrame] {
        buffer += bytes
        var frames: [SoundcoreFrame] = []
        while true {
            guard let start = headerStart() else {
                // Keep a tail that could be the start of a header.
                let keep = partialHeaderLength()
                if buffer.count > keep { onProblem?(.skippedBytes(buffer.count - keep)) }
                buffer.removeFirst(buffer.count - keep)
                break
            }
            if start > 0 {
                onProblem?(.skippedBytes(start))
                buffer.removeFirst(start)
            }
            guard buffer.count >= 9 else { break }
            let length = Int(buffer[7]) | Int(buffer[8]) << 8
            guard length >= SoundcoreProtocol.overhead, length <= SoundcoreProtocol.maxFrameLength else {
                onProblem?(.badLength(length))
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= length else { break } // wait for more
            let frameBytes = Array(buffer[0..<length])
            guard SoundcoreFraming.checksum(frameBytes.dropLast()) == frameBytes[length - 1] else {
                onProblem?(.badChecksum)
                buffer.removeFirst()
                continue
            }
            buffer.removeFirst(length)
            let command = SoundcoreCommand(frameBytes[5]) << 8 | SoundcoreCommand(frameBytes[6])
            frames.append(SoundcoreFrame(command: command, body: Array(frameBytes[9..<(length - 1)]),
                                         fromBuds: header == SoundcoreProtocol.budsDirection))
        }
        return frames
    }

    private func headerStart() -> Int? {
        guard buffer.count >= header.count else { return nil }
        for i in 0...(buffer.count - header.count) where buffer[i] == header[0] {
            if Array(buffer[i..<(i + header.count)]) == header { return i }
        }
        return nil
    }

    /// How many bytes at the end of the buffer match the start of a header.
    private func partialHeaderLength() -> Int {
        var n = min(header.count - 1, buffer.count)
        while n > 0 {
            if Array(buffer.suffix(n)) == Array(header.prefix(n)) { return n }
            n -= 1
        }
        return 0
    }
}
