//
//  OPPOCommandTests.swift
//  HeadsetCoreTests
//
//  Framing, payloads and decoders of the OPPO / OnePlus / realme protocol,
//  checked against frames captured on real buds (quoted in QuickBuds'
//  docs/OPPO-PROTOCOL.md) where one exists.
//

import XCTest
@testable import HeadsetCore

final class OPPOFramingTests: XCTestCase {

    func testHandshakeFrameMatchesCapture() {
        // "AA 07 00 00 00 01 01 00 00   handshake 0x0100, PayLen 0"
        let frame = OPPOFrame(command: 0x0100, sequence: 0x01)
        XCTAssertEqual(frame.encoded(), [0xAA, 0x07, 0x00, 0x00, 0x00, 0x01, 0x01, 0x00, 0x00])
    }

    func testSetANCOffFrameMatchesCapture() {
        // "AA 0A 00 00 04 04 06 03 00 01 01 01   set ANC Off"
        let (command, payload) = OPPORequest.setNoiseControl(bit: 0)
        let frame = OPPOFrame(command: command, sequence: 0x06, payload: payload)
        XCTAssertEqual(frame.encoded(), [0xAA, 0x0A, 0x00, 0x00, 0x04, 0x04, 0x06, 0x03, 0x00, 0x01, 0x01, 0x01])
    }

    func testParsesCapturedANCPush() {
        // "AA 0C 00 00 04 02 FF 05 00 03 01 01 08 00   ANC push (Seq FF)"
        let parser = OPPOStreamParser()
        let frames = parser.append([0xAA, 0x0C, 0x00, 0x00, 0x04, 0x02, 0xFF, 0x05, 0x00, 0x03, 0x01, 0x01, 0x08, 0x00])
        XCTAssertEqual(frames, [OPPOFrame(command: 0x0204, sequence: 0xFF, payload: [0x03, 0x01, 0x01, 0x08, 0x00])])
        XCTAssertEqual(OPPOReply.noiseControlMask(push: Array(frames[0].payload.dropFirst())), 0x0008)
    }

    func testLEB128Lengths() {
        XCTAssertEqual(OPPOFraming.leb128(7), [0x07])
        XCTAssertEqual(OPPOFraming.leb128(127), [0x7F])
        // "A 124-byte payload goes out as AA 83 01 (131). A 250-byte reply arrives as AA 81 02 (257)."
        XCTAssertEqual(OPPOFraming.leb128(131), [0x83, 0x01])
        XCTAssertEqual(OPPOFraming.leb128(257), [0x81, 0x02])
        XCTAssertEqual(OPPOFraming.decodeLEB128([0xAA, 0x81, 0x02], at: 1)?.value, 257)
        XCTAssertNil(OPPOFraming.decodeLEB128([0xAA, 0x81], at: 1), "needs another byte")
    }

    func testLongFrameRoundTrips() {
        let payload = (0..<124).map { UInt8($0) }
        let bytes = OPPOFrame(command: 0x0418, sequence: 0x20, payload: payload).encoded()
        XCTAssertEqual(Array(bytes.prefix(3)), [0xAA, 0x83, 0x01])
        XCTAssertEqual(OPPOStreamParser().append(bytes), [OPPOFrame(command: 0x0418, sequence: 0x20, payload: payload)])
    }

    func testParserWaitsForSplitReadsAndSkipsNoise() {
        let parser = OPPOStreamParser()
        var problems: [OPPOStreamParser.Problem] = []
        parser.onProblem = { problems.append($0) }
        let bytes = OPPOFrame(command: 0x8106, sequence: 0xF0, payload: [0x00, 0x01, 0x01, 0x5A]).encoded()
        XCTAssertEqual(parser.append([0x12, 0x34] + bytes.prefix(5)), [])
        XCTAssertEqual(problems, [.skippedBytes(2)])
        XCTAssertEqual(parser.append(Array(bytes.dropFirst(5)) + bytes), [
            OPPOFrame(command: 0x8106, sequence: 0xF0, payload: [0x00, 0x01, 0x01, 0x5A]),
            OPPOFrame(command: 0x8106, sequence: 0xF0, payload: [0x00, 0x01, 0x01, 0x5A])
        ])
    }

