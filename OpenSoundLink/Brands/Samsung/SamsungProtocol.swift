//
//  SamsungProtocol.swift
//  OpenSoundLink
//
//  Wire format of the Samsung Galaxy Buds control channel (Bluetooth Classic
//  RFCOMM): service UUIDs, the name rule, the device-id service, both
//  framings, the CRC and the stream parser. Message ids and payloads are in
//  SamsungCommands.swift.
//
//  Ported from GalaxyBudsClient (github.com/timschneeb/GalaxyBudsClient,
//  GPL-3.0, Tim Schneeberger and contributors): SppMessage.cs, Crc16.cs and
//  Model/Constants.cs. Cross-checked against BudsLink
//  (github.com/maniacx/BudsLink, GPL-3.0), QuickBuds' SAMSUNG-PROTOCOL.md
//  (GPL-3.0) and Gadgetbridge's Galaxy Buds support (AGPL-3.0, read as
//  documentation only). docs/multi-brand.md section 1d lists what each one
//  confirms.
//
//  Frames (Galaxy Buds+ and later; the 2019 Galaxy Buds use the legacy one):
//      FD <header u16 LE> <id> <payload> <crc u16 LE> DD
//      FE <type> <size>   <id> <payload> <crc u16 LE> EE      (legacy)
//  size = 1 (id) + payload + 2 (CRC), the low 10 bits of the header. Header
//  bit 0x2000 marks a fragment. The CRC is CRC-16/XMODEM over the id and the
//  payload. No escaping.
//
//  Foundation-only.
//

import Foundation

enum SamsungProtocol {

    /// The control service of the Galaxy Buds2 and later ("SppNew" in
    /// GalaxyBudsClient). Samsung's own, so it is detection evidence.
    static let serviceUUID = "2E73A4AD-332D-41FC-90E2-16BEF06523F2"
    /// Plain SPP: the control service of the Buds+, Buds Live and Buds Pro
    /// (GalaxyBudsClient, Gadgetbridge, BudsLink). Tried only when the buds
    /// don't list `serviceUUID`; never detection evidence.
    static let serialPortServiceUUID = "00001101-0000-1000-8000-00805F9B34FB"
    /// The 2019 Galaxy Buds (legacy framing). Not driven: a device that lists
    /// it is not taken for supported Galaxy Buds. Note the `34FD`: it is not
    /// on the Bluetooth base UUID.
    static let legacyServiceUUID = "00001102-0000-1000-8000-00805F9B34FD"
    /// Galaxy Buds list a service whose UUID ends in their device id (the
    /// model and colour), e.g. `…86A553DB0146` = 0x0146, Buds2 Pro grey.
    /// GalaxyBudsClient and BudsLink identify the model from it, which
    /// survives renaming the buds.
    static let deviceIDServicePrefix = "D908AAB5-7A90-4CBE-8641-86A553DB"

    /// What the transport tries, in order: Samsung's service, else SPP.
    static let serviceCandidates = [serviceUUID, serialPortServiceUUID]

    /// The device id in a device-id service UUID, nil for any other UUID.
    static func deviceID(fromServiceUUID uuid: String) -> UInt16? {
        let upper = uuid.uppercased()
        guard upper.hasPrefix(deviceIDServicePrefix) else { return nil }
        let hex = upper.dropFirst(deviceIDServicePrefix.count)
        guard hex.count == 4 else { return nil }
        return UInt16(hex, radix: 16)
    }

    /// The first device id among `uuids`.
    static func deviceID(in uuids: [String]) -> UInt16? {
        uuids.lazy.compactMap(deviceID(fromServiceUUID:)).first
    }

    /// UUIDs the app reads from SDP records by pattern for detection: the
    /// device-id service and the legacy service (which rules a device out).
    static func isDetectionUUID(_ uuid: String) -> Bool {
        deviceID(fromServiceUUID: uuid) != nil || uuid.uppercased() == legacyServiceUUID
    }

    /// The SDP UUID that shows a device is supported Galaxy Buds: Samsung's
    /// control service, else a device-id service. Uppercased `uuids`. nil for
    /// the 2019 Galaxy Buds (they list the legacy service), whose framing
    /// isn't driven. Plain SPP is never evidence.
    static func detectionEvidence(in uuids: Set<String>) -> String? {
        guard !uuids.contains(legacyServiceUUID) else { return nil }
        if uuids.contains(serviceUUID) { return serviceUUID }
        return uuids.sorted().first { deviceID(fromServiceUUID: $0) != nil }
    }

    /// Galaxy Buds ship as "Galaxy Buds+ (A1B2)", "Galaxy Buds2 Pro (C3D4)" and
    /// so on. The bare "Galaxy Buds (A1B2)" is the 2019 model, which speaks
    /// the legacy framing: not matched.
    static func nameLooksLikeGalaxyBuds(_ name: String) -> Bool {
        let lower = name.lowercased().trimmingCharacters(in: .whitespaces)
        guard lower.hasPrefix("galaxy buds") else { return false }
        let rest = lower.dropFirst("galaxy buds".count)
        return !rest.isEmpty && !rest.hasPrefix(" (")
    }

