//
//  SonyProtocolEngineTests.swift
//  SonyAirPodsMacTests
//
//  Runs both in Xcode (as the app's unit-test target) and with `swift test`
//  (against the SonyMDRCore package defined in Package.swift).
//

import XCTest
#if canImport(SonyMDRCore)
@testable import SonyMDRCore
#else
@testable import SonyAirPodsMac
#endif

// MARK: - Codec

final class MDRCodecTests: XCTestCase {

    func testEncodeInitRequestMatchesKnownBytes() {
        // type 0C, seq 00, len 00000002, payload 00 00, checksum 0E
        let bytes = MDRCodec.encode(MDRFrame(type: .command1, sequence: 0, payload: SonyCommand.initRequest()))
        XCTAssertEqual(bytes, [0x3E, 0x0C, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x0E, 0x3C])
    }

    func testEncodeAckFrame() {
        let bytes = MDRCodec.encode(SonyProtocolEngine.ackFrame(forReceivedSequence: 0))
        XCTAssertEqual(bytes, [0x3E, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x02, 0x3C])
    }

    func testEscapeUsesMaskedBytes() {
        XCTAssertEqual(MDRCodec.escape([0x3C, 0x3D, 0x3E, 0x41]),
                       [0x3D, 0x2C, 0x3D, 0x2D, 0x3D, 0x2E, 0x41])
    }

    func testUnescapeRoundTripsEveryByte() throws {
        let all = (0...255).map { UInt8($0) }
        XCTAssertEqual(try MDRCodec.unescape(MDRCodec.escape(all)), all)
    }

    func testUnescapeRejectsDanglingEscape() {
        XCTAssertThrowsError(try MDRCodec.unescape([0x01, 0x3D])) { error in
            XCTAssertEqual(error as? MDRFramingError, .danglingEscape)
        }
    }

    func testUnescapeRejectsUnknownEscapeSequence() {
        XCTAssertThrowsError(try MDRCodec.unescape([0x3D, 0x41])) { error in
            XCTAssertEqual(error as? MDRFramingError, .invalidEscape(0x41))
        }
    }

    func testEscapedBodyNeverContainsMarkers() {
        // 0x68 0x15 ... level 0x3C would collide with the trailer if unescaped.
        let frame = MDRFrame(type: .command1, sequence: 1, payload: [0x68, 0x3E, 0x3C, 0x3D])
        let wire = MDRCodec.encode(frame)
        let inner = wire[1..<(wire.count - 1)]
        XCTAssertFalse(inner.contains(0x3E))
        XCTAssertFalse(inner.contains(0x3C))
    }

    func testEncodeDecodeRoundTrip() throws {
        let frame = MDRFrame(type: .command1, sequence: 1,
                             payload: SonyCommand.setSoundMode(.ambientSound, focusOnVoice: true, ambientLevel: 15,
                                                               layout: .v2(subcode: 0x17, hasWindByte: true)))
        XCTAssertEqual(try MDRCodec.decode(MDRCodec.encode(frame)), frame)
    }

    func testChecksumIsComputedOverUnescapedBytes() throws {
        // Payload that makes the checksum itself need escaping:
        // 0C + 00 + 00 00 00 01 + 30 = 0x3D -> must go out as 3D 2D.
        let wire = MDRCodec.encode(MDRFrame(type: .command1, sequence: 0, payload: [0x30]))
        XCTAssertEqual(wire, [0x3E, 0x0C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x30, 0x3D, 0x2D, 0x3C])
        XCTAssertEqual(try MDRCodec.decode(wire).payload, [0x30])
    }

    func testDecodeRejectsBadChecksum() {
        var wire = MDRCodec.encode(MDRFrame(type: .command1, sequence: 0, payload: [0x10, 0x00]))
        wire[wire.count - 2] &+= 1
        XCTAssertThrowsError(try MDRCodec.decode(wire)) { error in
            guard case .checksumMismatch = error as? MDRFramingError else {
                return XCTFail("expected checksum mismatch, got \(error)")
            }
        }
    }