    func testParserJoinsSlices() {
        // A message split in three: <slice> 00 <fsn> <data>.
        let message: [UInt8] = [0x06, 0x81, 0x07, 0x05, 0x00, 0x00, 0x02, 0x01, 0x5A, 0x02]
        func slice(_ kind: UInt8, _ fsn: UInt8, _ data: ArraySlice<UInt8>) -> [UInt8] {
            [0xAA] + OPPOFraming.leb128(3 + data.count) + [kind, 0x00, fsn] + data
        }
        let parser = OPPOStreamParser()
        XCTAssertEqual(parser.append(slice(0x01, 0, message[0..<4])), [])
        XCTAssertEqual(parser.append(slice(0x02, 1, message[4..<7])), [])
        XCTAssertEqual(parser.append(slice(0x03, 2, message[7...])),
                       [OPPOFrame(command: 0x8106, sequence: 0x07, payload: [0x00, 0x02, 0x01, 0x5A, 0x02])])
    }

    func testParserDropsOrphanSliceAndBadLength() {
        let parser = OPPOStreamParser()
        var problems: [OPPOStreamParser.Problem] = []
        parser.onProblem = { problems.append($0) }
        XCTAssertEqual(parser.append([0xAA, 0x04, 0x03, 0x00, 0x01, 0x99]), [])
        XCTAssertEqual(parser.append([0xAA, 0x01, 0x00]), [])
        XCTAssertEqual(problems.first, .orphanSlice)
        XCTAssertTrue(problems.contains(.badLength(1)))
    }

    func testUnsolicitedFlagAndTrailingBytesAreIgnored() {
        // T310 pushes with slice byte 08; Buds 4 firmware adds 2 bytes after
        // the payload. PayLen ends the message either way.
        let body: [UInt8] = [0x08, 0x00, 0x04, 0x02, 0xFF, 0x03, 0x00, 0x01, 0x01, 0x5A, 0xAB, 0xCD]
        let frames = OPPOStreamParser().append([0xAA, UInt8(body.count)] + body)
        XCTAssertEqual(frames, [OPPOFrame(command: 0x0204, sequence: 0xFF, payload: [0x01, 0x01, 0x5A])])
    }

    func testDeclaredPayloadLongerThanFrameIsCut() {
        let frames = OPPOStreamParser().append([0xAA, 0x08, 0x00, 0x00, 0x06, 0x81, 0x01, 0x09, 0x00, 0x00])
        XCTAssertEqual(frames, [OPPOFrame(command: 0x8106, sequence: 0x01, payload: [0x00])])
    }
}

final class OPPOCommandTests: XCTestCase {

    func testQueryPayloads() {
        XCTAssertTrue(OPPORequest.handshake() == (0x0100, []))
        XCTAssertTrue(OPPORequest.productID() == (0x0103, []))
        XCTAssertTrue(OPPORequest.firmware() == (0x0105, []))
        XCTAssertTrue(OPPORequest.battery() == (0x0106, []))
        XCTAssertTrue(OPPORequest.wearing() == (0x0109, []))
        XCTAssertTrue(OPPORequest.noiseControlMode() == (0x010C, [0x01, 0x01]))
        XCTAssertTrue(OPPORequest.equalizer() == (0x010F, []))
        XCTAssertTrue(OPPORequest.offeredEvents() == (0x0200, []))
    }

    func testNoiseControlSetPayloads() {
        // Buds 4 SET table: Off 01 01 01, ANC 01 01 02, Transparency 01 01 04,
        // Deep 01 01 10, Smart 01 01 80, Adaptive (bit 11) 01 01 00 08.
        XCTAssertTrue(OPPORequest.setNoiseControl(bit: 0) == (0x0404, [0x01, 0x01, 0x01]))
        XCTAssertTrue(OPPORequest.setNoiseControl(bit: 1) == (0x0404, [0x01, 0x01, 0x02]))
        XCTAssertTrue(OPPORequest.setNoiseControl(bit: 2) == (0x0404, [0x01, 0x01, 0x04]))
        XCTAssertTrue(OPPORequest.setNoiseControl(bit: 4) == (0x0404, [0x01, 0x01, 0x10]))
        XCTAssertTrue(OPPORequest.setNoiseControl(bit: 7) == (0x0404, [0x01, 0x01, 0x80]))
        XCTAssertTrue(OPPORequest.setNoiseControl(bit: 11) == (0x0404, [0x01, 0x01, 0x00, 0x08]))
        XCTAssertTrue(OPPORequest.setNoiseControl(bit: 8) == (0x0404, [0x01, 0x01, 0x00, 0x01]))
    }