    /// Header bits above the size (Buds+ framing).
    static let sizeMask: UInt16 = 0x03FF
    static let fragmentFlag: UInt16 = 0x2000
    /// Set on some frames from the buds and clear on others (captures). The
    /// sources disagree on what it means; we send it clear, as Gadgetbridge
    /// does, and ignore it on receipt.
    static let typeFlag: UInt16 = 0x1000

    /// id + CRC.
    static let minimumSize = 3
    /// Start, header (2 bytes), end.
    static let overhead = 4
}

/// The two frame layouts.
enum SamsungFraming: Equatable {
    /// Galaxy Buds+ and later: `FD <size u16 LE> … DD`.
    case standard
    /// The 2019 Galaxy Buds: `FE <type> <size> … EE`.
    case legacy

    var startByte: UInt8 {
        switch self {
        case .standard: return 0xFD
        case .legacy: return 0xFE
        }
    }

    var endByte: UInt8 {
        switch self {
        case .standard: return 0xDD
        case .legacy: return 0xEE
        }
    }
}

// MARK: - CRC

enum SamsungCRC {
    /// CRC-16/XMODEM: polynomial 0x1021, init 0, not reflected, no final
    /// XOR. Check value for "123456789" is 0x31C3. GalaxyBudsClient's table
    /// starts 0, 4129 (0x1021), 8258…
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

struct SamsungFrame: Equatable {
    var id: UInt8
    var payload: [UInt8]
    /// Standard framing: the header bits above the size. Legacy: the type
    /// byte (0 from the phone, 1 from the buds).
    var flags: UInt16

    init(id: UInt8, payload: [UInt8] = [], flags: UInt16 = 0) {
        self.id = id
        self.payload = payload
        self.flags = flags
    }

    var isFragment: Bool { flags & SamsungProtocol.fragmentFlag != 0 }

    /// id + payload + CRC.
    var size: Int { SamsungProtocol.minimumSize + payload.count }

    func encoded(_ framing: SamsungFraming = .standard) -> [UInt8] {
        var bytes: [UInt8] = [framing.startByte]
        switch framing {
        case .standard:
            let header = UInt16(size) & SamsungProtocol.sizeMask | flags & ~SamsungProtocol.sizeMask
            bytes += [UInt8(header & 0xFF), UInt8(header >> 8)]
        case .legacy:
            bytes += [UInt8(truncatingIfNeeded: flags), UInt8(truncatingIfNeeded: size)]
        }
        let body = [id] + payload
        let crc = SamsungCRC.xmodem(body)
        bytes += body
        bytes += [UInt8(crc & 0xFF), UInt8(crc >> 8)]
        bytes.append(framing.endByte)
        return bytes
    }
}

// MARK: - Stream parser

/// Turns the RFCOMM byte stream into frames: skips bytes before a start
/// byte, waits for the whole frame, handles several frames in one read, and
/// drops a frame with a bad size, end byte or CRC (resyncing one byte later,
/// since a start byte can occur inside a payload). Fragments (firmware,
/// dumps, traces) are dropped whole.
final class SamsungStreamParser {
    enum Problem: Equatable {
        case skippedBytes(Int)
        case badSize(Int)
        case badEnd(id: UInt8)
        case badCRC(id: UInt8)
        case droppedFragment(id: UInt8)
    }

    let framing: SamsungFraming
    var onProblem: ((Problem) -> Void)?

    private var buffer: [UInt8] = []

    init(framing: SamsungFraming = .standard) {
        self.framing = framing
    }

    func reset() { buffer.removeAll() }

    func append(_ bytes: [UInt8]) -> [SamsungFrame] {
        buffer += bytes
        var frames: [SamsungFrame] = []
        while true {
            guard let start = buffer.firstIndex(of: framing.startByte) else {
                if !buffer.isEmpty { onProblem?(.skippedBytes(buffer.count)) }
                buffer.removeAll()
                break
            }
            if start > 0 {
                onProblem?(.skippedBytes(start))
                buffer.removeFirst(start)
            }
            guard buffer.count >= 3 else { break }
            let size: Int
            let flags: UInt16
            switch framing {
            case .standard:
                let header = UInt16(buffer[1]) | UInt16(buffer[2]) << 8
                size = Int(header & SamsungProtocol.sizeMask)
                flags = header & ~SamsungProtocol.sizeMask
            case .legacy:
                size = Int(buffer[2])
                flags = UInt16(buffer[1])
            }
            guard size >= SamsungProtocol.minimumSize else {
                onProblem?(.badSize(size))
                buffer.removeFirst()
                continue
            }
            let total = size + SamsungProtocol.overhead
            guard buffer.count >= total else { break } // wait for more
            let id = buffer[3]
            guard buffer[total - 1] == framing.endByte else {
                onProblem?(.badEnd(id: id))
                buffer.removeFirst()
                continue
            }
            let crcStart = total - 3
            let received = UInt16(buffer[crcStart]) | UInt16(buffer[crcStart + 1]) << 8
            guard received == SamsungCRC.xmodem(buffer[3..<crcStart]) else {
                onProblem?(.badCRC(id: id))
                buffer.removeFirst()
                continue
            }
            let frame = SamsungFrame(id: id, payload: Array(buffer[4..<crcStart]), flags: flags)
            buffer.removeFirst(total)
            if frame.isFragment {
                onProblem?(.droppedFragment(id: id))
            } else {
                frames.append(frame)
            }
        }
        return frames
    }
}
