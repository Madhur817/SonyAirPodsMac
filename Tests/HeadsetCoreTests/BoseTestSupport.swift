//
//  BoseTestSupport.swift
//  HeadsetCoreTests
//
//  A simulated Bose headset that speaks BMAP, built from the frames the
//  sources document (docs/multi-brand.md, section 1e), so the session can be
//  tested without Bluetooth. Uses HeadsetManualScheduler from
//  OPPOTestSupport.
//

import Foundation
import XCTest
@testable import HeadsetCore

/// Plays the headset on the far end of the RFCOMM channel. Answers the
/// functions its configuration has, applies writes, refuses what a real
/// headset refuses, and sends what a real one sends on its own. Replies wait
/// in `outbox` until `run()`, like asynchronous Bluetooth callbacks.
final class FakeBoseHeadset: HeadsetTransport {

    struct Config {
        /// `00 03` payload: product id (big-endian) and variant. QC35.
        var productID: [UInt8]? = [0x40, 0x0C, 0x01]
        var bmapVersion = "1.0.4"
        /// Answers nothing until `00 01` was sent (bose-rfcomm: "some devices
        /// answer nothing until it is sent").
        var needsSessionOpener = true
        var firmware = "4.5.2"
        /// `02 02` payload: one byte on the QC35.
        var battery: [UInt8] = [0x50]
        /// `01 06`: the QC35's level and accepted-levels mask (nil: refuse the function).
        var anrLevel: UInt8? = 0x01
        var anrMask: UInt8 = 0x0B
        /// `01 05`: steps and step (nil: refuse the function).
        var cnc: (steps: UInt8, step: UInt8)? = nil
        /// `01 07`: (min, max, value, band) per band (nil: refuse the function).
        var equalizer: [(Int8, Int8, Int8, UInt8)]? = nil
        /// `1F 06` records (nil: no AudioModes block, refused with 03).
        var modes: [[UInt8]]? = nil
        var currentMode: UInt8 = 0
        /// A switch is answered with Processing and a Status follows
        /// (QuietComfort Headphones, BoseBar), not with a Result (QC Ultra).
        var switchAnswersProcessing = false
        /// `01 04` minutes and `01 03` flags (nil: refuse).
        var autoOff: UInt8? = 20
        var voicePromptFlags: UInt8? = 0x21
        /// The NC 700: writes are applied but not answered until `09 02`.
        var answersWritesOnlyWithNotifications = false
        /// Never answer frames at these addresses.
        var silent: Set<BoseAddress> = []
        /// Deliver each frame in pieces of this many bytes (nil = whole).
        var chunkSize: Int?
    }

    var config: Config
    var isOpen = false
    var opensSucceed = true
    private(set) var openCalls = 0
    private(set) var notificationsEnabled = false
    private var sessionOpened = false
    /// Every frame the session wrote, decoded.
    private(set) var received: [BoseFrame] = []
    private var outbox: [[UInt8]] = []
    private var pendingOpen = false
    private let parser = BoseStreamParser()

    weak var session: BoseDeviceSession?

    init(_ config: Config = Config()) {
        self.config = config
    }

    // MARK: Ready-made models

    /// QuietComfort 45: Quiet, Aware and two empty slots; 3-band EQ.
    static func qc45() -> Config {
        var config = Config()
        config.productID = [0x40, 0x39, 0x01]
        config.battery = [0x14, 0xFF, 0xFF, 0x00]
        config.anrLevel = nil
        config.autoOff = nil
        config.voicePromptFlags = nil
        config.equalizer = [(-10, 10, 0, 0), (-10, 10, 0, 1), (-10, 10, 0, 2)]
        config.modes = [modeRecord(0, prompt: 0x01, name: "Quiet", cnc: 0),
                        modeRecord(1, prompt: 0x02, name: "Aware", cnc: 10),
                        modeRecord(2, prompt: 0x00, name: "", cnc: 0, configurable: true),
                        modeRecord(3, prompt: 0x00, name: "", cnc: 0, configurable: true)]
        return config
    }

    /// NC 700: the 11-step scale, writes answered only after `09 02`.
    static func nc700() -> Config {
        var config = Config()
        config.productID = [0x40, 0x24, 0x01]
        config.needsSessionOpener = false
        config.battery = [0x5A, 0xFF, 0xFF, 0x00]
        config.anrLevel = nil
        config.autoOff = nil
        config.voicePromptFlags = nil
        config.cnc = (0x0B, 0x00)
        config.equalizer = [(-10, 10, 0, 0), (-10, 10, 0, 1), (-10, 10, 0, 2)]
        config.answersWritesOnlyWithNotifications = true
        return config
    }