    func testEqualizerSetPayload() {
        XCTAssertTrue(OPPORequest.setEqualizerPreset(2) == (0x0406, [0x02]))
    }

    func testSubscriptionPayloadPutsCountFirst() {
        XCTAssertTrue(OPPORequest.subscribe([0x01, 0x02, 0x03]) == (0x0205, [0x03, 0x01, 0x02, 0x03]))
        XCTAssertTrue(OPPORequest.subscribeOne(0x02) == (0x0201, [0x02]))
    }

    func testEventCodesFollowBitmapAndOfferedList() {
        let budsFour = OPPOCommandBitmap(bytes: [0xFF, 0x77, 0x5A, 0xEA, 0x67, 0x0E, 0x20, 0x07])
        XCTAssertEqual(OPPORequest.eventCodes(bitmap: budsFour, offered: [0x01, 0x02, 0x03, 0x04, 0x08, 0x0B, 0xF1]),
                       [0x01, 0x02, 0x03, 0x04, 0x08])  // bit 26 (0x0412) is off on Buds 4
        // Nord Buds 3 Pro offers only wear and battery.
        XCTAssertEqual(OPPORequest.eventCodes(bitmap: budsFour, offered: [0x02, 0x01]), [0x01, 0x02])
        XCTAssertEqual(OPPORequest.eventCodes(bitmap: nil, offered: nil), [0x01, 0x02, 0x03])
    }

    func testBitmapBits() {
        // Buds 4 capture: 00 FF 77 5A EA 67 0E 20 07.
        let map = OPPOCommandBitmap(reply: [0x00, 0xFF, 0x77, 0x5A, 0xEA, 0x67, 0x0E, 0x20, 0x07])!
        XCTAssertTrue(map.allows(OPPOCommand.battery))
        XCTAssertTrue(map.allows(OPPOCommand.noiseControlSet))
        XCTAssertTrue(map.allows(OPPOCommand.equalizerSet))
        XCTAssertTrue(map.allows(OPPOCommand.subscribe))
        XCTAssertFalse(map.allows(0x0412))
        // Enco Buds2: 4-byte bitmap 00 9B 2C 50 80 — bit 22 (0x0205) is set, bit 8 (ANC) is not.
        let encoBuds2 = OPPOCommandBitmap(reply: [0x00, 0x9B, 0x2C, 0x50, 0x80])!
        XCTAssertFalse(encoBuds2.allows(OPPOCommand.noiseControlQuery))
        XCTAssertTrue(encoBuds2.allows(OPPOCommand.subscribe))
        // realme Buds Air Pro: 00 FF FF — no 0x0205, subscribe one by one.
        XCTAssertFalse(OPPOCommandBitmap(reply: [0x00, 0xFF, 0xFF])!.allows(OPPOCommand.subscribe))
        XCTAssertTrue(OPPOCommandBitmap(bytes: []).allows(OPPOCommand.productID), "always enabled")
        XCTAssertNil(OPPOCommandBitmap(reply: [0x01, 0xFF]))
    }

    func testProductID() {
        XCTAssertEqual(OPPOReply.productID([0x00, 0x14, 0x54, 0x06]), "065414")
        // realme Buds T200 add 3 changing bytes.
        XCTAssertEqual(OPPOReply.productID([0x00, 0x52, 0x54, 0x06, 0x20, 0x45, 0x04]), "065452")
        XCTAssertEqual(OPPOReply.productID([0x00, 0x06, 0x00, 0x20]), "200006")
        XCTAssertEqual(OPPOReply.productID([0x00, 0x01, 0x01, 0x10]), "060414", "colour variant folds")
        XCTAssertNil(OPPOReply.productID([0x01, 0x14, 0x54, 0x06]))
    }