    func testDecodeRejectsLengthMismatch() {
        // Declares 3 payload bytes but carries 2.
        var body: [UInt8] = [0x0C, 0x00, 0x00, 0x00, 0x00, 0x03, 0x10, 0x00]
        body.append(MDRCodec.checksum(body))
        let wire = [0x3E] + MDRCodec.escape(body) + [0x3C]
        XCTAssertThrowsError(try MDRCodec.decode(wire)) { error in
            XCTAssertEqual(error as? MDRFramingError, .lengthMismatch(declared: 3, actual: 2))
        }
    }

    func testDecodeRejectsMissingMarkers() {
        XCTAssertThrowsError(try MDRCodec.decode([0x0C, 0x00])) { error in
            XCTAssertEqual(error as? MDRFramingError, .missingMarkers)
        }
    }
}

// MARK: - Stream parser

final class MDRStreamParserTests: XCTestCase {

    func testParsesFrameSplitAcrossChunks() throws {
        let frame = MDRFrame(type: .command1, sequence: 1, payload: [0x11, 0x00, 0x50, 0x01])
        let wire = MDRCodec.encode(frame)
        var parser = MDRStreamParser()
        XCTAssertTrue(parser.feed(Array(wire[0..<4])).isEmpty)
        let results = parser.feed(Array(wire[4...]))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(try results[0].get(), frame)
    }

    func testParsesMultipleFramesInOneChunkAndIgnoresNoise() throws {
        let a = MDRFrame(type: .ack, sequence: 1, payload: [])
        let b = MDRFrame(type: .command1, sequence: 0, payload: [0x69, 0x02, 0x01])
        var parser = MDRStreamParser()
        let results = parser.feed([0xFF, 0x00] + MDRCodec.encode(a) + [0x42] + MDRCodec.encode(b))
        XCTAssertEqual(try results.map { try $0.get() }, [a, b])
    }

    func testTruncatedFrameIsDroppedWhenNewHeaderArrives() throws {
        let good = MDRFrame(type: .command1, sequence: 0, payload: [0x01, 0x00, 0x40, 0x10])
        var parser = MDRStreamParser()
        let results = parser.feed([0x3E, 0x0C, 0x00] + MDRCodec.encode(good))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(try results[0].get(), good)
    }
}

// MARK: - ACK state machine

final class SonyProtocolEngineTests: XCTestCase {

    private var scheduler: ManualScheduler!
    private var engine: SonyProtocolEngine!
    private var written: [[UInt8]] = []
    private var received: [MDRFrame] = []

    override func setUp() {
        super.setUp()
        scheduler = ManualScheduler()
        engine = SonyProtocolEngine(configuration: .init(ackTimeout: 1, maxRetransmissions: 2), scheduler: scheduler)
        written = []
        received = []
        engine.transmit = { [unowned self] bytes in written.append(bytes); return true }
        engine.onFrame = { [unowned self] frame in received.append(frame) }
    }

    private func decodedWrites() throws -> [MDRFrame] {
        try written.map { try MDRCodec.decode($0) }
    }

    func testOnlyOneCommandInFlightUntilAcked() throws {
        engine.send([0x00, 0x00])
        engine.send([0x10, 0x00])
        XCTAssertEqual(written.count, 1)
        XCTAssertEqual(try decodedWrites()[0].sequence, 0)

        // Device ACKs with the next sequence number (1).
        engine.receive(MDRCodec.encode(MDRFrame(type: .ack, sequence: 1, payload: [])))
        XCTAssertEqual(written.count, 2)
        let second = try decodedWrites()[1]
        XCTAssertEqual(second.sequence, 1)
        XCTAssertEqual(second.payload, [0x10, 0x00])
        XCTAssertEqual(engine.sequence, 1)
    }

    func testStaleAckIsIgnored() {
        engine.send([0x00, 0x00])
        engine.send([0x10, 0x00])
        // An ACK carrying our *current* sequence is a duplicate.
        engine.receive(MDRCodec.encode(MDRFrame(type: .ack, sequence: 0, payload: [])))
        XCTAssertEqual(written.count, 1)
        XCTAssertFalse(engine.isIdle)
    }

    func testIncomingCommandIsAckedWithToggledSequenceAndDelivered() throws {
        let notify = MDRFrame(type: .command1, sequence: 0, payload: [0x13, 0x00, 0x46, 0x00])
        engine.receive(MDRCodec.encode(notify))
        XCTAssertEqual(try decodedWrites(), [MDRFrame(type: .ack, sequence: 1, payload: [])])
        XCTAssertEqual(received, [notify])

        let notify2 = MDRFrame(type: .command2, sequence: 1, payload: [0x69, 0x02])
        engine.receive(MDRCodec.encode(notify2))
        XCTAssertEqual(try decodedWrites().last, MDRFrame(type: .ack, sequence: 0, payload: []))
    }