    /// QC Ultra Earbuds (2nd Gen): four battery cells, modes, no EQ in the table.
    static func ultraEarbuds2() -> Config {
        var config = qc45()
        config.productID = [0x40, 0x62, 0x01]
        config.battery = [0x3C, 0xFF, 0xFF, 0x01, 0x46, 0xFF, 0xFF, 0x02, 0x50, 0xFF, 0xFF, 0x03, 0x3C, 0xFF, 0xFF, 0x04]
        config.equalizer = nil
        config.modes = [modeRecord(0, prompt: 0x01, name: "Quiet", cnc: 0),
                        modeRecord(1, prompt: 0x02, name: "Aware", cnc: 10),
                        modeRecord(2, prompt: 0x22, name: "Immersion", cnc: 0),
                        modeRecord(3, prompt: 0x00, name: "None", cnc: 10, configurable: true),
                        modeRecord(4, prompt: 0x00, name: "Commute", cnc: 3, configurable: true)]
        return config
    }

    /// A 47-byte mode record (the QC45 / QuietComfort Headphones layout).
    static func modeRecord(_ index: UInt8, prompt: UInt8, name: String, cnc: UInt8,
                           configurable: Bool = false) -> [UInt8] {
        var record: [UInt8] = [index, 0x00, prompt, configurable ? 1 : 0, configurable ? 1 : 0, 0x00]
        var nameField = Array(name.utf8.prefix(31))
        nameField += [UInt8](repeating: 0, count: 32 - nameField.count)
        record += nameField                       // 6…37
        record += [0x00, 0x00, 0x00, 0x09, cnc]   // 38…42
        record += [0x00, 0x00, 0x00, 0x00]        // 43…46
        return record
    }