    func testBatteryReplyAndPush() {
        // "03 01 64 02 64 03 50"
        let reply = OPPOReply.batteryReply([0x00, 0x03, 0x01, 0x64, 0x02, 0x64, 0x03, 0x50])!
        XCTAssertEqual(reply.map { $0.part }, [1, 2, 3])
        XCTAssertEqual(reply.map { $0.battery }, [HeadsetBattery(level: 100), HeadsetBattery(level: 100), HeadsetBattery(level: 80)])
        // Charging bit, and level 0 = not known (left out).
        let push = OPPOReply.batteries([0x02, 0x01, 0xD5, 0x03, 0x00])!
        XCTAssertEqual(push.count, 1)
        XCTAssertEqual(push[0].battery, HeadsetBattery(level: 85, isCharging: true))
        XCTAssertNil(OPPOReply.batteries([0x00]))
        XCTAssertNil(OPPOReply.batteries([0x03, 0x01, 0x64]), "list runs past the end")
    }

    func testWearingWithAndWithoutStatusByte() {
        let reply = OPPOReply.wearing([0x00, 0x03, 0x01, 0x07, 0x02, 0x05, 0x03, 0x04])!
        XCTAssertEqual(reply.map { $0.inEar }, [true, false, false])
        // Fall-detection push from a Buds 4 capture: 03 01 0F 02 00 03 04.
        let push = OPPOReply.wearing([0x03, 0x01, 0x0F, 0x02, 0x00, 0x03, 0x04])!
        XCTAssertEqual(push.map { $0.inEar }, [true, false, false])
        XCTAssertNil(OPPOReply.wearing([0x01, 0x07, 0x05]), "part 7 is not a part")
    }

    func testNoiseControlReplyForms() {
        XCTAssertEqual(OPPOReply.noiseControlMask(reply: [0x00, 0x01, 0x01, 0x00, 0x08]), 0x0800)
        XCTAssertEqual(OPPOReply.noiseControlMask(reply: [0x00, 0x01, 0x01, 0x02]), 0x02)
        // Hold-cycle push 03 02 01 <mask> is not a mode.
        XCTAssertNil(OPPOReply.noiseControlMask(push: [0x02, 0x01, 0x07, 0x08]))
        XCTAssertEqual(OPPOReply.automaticLevelMask(push: [0x04, 0x01, 0x20, 0x00]), 0x20)
    }

    func testFirmwareVersion() {
        // Buds 4: 00 04 + "1,2,138,2,2,138,3,1,01,3,2,105" → 138.138.105
        XCTAssertEqual(OPPOReply.firmwareVersion([0x00, 0x04] + Array("1,2,138,2,2,138,3,1,01,3,2,105".utf8)), "138.138.105")
        XCTAssertEqual(OPPOReply.firmwareVersion([0x00, 0x02] + Array("1,2,1.1.0.61,2,2,1.1.0.61".utf8) + [0x00]), "1.1.0.61")
        XCTAssertEqual(OPPOReply.firmwareVersion([0x00, 0x01] + Array("odd".utf8)), "odd")
    }

    func testEqualizerAndOfferedEvents() {
        XCTAssertEqual(OPPOReply.equalizerPreset([0x00, 0x02]), 2)
        XCTAssertEqual(OPPOReply.offeredEvents([0x00, 0x09, 0x01, 0x02, 0x03, 0x04, 0x08, 0x0B, 0xF1, 0xF2, 0xF3]),
                       [0x01, 0x02, 0x03, 0x04, 0x08, 0x0B, 0xF1, 0xF2, 0xF3])
    }