    func testAckForIncomingFrameDoesNotDisturbInFlightCommand() throws {
        engine.send([0x00, 0x00])
        engine.send([0x10, 0x00])
        engine.receive(MDRCodec.encode(MDRFrame(type: .command1, sequence: 1, payload: [0x01, 0x00, 0x40, 0x10])))
        // Our init (1) + our ACK to the device (2); battery still waits for the ACK.
        XCTAssertEqual(written.count, 2)
        XCTAssertEqual(try decodedWrites()[1].type, .ack)
    }

    func testRetransmitsThenDropsAndMovesOn() throws {
        var dropped: [[UInt8]] = []
        engine.onCommandDropped = { dropped.append($0) }
        engine.send([0x00, 0x00])
        engine.send([0x10, 0x00])

        scheduler.fireAll() // retry 1
        scheduler.fireAll() // retry 2
        XCTAssertEqual(written.count, 3)
        XCTAssertTrue(try decodedWrites().allSatisfy { $0.payload == [0x00, 0x00] && $0.sequence == 0 })

        scheduler.fireAll() // give up -> next command goes out
        XCTAssertEqual(dropped, [[0x00, 0x00]])
        XCTAssertEqual(written.count, 4)
        XCTAssertEqual(try decodedWrites()[3].payload, [0x10, 0x00])
    }

    func testAckCancelsTimer() {
        engine.send([0x00, 0x00])
        XCTAssertEqual(scheduler.activeCount, 1)
        engine.receive(MDRCodec.encode(MDRFrame(type: .ack, sequence: 1, payload: [])))
        XCTAssertEqual(scheduler.activeCount, 0)
        XCTAssertTrue(engine.isIdle)
    }

    func testSynchronousAckLeavesNoStaleTimer() throws {
        var acked: [[UInt8]] = []
        engine.onCommandAcknowledged = { acked.append($0) }
        // A transport that ACKs inside the write call.
        engine.transmit = { [unowned self] bytes in
            written.append(bytes)
            if let frame = try? MDRCodec.decode(bytes), frame.type != .ack {
                engine.receive(MDRCodec.encode(SonyProtocolEngine.ackFrame(forReceivedSequence: frame.sequence)))
            }
            return true
        }
        engine.send([0x00, 0x00])
        engine.send([0x10, 0x00])
        XCTAssertEqual(written.count, 2)
        XCTAssertEqual(acked, [[0x00, 0x00], [0x10, 0x00]])
        XCTAssertEqual(scheduler.activeCount, 0)
        XCTAssertTrue(engine.isIdle)
    }

    func testResetClearsQueueAndSequence() {
        engine.send([0x00, 0x00])
        engine.receive(MDRCodec.encode(MDRFrame(type: .ack, sequence: 1, payload: [])))
        engine.send([0x10, 0x00])
        engine.send([0x66, 0x02])
        engine.reset()
        XCTAssertTrue(engine.isIdle)
        XCTAssertEqual(engine.sequence, 0)
    }
}

// MARK: - Commands & decoder

final class SonyCommandTests: XCTestCase {

    func testV1SoundModePayloads() {
        let layout = SonyANCLayout.v1(windNoiseVariant: false)
        XCTAssertEqual(SonyCommand.setSoundMode(.noiseCancelling, focusOnVoice: false, ambientLevel: 20, layout: layout),
                       [0x68, 0x02, 0x11, 0x00, 0x01, 0x01, 0x00, 0x00])
        XCTAssertEqual(SonyCommand.setSoundMode(.ambientSound, focusOnVoice: true, ambientLevel: 12, layout: layout),
                       [0x68, 0x02, 0x11, 0x00, 0x00, 0x01, 0x01, 0x0C])
        XCTAssertEqual(SonyCommand.setSoundMode(.off, focusOnVoice: true, ambientLevel: 12, layout: layout),
                       [0x68, 0x02, 0x00, 0x00, 0x00, 0x01, 0x00, 0x0C])
    }