    // MARK: HeadsetTransport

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
                    session?.receive(Array(bytes[start..<min(start + size, bytes.count)]))
                }
            } else {
                session?.receive(bytes)
            }
        }
    }

    /// Channel opened from the outside (the headset connected).
    func connect() {
        isOpen = true
        sessionOpened = false
        notificationsEnabled = false
        session?.transportDidOpen()
    }

    func close() {
        isOpen = false
        outbox.removeAll()
        session?.transportDidClose()
    }

    /// The headset's button switched mode: it sends the new current mode.
    func pushMode(_ index: UInt8) {
        config.currentMode = index
        send(BoseFunction.currentMode, .status, [index])
    }

    func pushANR(_ level: UInt8) {
        config.anrLevel = level
        send(BoseFunction.anr, .status, [level, config.anrMask])
    }

    /// Raw bytes as if the headset had sent them.
    func inject(_ bytes: [UInt8]) { outbox.append(bytes) }

    func sent(_ address: BoseAddress) -> [BoseFrame] { received.filter { $0.address == address } }

    func sentAddresses() -> [BoseAddress] { received.map { $0.address } }

    // MARK: Replies

    private func send(_ address: BoseAddress, _ op: BoseOperator, _ payload: [UInt8] = []) {
        outbox.append(BoseFrame(address, op, payload).encoded())
    }

    private func refuse(_ request: BoseFrame, _ code: UInt8) {
        send(request.address, .error, [code])
    }

    private func status(_ request: BoseFrame, _ payload: [UInt8]) {
        send(request.address, .status, payload)
    }

    /// A write's reply, held back on the NC 700 until notifications are on.
    private func writeReply(_ request: BoseFrame, _ payload: [UInt8]) {
        if config.answersWritesOnlyWithNotifications && !notificationsEnabled { return }
        status(request, payload)
    }

    private var equalizerPayload: [UInt8] {
        (config.equalizer ?? []).flatMap { [UInt8(bitPattern: $0.0), UInt8(bitPattern: $0.1), UInt8(bitPattern: $0.2), $0.3] }
    }

    private func respond(to request: BoseFrame) {
        guard !config.silent.contains(request.address) else { return }
        if request.address == BoseFunction.bmapVersion { sessionOpened = true }
        if config.needsSessionOpener && !sessionOpened { return }
        let p = request.payload
        switch (request.address, request.op) {
        case (BoseFunction.bmapVersion, .get):
            status(request, Array(config.bmapVersion.utf8))
        case (BoseFunction.productID, .get):
            if let id = config.productID { status(request, id) } else { refuse(request, BoseErrorCode.functionNotSupported) }
        case (BoseFunction.firmware, .get):
            status(request, Array(config.firmware.utf8))
        case (BoseFunction.battery, .get):
            status(request, config.battery)

        case (BoseFunction.anr, .get):
            guard let level = config.anrLevel else { return refuse(request, BoseErrorCode.functionNotSupported) }
            status(request, [level, config.anrMask])
        case (BoseFunction.anr, .setGet):
            guard config.anrLevel != nil else { return refuse(request, BoseErrorCode.functionNotSupported) }
            guard p.count == 1, p[0] < 8, config.anrMask & (1 << p[0]) != 0 else {
                return refuse(request, BoseErrorCode.invalidData)
            }
            config.anrLevel = p[0]
            writeReply(request, [p[0], config.anrMask])

        case (BoseFunction.cnc, .get):
            guard let cnc = config.cnc else { return refuse(request, BoseErrorCode.functionNotSupported) }
            status(request, [cnc.steps, cnc.step, 0x01])
        case (BoseFunction.cnc, .setGet):
            guard let cnc = config.cnc else { return refuse(request, BoseErrorCode.functionNotSupported) }
            guard p.count == 2, p[0] < cnc.steps, p[1] == 0x01 else { return refuse(request, BoseErrorCode.invalidData) }
            config.cnc = (cnc.steps, p[0])
            writeReply(request, [cnc.steps, p[0], 0x01])

        case (BoseFunction.equalizer, .get):
            guard config.equalizer != nil else { return refuse(request, BoseErrorCode.functionNotSupported) }
            status(request, equalizerPayload)
        case (BoseFunction.equalizer, .setGet):
            guard var bands = config.equalizer else { return refuse(request, BoseErrorCode.functionNotSupported) }
            guard p.count == 2, let i = bands.firstIndex(where: { $0.3 == p[1] }) else {
                return refuse(request, BoseErrorCode.invalidData)
            }
            let value = Int8(bitPattern: p[0])
            guard value >= bands[i].0, value <= bands[i].1 else { return refuse(request, BoseErrorCode.invalidData) }
            bands[i].2 = value
            config.equalizer = bands
            writeReply(request, equalizerPayload)

        case (BoseFunction.modesGetAll, .start):
            guard let modes = config.modes else { return refuse(request, BoseErrorCode.functionBlockNotSupported) }
            send(request.address, .processing)
            send(BoseFunction.currentMode, .status, [config.currentMode])
            for record in modes { send(BoseFunction.modeConfig, .status, record) }
            send(request.address, .result)
        case (BoseFunction.currentMode, .get):
            guard config.modes != nil else { return refuse(request, BoseErrorCode.functionBlockNotSupported) }
            status(request, [config.currentMode])
        case (BoseFunction.currentMode, .start):
            guard let modes = config.modes else { return refuse(request, BoseErrorCode.functionBlockNotSupported) }
            guard p.count == 2, Int(p[0]) < modes.count else { return refuse(request, BoseErrorCode.runtime) }
            config.currentMode = p[0]
            if config.switchAnswersProcessing {
                send(request.address, .processing)
                send(request.address, .status, [p[0]])
            } else {
                send(request.address, .result, [p[0]])
            }

        case (BoseFunction.autoOff, .get):
            guard let minutes = config.autoOff else { return refuse(request, BoseErrorCode.functionNotSupported) }
            status(request, [minutes])
        case (BoseFunction.autoOff, .setGet):
            guard config.autoOff != nil, p.count == 1 else { return refuse(request, BoseErrorCode.invalidData) }
            config.autoOff = p[0]
            writeReply(request, [p[0]])
        case (BoseFunction.voicePrompts, .get):
            guard let flags = config.voicePromptFlags else { return refuse(request, BoseErrorCode.functionNotSupported) }
            // based-connect's QC35 record: flags, 00, two unknown bytes, DE.
            status(request, [flags, 0x00, 0x00, 0x00, 0xDE])
        case (BoseFunction.voicePrompts, .setGet):
            guard config.voicePromptFlags != nil, p.count == 1 else { return refuse(request, BoseErrorCode.invalidData) }
            config.voicePromptFlags = p[0]
            writeReply(request, [p[0], 0x00, 0x00, 0x00, 0xDE])

        case (BoseFunction.notifications, .setGet):
            notificationsEnabled = true
            status(request, Array(p.dropFirst()))
        default:
            refuse(request, BoseErrorCode.functionNotSupported)
        }
    }
}