    func testAnswersToTheBudsRequests() {
        let now = Date(timeIntervalSince1970: 0x6789ABCD)
        let time = OPPOAnswer.answer(to: OPPOFrame(command: 0x0500, sequence: 0x10, payload: [0, 0, 0, 0]), now: now)
        XCTAssertEqual(time, OPPOFrame(command: 0x8500, sequence: 0x10, payload: [0x00, 0xCD, 0xAB, 0x89, 0x67]))
        XCTAssertEqual(OPPOAnswer.answer(to: OPPOFrame(command: 0x050C, sequence: 3), now: now)?.payload, [0x00, 0x01, 0x00])
        XCTAssertEqual(OPPOAnswer.answer(to: OPPOFrame(command: 0x051C, sequence: 3), now: now)?.payload, [0x00, 0x00, 0x00])
        XCTAssertEqual(OPPOAnswer.answer(to: OPPOFrame(command: 0x051D, sequence: 3), now: now)?.payload, [0x01])
        XCTAssertEqual(OPPOAnswer.answer(to: OPPOFrame(command: 0x0204, sequence: 0xFF, payload: [0xF2, 0x00]), now: now),
                       OPPOFrame(command: 0x8204, sequence: 0xFF, payload: [0x00, 0xF2]))
        XCTAssertNil(OPPOAnswer.answer(to: OPPOFrame(command: 0x0204, sequence: 0xFF, payload: [0x01]), now: now))
        XCTAssertNil(OPPOAnswer.answer(to: OPPOFrame(command: 0x0504, sequence: 0xFF, payload: [0x01]), now: now))
    }

    func testServiceCandidates() {
        let vendor = "0000079a-d102-11e1-9b23-00025b00a5a5"
        XCTAssertEqual(OPPOProtocol.serviceCandidates(listed: [vendor, OPPOProtocol.serialPortServiceUUID]),
                       ["0000079A-D102-11E1-9B23-00025B00A5A5"])
        XCTAssertEqual(OPPOProtocol.serviceCandidates(listed: [OPPOProtocol.serialPortServiceUUID]),
                       [OPPOProtocol.serialPortServiceUUID])
        XCTAssertEqual(OPPOProtocol.serviceCandidates(listed: []), OPPOProtocol.vendorServiceUUIDs)
        XCTAssertEqual(OPPOProtocol.serviceCandidates(listed: ["0000110B-0000-1000-8000-00805F9B34FB"]), [])
    }
}

final class OPPOModelTests: XCTestCase {

    func testBudsFourReportTableDiffersFromSetTable() {
        let model = OPPOModelCatalog.model(name: nil, productID: "065414")!
        XCTAssertEqual(model.noiseOption(forReport: 0x0008)?.selection, .off)
        XCTAssertEqual(model.noiseOption(forReport: 0x0001)?.selection, .off)
        XCTAssertEqual(model.noiseOption(forReport: 0x0100)?.selection, .transparency)
        XCTAssertEqual(model.noiseOption(forReport: 0x0200)?.selection, .transparency)
        XCTAssertEqual(model.noiseOption(forReport: 0x0010)?.selection, HeadsetNoiseSelection(.noiseCancelling, level: .deep))
        XCTAssertEqual(model.noiseOption(forReport: 0x0080)?.selection, HeadsetNoiseSelection(.noiseCancelling, level: .automatic))
        XCTAssertEqual(model.noiseOption(forReport: 0x0800)?.selection, HeadsetNoiseSelection(.adaptive))
        XCTAssertEqual(model.noiseOption(for: .transparency)?.setBit, 2)
        XCTAssertEqual(model.noiseOption(for: HeadsetNoiseSelection(.adaptive))?.setBit, 11)
        XCTAssertNil(model.noiseOption(forReport: 0x1000))
    }

    func testRealmeTableUsesTheSameBitsBothWays() {
        let model = OPPOModelCatalog.model(name: "realme Buds Air7 Pro", productID: nil)!
        XCTAssertEqual(model.noiseOption(for: .off)?.setBit, 0)
        XCTAssertEqual(model.noiseOption(for: .transparency)?.setBit, 1)
        XCTAssertEqual(model.noiseOption(for: HeadsetNoiseSelection(.noiseCancelling, level: .light))?.setBit, 2)
        XCTAssertEqual(model.noiseOption(for: HeadsetNoiseSelection(.noiseCancelling, level: .medium))?.setBit, 4)
        XCTAssertEqual(model.noiseOption(for: HeadsetNoiseSelection(.noiseCancelling, level: .automatic))?.setBit, 5)
        // Plain ANC and Deep share 0x08: the report reads as the level.
        XCTAssertEqual(model.noiseOption(forReport: 0x08)?.selection, HeadsetNoiseSelection(.noiseCancelling, level: .deep))
        XCTAssertEqual(model.noiseOption(forReport: 0x02)?.selection, .transparency)
    }