    func testV1WindVariantSoundModePayload() {
        XCTAssertEqual(SonyCommand.setSoundMode(.noiseCancelling, focusOnVoice: false, ambientLevel: 5,
                                                layout: .v1(windNoiseVariant: true)),
                       [0x68, 0x02, 0x11, 0x02, 0x02, 0x01, 0x00, 0x00])
    }

    func testV2SoundModePayloads() {
        XCTAssertEqual(SonyCommand.setSoundMode(.noiseCancelling, focusOnVoice: false, ambientLevel: 20,
                                                layout: .v2(subcode: 0x15, hasWindByte: false)),
                       [0x68, 0x15, 0x01, 0x01, 0x00, 0x00, 0x14])
        XCTAssertEqual(SonyCommand.setSoundMode(.ambientSound, focusOnVoice: true, ambientLevel: 99,
                                                layout: .v2(subcode: 0x17, hasWindByte: true)),
                       [0x68, 0x17, 0x01, 0x01, 0x01, 0x02, 0x01, 0x14])
        XCTAssertEqual(SonyCommand.setSoundMode(.off, focusOnVoice: false, ambientLevel: 0,
                                                layout: .v2(subcode: 0x15, hasWindByte: false)),
                       [0x68, 0x15, 0x01, 0x00, 0x00, 0x00, 0x01])
    }

    func testBatteryRequests() {
        XCTAssertEqual(SonyCommand.batteryRequest(.single, version: .v1), [0x10, 0x00])
        XCTAssertEqual(SonyCommand.batteryRequest(.dual, version: .v1), [0x10, 0x01])
        XCTAssertEqual(SonyCommand.batteryRequest(.single, version: .v2), [0x22, 0x00])
        XCTAssertEqual(SonyCommand.batteryRequest(.dual, version: .v2), [0x22, 0x09])
        XCTAssertEqual(SonyCommand.batteryRequest(.chargingCase, version: .v2), [0x22, 0x0A])
    }

    func testUpscalingAndSpeakToChat() {
        XCTAssertEqual(SonyCommand.setUpscaling(true, version: .v1), [0xE8, 0x02, 0x00, 0x01])
        XCTAssertEqual(SonyCommand.setUpscaling(false, version: .v2), [0xE8, 0x01, 0x00])
        XCTAssertEqual(SonyCommand.setSpeakToChat(true, version: .v1), [0xF8, 0x05, 0x01, 0x01])
        XCTAssertEqual(SonyCommand.setSpeakToChat(true, version: .v2), [0xF8, 0x0C, 0x00, 0x01])
    }

    func testSoundModeCycle() {
        XCTAssertEqual(SoundMode.noiseCancelling.next, .ambientSound)
        XCTAssertEqual(SoundMode.ambientSound.next, .off)
        XCTAssertEqual(SoundMode.off.next, .noiseCancelling)

        let ambientOnly = SoundControlSupport.ambientOnly.supportedModes
        XCTAssertEqual(SoundMode.off.next(in: ambientOnly), .ambientSound)
        XCTAssertEqual(SoundMode.ambientSound.next(in: ambientOnly), .off)
        XCTAssertEqual(SoundMode.noiseCancelling.next(in: ambientOnly), .ambientSound)
        XCTAssertNil(SoundMode.off.next(in: []))
    }