    // MARK: Feature switches (low latency) [QuickBuds §10, §16]

    func testFeaturePayloads() {
        XCTAssertTrue(OPPORequest.features([0x05, 0x06]) == (0x010D, [0x02, 0x05, 0x06]))
        XCTAssertTrue(OPPORequest.setFeature(0x06, on: true) == (0x0403, [0x06, 0x01]))
        XCTAssertTrue(OPPORequest.setFeature(0x06, on: false) == (0x0403, [0x06, 0x00]))
    }

    /// QuickBuds' `RowRules.gameModeId`: the model's `gameId`, else `28` when
    /// the bitmap has `0x0423` (bit 49), else `06`. [§16]
    func testLowLatencySwitchIDFollowsTheBitmap() {
        let buds4 = OPPOModelCatalog.model(name: nil, productID: "065414")
        XCTAssertEqual(OPPOFeature.lowLatencyID(model: buds4, bitmap: nil), 0x06)
        // Buds 4's captured bitmap has no 0x0423.
        let buds4Bitmap = OPPOCommandBitmap(bytes: [0xFF, 0x77, 0x5A, 0xEA, 0x67, 0x0E, 0x20, 0x07])
        XCTAssertFalse(buds4Bitmap.allows(OPPOCommand.gameSound))
        XCTAssertEqual(OPPOFeature.lowLatencyID(model: buds4, bitmap: buds4Bitmap), 0x06)
        var bit49 = [UInt8](repeating: 0, count: 7)
        bit49[6] = 0x02
        XCTAssertTrue(OPPOCommandBitmap(bytes: bit49).allows(0x0423))
        XCTAssertEqual(OPPOFeature.lowLatencyID(model: buds4, bitmap: OPPOCommandBitmap(bytes: bit49)), 0x28)
        var proven = buds4!
        proven.lowLatencyFeatureID = 0x06
        XCTAssertEqual(OPPOFeature.lowLatencyID(model: proven, bitmap: OPPOCommandBitmap(bytes: bit49)), 0x06,
                       "a captured gameId wins")
    }

    func testFeatureReplyAndReportDecoders() {
        let reply = OPPOReply.features(reply: [0x00, 0x02, 0x05, 0x00, 0x06, 0x01])
        XCTAssertEqual(reply?.map { $0.id }, [0x05, 0x06])
        XCTAssertEqual(reply?.map { $0.value }, [0x00, 0x01])
        XCTAssertEqual(OPPOReply.features(reply: [0x00, 0x00])?.count, 0, "no ids: no switches")
        XCTAssertNil(OPPOReply.features(reply: [0x01, 0x01, 0x06, 0x01]), "status byte must be 00")
        XCTAssertNil(OPPOReply.features(reply: [0x00, 0x02, 0x06, 0x01]), "too short for its count")
        // 0x0503 report: count first, one extra byte after the last pair is allowed.
        let report = OPPOReply.features(list: [0x01, 0x06, 0x01, 0xAA])
        XCTAssertEqual(report?.first?.id, 0x06)
        XCTAssertEqual(report?.first?.value, 0x01)
        XCTAssertNil(OPPOReply.features(list: []))
    }

    func testGameModePush() {
        XCTAssertEqual(OPPOReply.gameMode(push: [0x01], productID: "062812"), true)
        XCTAssertEqual(OPPOReply.gameMode(push: [0x00], productID: nil), false)
        XCTAssertEqual(OPPOReply.gameMode(push: [0x00, 0x00, 0x01], productID: "062810"), true, "state in byte 3")
        XCTAssertNil(OPPOReply.gameMode(push: [0x01], productID: "063410"))
        XCTAssertNil(OPPOReply.gameMode(push: [], productID: "062812"))
    }

    func testFeatureSetIsGatedByBitmapBitSeven() {
        XCTAssertTrue(OPPOCommandBitmap(bytes: [0x80]).allows(OPPOCommand.featureSet))
        XCTAssertFalse(OPPOCommandBitmap(bytes: [0x7F]).allows(OPPOCommand.featureSet))
        XCTAssertTrue(OPPOCommandBitmap(bytes: []).allows(OPPOCommand.featureQuery), "0x010D is always enabled")
    }

    func testReadableDiagnostics() {
        XCTAssertEqual(OPPODescribe.bitmap(OPPOCommandBitmap(bytes: [0x93, 0x04])),
                       "command bitmap 93 04; bits set: 0 0105 firmware, 1 0106 battery, 4 0109 wearing, "
                       + "7 0403 feature switches, 10 010F/0406 EQ")
        XCTAssertEqual(OPPODescribe.bitmap(OPPOCommandBitmap(bytes: [0x00])), "command bitmap 00; bits set: none")
        XCTAssertEqual(OPPODescribe.events([0x01, 0x05, 0xF3]), "offered events: 01 battery, 05 game mode, F3")
        XCTAssertEqual(OPPODescribe.features([(0x05, 0x00), (0x06, 0x01), (0x99, 0x02)]),
                       "feature switches: 05=00 (unknown), 06=01 (low latency), 99=02")
    }

    // MARK: realme models [QuickBuds models.json]

    func testRealmeBudsT110() {
        let model = OPPOModelCatalog.model(name: nil, productID: "062812")!
        XCTAssertEqual(model.name, "realme Buds T110")
        XCTAssertTrue(model.hasLowLatency, "owners confirmed game mode")
        XCTAssertTrue(model.noiseOptions.isEmpty, "no ANC")
        XCTAssertTrue(model.equalizerPresets.isEmpty, "preset ids unknown: needs a capture")
    }

    func testRealmeNoiseLayoutsFromQuickBuds() {
        func selections(_ id: String) -> [HeadsetNoiseSelection] {
            OPPOModelCatalog.model(name: nil, productID: id)!.noiseOptions.map { $0.selection }
        }
        let full: [HeadsetNoiseSelection] = [.noiseCancelling, .init(.noiseCancelling, level: .light),
                                             .init(.noiseCancelling, level: .medium), .init(.noiseCancelling, level: .deep),
                                             .init(.noiseCancelling, level: .automatic), .transparency, .off]
        let noSmart = full.filter { $0.level != .automatic }
        let single: [HeadsetNoiseSelection] = [.noiseCancelling, .transparency, .off]
        for id in ["064C12", "061C12", "066452", "067452", "067852", "062012", "063412", "063012", "064812",
                   "066812", "066C12", "063812", "051412", "052052"] {
            XCTAssertEqual(selections(id), full, id)
        }
        for id in ["063C12", "064012"] { XCTAssertEqual(selections(id), noSmart, id) }
        for id in ["062412", "065452", "065852", "067052", "050812", "200006"] { XCTAssertEqual(selections(id), single, id) }
        for id in ["065052", "050C12", "051812", "051C52", "061012", "065C12", "066012", "062812", "060020",
                   "061412", "060C12"] {
            XCTAssertEqual(selections(id), [], id)
        }
        // Air6: Off 0, Transparency 1, Light 2, Deep and plain ANC 3, Medium 4, Smart 5.
        let air6 = OPPOModelCatalog.model(name: nil, productID: "063412")!
        XCTAssertEqual(air6.noiseOption(for: .off)?.setBit, 0)
        XCTAssertEqual(air6.noiseOption(for: .transparency)?.setBit, 1)
        XCTAssertEqual(air6.noiseOption(for: .init(.noiseCancelling, level: .light))?.setBit, 2)
        XCTAssertEqual(air6.noiseOption(for: .init(.noiseCancelling, level: .deep))?.setBit, 3)
        XCTAssertEqual(air6.noiseOption(for: .init(.noiseCancelling, level: .medium))?.setBit, 4)
        XCTAssertEqual(air6.noiseOption(for: .init(.noiseCancelling, level: .automatic))?.setBit, 5)
    }