    func testAmbientOnlyANCPayloads() {
        let seamless = SonyANCLayout.v2AmbientOnly(subcode: 0x22)
        XCTAssertEqual(SonyCommand.soundModeRequest(layout: seamless), [0x66, 0x22])
        XCTAssertEqual(SonyCommand.setSoundMode(.ambientSound, focusOnVoice: true, ambientLevel: 7, layout: seamless),
                       [0x68, 0x22, 0x01, 0x01, 0x01, 0x07])
        XCTAssertEqual(SonyCommand.setSoundMode(.off, focusOnVoice: true, ambientLevel: 7, layout: seamless),
                       [0x68, 0x22, 0x01, 0x00, 0x00, 0x07])
        XCTAssertEqual(SonyCommand.setSoundMode(.ambientSound, focusOnVoice: false, ambientLevel: 7,
                                                layout: .v2AmbientOnly(subcode: 0x21)),
                       [0x68, 0x21, 0x01, 0x01, 0x00, 0x01])
        XCTAssertEqual(SonyPayloadDecoder.decode([0x69, 0x22, 0x00, 0x01, 0x01, 0x0F], version: .v2),
                       .soundMode(.ambientSound, focusOnVoice: true, ambientLevel: 15, layout: seamless))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x67, 0x21, 0x00, 0x00, 0x00, 0x00], version: .v2),
                       .soundMode(.off, focusOnVoice: false, ambientLevel: 0, layout: .v2AmbientOnly(subcode: 0x21)))
        XCTAssertEqual(SonyANCLayout.defaultLayout(for: .v2, soundControl: .ambientOnly), seamless)
    }

    func testSoundControlSupportByModel() {
        XCTAssertEqual(SoundControlSupport.forModel(named: "WF-C510"), .ambientOnly)
        XCTAssertEqual(SoundControlSupport.forModel(named: "WF-C500"), .none)
        XCTAssertEqual(SoundControlSupport.forModel(named: "WF-1000XM5"), .noiseCancellingAndAmbient)
        XCTAssertEqual(SoundControlSupport.forModel(named: "WH-1000XM4"), .noiseCancellingAndAmbient)
        XCTAssertEqual(SonyCommand.batteryRequest(.dualAlternate, version: .v2), [0x22, 0x01])
    }

    func testDecodeInitReplyDetectsVersion() {
        XCTAssertEqual(SonyPayloadDecoder.decode([0x01, 0x00, 0x40, 0x10], version: nil), .protocolInfo(.v1))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x01, 0x00, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00], version: nil),
                       .protocolInfo(.v2))
    }

    func testDecodeBattery() {
        XCTAssertEqual(SonyPayloadDecoder.decode([0x11, 0x00, 0x46, 0x01], version: .v1),
                       .battery(kind: .single, level: 70, isCharging: true, rightLevel: nil, rightCharging: nil))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x25, 0x09, 0x50, 0x00, 0x5A, 0x01], version: .v2),
                       .battery(kind: .dual, level: 80, isCharging: false, rightLevel: 90, rightCharging: true))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x23, 0x0A, 0x20, 0x00], version: .v2),
                       .battery(kind: .chargingCase, level: 32, isCharging: false, rightLevel: nil, rightCharging: nil))
    }

    func testDecodeANCRoundTripsThroughEncoder() {
        let layouts: [SonyANCLayout] = [.v1(windNoiseVariant: false), .v1(windNoiseVariant: true),
                                        .v2(subcode: 0x15, hasWindByte: false),
                                        .v2(subcode: 0x17, hasWindByte: true)]
        for layout in layouts {
            let version: SonyProtocolVersion
            if case .v1 = layout { version = .v1 } else { version = .v2 }
            var set = SonyCommand.setSoundMode(.ambientSound, focusOnVoice: true, ambientLevel: 7, layout: layout)
            set[0] = MDRPayload.ancNotify
            if case .v1 = layout { set[2] = 0x01 } // device reports "enabled" as 0x01
            XCTAssertEqual(SonyPayloadDecoder.decode(set, version: version),
                           .soundMode(.ambientSound, focusOnVoice: true, ambientLevel: 7, layout: layout),
                           "layout \(layout)")

            var nc = SonyCommand.setSoundMode(.noiseCancelling, focusOnVoice: false, ambientLevel: 7, layout: layout)
            nc[0] = MDRPayload.ancReply
            guard case .soundMode(let mode, _, _, _)? = SonyPayloadDecoder.decode(nc, version: version) else {
                return XCTFail("no decode for \(layout)")
            }
            XCTAssertEqual(mode, .noiseCancelling, "layout \(layout)")
        }
    }

    func testDecodeSpeakToChatAndUpscaling() {
        XCTAssertEqual(SonyPayloadDecoder.decode([0xF9, 0x05, 0x01, 0x01], version: .v1), .speakToChat(true))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xF9, 0x0C, 0x01, 0x01], version: .v2), .speakToChat(false))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xE9, 0x02, 0x00, 0x01], version: .v1), .upscaling(true))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xE7, 0x01, 0x01], version: .v2), .upscaling(true))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x59, 0x00, 0x16, 0x00], version: .v2), .equalizer(.bassBoost))
    }
}