    func testRealmeEQAndLowLatencyFromQuickBuds() {
        let realmeLink = ["Nature Balance", "Bass Boost", "Clear Vocals", "Clear Bass"]
        let withEQ = ["064C12", "061C12", "063C12", "062412", "065452", "065852", "065052", "067052", "066452",
                      "067452", "067852", "062012", "063412", "063012", "064812", "066812", "066C12", "063812",
                      "064012", "050812", "050C12", "051412", "051812", "051C52", "052052", "061012", "065C12", "066012"]
        for id in withEQ {
            let model = OPPOModelCatalog.model(name: nil, productID: id)!
            XCTAssertEqual(model.equalizerPresets.map { $0.id }, [0, 1, 2, 3], id)
            XCTAssertEqual(model.equalizerPresets.map { $0.name }, realmeLink, id)
        }
        for id in ["062812", "060020", "061412", "200006", "060C12"] {
            XCTAssertTrue(OPPOModelCatalog.model(name: nil, productID: id)!.equalizerPresets.isEmpty, id)
        }
        let lowLatency = ["064C12", "063C12", "062412", "065452", "065852", "065052", "067052", "066452", "062012",
                          "063412", "063012", "064812", "066812", "066C12", "050812", "051412", "062812", "060020", "061412",
                          // OnePlus / OPPO with `confirmed: game` (1.4.0): Buds 4, Nord Buds 3 Pro, Buds Z2, Enco Buds2.
                          "065414", "064414", "061014", "064810"]
        for model in OPPOModelCatalog.models {
            XCTAssertEqual(model.hasLowLatency, lowLatency.contains(model.productID), model.name)
        }
    }

    func testProductIDsAreUnique() {
        let ids = OPPOModelCatalog.models.map { $0.productID }
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(OPPOModelCatalog.model(name: "realme Buds T100", productID: "061412")?.productID, "061412")
    }

    func testNameMatchBeatsProductID() {
        // OPPO Enco Buds2 report the realme Buds Q2s id.
        XCTAssertEqual(OPPOModelCatalog.model(name: "OPPO Enco Buds2", productID: "060C12")?.name, "OPPO Enco Buds2")
        XCTAssertEqual(OPPOModelCatalog.model(name: "My buds", productID: "060C12")?.name, "realme Buds Q2s")
        XCTAssertNil(OPPOModelCatalog.model(name: "My buds", productID: "ABCDEF"))
    }

    func testStateHelpers() {
        let state = HeadsetNoiseControlState(options: OPPOModelCatalog.model(name: nil, productID: "065414")!
            .noiseOptions.map { $0.selection }, current: nil)
        XCTAssertEqual(state.modes, [.noiseCancelling, .adaptive, .transparency, .off])
        XCTAssertEqual(state.noiseCancellingLevels, [.light, .medium, .deep, .automatic])
        var batteries = HeadsetBatteries()
        XCTAssertTrue(batteries.isEmpty)
        batteries.left = HeadsetBattery(level: 70)
        batteries.right = HeadsetBattery(level: 40)
        XCTAssertEqual(batteries.lowestBud?.level, 40)
        XCTAssertEqual(HeadsetBattery(level: 140).level, 100)
    }
}

final class HeadsetBrandDetectorTests: XCTestCase {

    func testServiceUUIDsWin() {
        let sony = HeadsetDeviceInfo(name: "OnePlus Buds 4", serviceUUIDs: ["956c7b26-d49a-4ba8-b03f-b17d393cb6e2"])
        XCTAssertEqual(HeadsetBrandDetector.detect(sony),
                       .init(brand: .sony, evidence: .serviceUUID("956C7B26-D49A-4BA8-B03F-B17D393CB6E2")))
        let oppo = HeadsetDeviceInfo(name: "Kitchen", serviceUUIDs: ["0000079A-D102-11E1-9B23-00025B00A5A5"])
        XCTAssertEqual(HeadsetBrandDetector.detect(oppo)?.brand, .oppoFamily)
    }

    func testPlainSPPIsNotEvidence() {
        let device = HeadsetDeviceInfo(name: "Speaker", serviceUUIDs: [OPPOProtocol.serialPortServiceUUID])
        XCTAssertNil(HeadsetBrandDetector.detect(device))
    }

    func testBLECompanyAndNameFallbacks() {
        XCTAssertEqual(HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: "x", bleCompanyIdentifiers: [0x072F]))?.evidence,
                       .bleCompanyIdentifier(0x072F))
        XCTAssertEqual(HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: "realme Buds T310"))?.brand, .oppoFamily)
        XCTAssertEqual(HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: "WF-1000XM5"))?.brand, .sony)
        XCTAssertEqual(HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: "Galaxy Buds2 Pro"))?.brand, .samsung)
    }
}
