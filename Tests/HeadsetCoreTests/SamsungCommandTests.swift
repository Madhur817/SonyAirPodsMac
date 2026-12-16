//
//  SamsungCommandTests.swift
//  HeadsetCoreTests
//
//  The Galaxy Buds wire format: CRC, both framings, the stream parser, every
//  request payload, the status decoders against frames captured from real
//  buds, the model table and brand detection. Expected frames were computed
//  with an independent CRC-16/XMODEM implementation; two come from the
//  sources (GalaxyBudsClient's CRC example, QuickBuds' Find frame).
//

import XCTest
@testable import HeadsetCore

final class SamsungCommandTests: XCTestCase {

    private let bytes = SamsungCaptures.bytes

    // MARK: CRC

    func testCRCCheckValue() {
        XCTAssertEqual(SamsungCRC.xmodem(Array("123456789".utf8)), 0x31C3)
        XCTAssertEqual(SamsungCRC.xmodem([UInt8]()), 0)
    }

    func testCRCMatchesGalaxyBudsClientExample() {
        // Crc16.cs: id 0x61, the payload, then CRC 0F F3 (low byte first).
        let body = bytes("61 02 00 4b 5f 01 00 00 00 01 05 00 02 00 13")
        XCTAssertEqual(SamsungCRC.xmodem(body), 0xF30F)
    }

    // MARK: Framing

    func testEncodeMatchesQuickBudsFindFrame() {
        XCTAssertEqual(SamsungFrame(id: 0xA0).encoded(), bytes("fd 03 00 a0 ea b5 dd"))
    }

    func testEncodeLegacyFraming() {
        let frame = SamsungFrame(id: 0xA0).encoded(.legacy)
        XCTAssertEqual(frame, bytes("fe 00 03 a0 ea b5 ee"))
        let parser = SamsungStreamParser(framing: .legacy)
        XCTAssertEqual(parser.append(frame), [SamsungFrame(id: 0xA0)])
    }

    func testEncodeKeepsFlagsAboveTheSize() {
        let frame = SamsungFrame(id: 0x61, payload: [0x0D], flags: 0x1000).encoded()
        XCTAssertEqual(Array(frame.prefix(3)), [0xFD, 0x04, 0x10])
        XCTAssertEqual(SamsungStreamParser().append(frame).first?.flags, 0x1000)
    }

    func testEveryCaptureParsesWithItsSize() {
        let captures = [SamsungCaptures.budsPlusRev13, SamsungCaptures.budsLiveRev9, SamsungCaptures.budsProRev10,
                        SamsungCaptures.buds2Rev10, SamsungCaptures.buds2ProRev13, SamsungCaptures.budsFeRev2,
                        SamsungCaptures.buds4ProRev4]
        for capture in captures {
            let frames = SamsungStreamParser().append(capture)
            XCTAssertEqual(frames.count, 1)
            XCTAssertEqual(frames.first?.id, SamsungMessage.extendedStatus)
            XCTAssertEqual(frames.first?.payload, SamsungCaptures.payload(capture))
            // Re-encoding gives the captured bytes back (flags included).
            XCTAssertEqual(frames.first?.encoded(), capture)
        }
    }

    func testLegacyCaptureParses() {
        let frames = SamsungStreamParser(framing: .legacy).append(SamsungCaptures.budsRev3)
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first?.id, 0x61)
        XCTAssertEqual(frames.first?.flags, 1)  // type 1: from the buds
        XCTAssertEqual(frames.first?.payload.count, 15)
        XCTAssertEqual(frames.first?.encoded(.legacy), SamsungCaptures.budsRev3)
        // The standard parser doesn't take it.
        XCTAssertTrue(SamsungStreamParser().append(SamsungCaptures.budsRev3).isEmpty)
    }

    // MARK: Stream parser

    func testParserHandlesPartialReads() {
        let parser = SamsungStreamParser()
        var frames: [SamsungFrame] = []
        for byte in SamsungCaptures.buds2ProRev13 { frames += parser.append([byte]) }
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first?.payload.count, 46)
    }

    func testParserHandlesJoinedFramesAndGarbage() {
        var problems: [SamsungStreamParser.Problem] = []
        let parser = SamsungStreamParser()
        parser.onProblem = { problems.append($0) }
        let ack = SamsungFrame(id: 0x42, payload: [0x78, 0x01]).encoded()
        let frames = parser.append([0x00, 0x13, 0x37] + ack + SamsungCaptures.budsLiveRev9 + [0x00, 0x00])
        XCTAssertEqual(frames.map { $0.id }, [0x42, 0x61])
        XCTAssertEqual(problems, [.skippedBytes(3), .skippedBytes(2)])
    }

    func testParserDropsBadCRCAndResyncs() {
        var problems: [SamsungStreamParser.Problem] = []
        let parser = SamsungStreamParser()
        parser.onProblem = { problems.append($0) }
        var corrupt = SamsungFrame(id: 0x77, payload: [0x02]).encoded()
        corrupt[4] = 0x01  // payload changed, CRC not
        let good = SamsungFrame(id: 0x77, payload: [0x01]).encoded()
        XCTAssertEqual(parser.append(corrupt + good), [SamsungFrame(id: 0x77, payload: [0x01])])
        XCTAssertEqual(problems.first, .badCRC(id: 0x77))
    }

    func testParserDropsBadEndByte() {
        var problems: [SamsungStreamParser.Problem] = []
        let parser = SamsungStreamParser()
        parser.onProblem = { problems.append($0) }
        var broken = SamsungFrame(id: 0x91, payload: [0x01]).encoded()
        broken[broken.count - 1] = 0xEE
        let good = SamsungFrame(id: 0x91, payload: [0x00]).encoded()
        XCTAssertEqual(parser.append(broken + good), [SamsungFrame(id: 0x91, payload: [0x00])])
        XCTAssertEqual(problems.first, .badEnd(id: 0x91))
    }

    func testParserRejectsImpossibleSize() {
        var problems: [SamsungStreamParser.Problem] = []
        let parser = SamsungStreamParser()
        parser.onProblem = { problems.append($0) }
        let good = SamsungFrame(id: 0x81, payload: [0x01]).encoded()
        XCTAssertEqual(parser.append([0xFD, 0x02, 0x00] + good), [SamsungFrame(id: 0x81, payload: [0x01])])
        XCTAssertEqual(problems.first, .badSize(2))
    }

    func testParserWaitsForTheWholeFrame() {
        let parser = SamsungStreamParser()
        let frame = SamsungCaptures.budsProRev10
        XCTAssertTrue(parser.append(Array(frame.prefix(2))).isEmpty)
        XCTAssertTrue(parser.append(Array(frame[2..<20])).isEmpty)
        XCTAssertEqual(parser.append(Array(frame[20...])).count, 1)
    }

    func testParserFindsAFrameAfterAStartByteInGarbage() {
        // A stray FD whose "size" runs into the real frame: the end byte or
        // CRC fails, and the parser resyncs to the real start.
        let parser = SamsungStreamParser()
        let good = SamsungFrame(id: 0x77, payload: [0x02]).encoded()
        XCTAssertEqual(parser.append([0xFD, 0x05, 0x00] + good), [SamsungFrame(id: 0x77, payload: [0x02])])
    }

    func testParserDropsFragments() {
        var problems: [SamsungStreamParser.Problem] = []
        let parser = SamsungStreamParser()
        parser.onProblem = { problems.append($0) }
        let fragment = SamsungFrame(id: 0xBD, payload: [1, 2, 3], flags: 0x2000).encoded()
        let good = SamsungFrame(id: 0x91, payload: [0x01]).encoded()
        XCTAssertEqual(parser.append(fragment + good), [SamsungFrame(id: 0x91, payload: [0x01])])
        XCTAssertEqual(problems, [.droppedFragment(id: 0xBD)])
    }

    func testParserReset() {
        let parser = SamsungStreamParser()
        _ = parser.append(Array(SamsungCaptures.budsProRev10.prefix(10)))
        parser.reset()
        XCTAssertEqual(parser.append(SamsungCaptures.budsLiveRev9).count, 1)
    }

    // MARK: Requests

    private func frame(_ message: (UInt8, [UInt8])) -> [UInt8] {
        SamsungFrame(id: message.0, payload: message.1).encoded()
    }

    func testStatusRequest() {
        XCTAssertEqual(frame(SamsungRequest.extendedStatus()), bytes("fd 03 00 61 87 7c dd"))
    }

    func testManagerInfo() {
        XCTAssertEqual(frame(SamsungRequest.managerInfo()), bytes("fd 06 00 88 01 01 22 da 58 dd"))
    }

    func testNoiseControlsPayloads() {
        XCTAssertEqual(frame(SamsungRequest.setNoiseControls(SamsungNoiseValue.noiseReduction)),
                       bytes("fd 04 00 78 01 d1 91 dd"))
        XCTAssertEqual(frame(SamsungRequest.setNoiseControls(SamsungNoiseValue.adaptive)),
                       bytes("fd 04 00 78 03 93 b1 dd"))
        XCTAssertEqual(SamsungRequest.setNoiseControls(SamsungNoiseValue.off).1, [0x00])
        XCTAssertEqual(SamsungRequest.setNoiseControls(SamsungNoiseValue.ambientSound).1, [0x02])
    }

    func testNoiseReductionLevelPayload() {
        XCTAssertEqual(frame(SamsungRequest.setNoiseReductionLevel(SamsungNoiseLevelValue.high)),
                       bytes("fd 04 00 83 01 ea 5e dd"))
        XCTAssertEqual(SamsungRequest.setNoiseReductionLevel(SamsungNoiseLevelValue.low).1, [0x00])
    }

    func testAmbientAndNoiseReductionTogglePayloads() {
        XCTAssertEqual(frame(SamsungRequest.setAmbientMode(true)), bytes("fd 04 00 80 01 b9 0b dd"))
        XCTAssertEqual(SamsungRequest.setAmbientMode(false).1, [0x00])
        XCTAssertEqual(frame(SamsungRequest.setNoiseReduction(false)), bytes("fd 04 00 98 00 42 91 dd"))
        XCTAssertEqual(SamsungRequest.setNoiseReduction(true).1, [0x01])
    }

    func testEqualizerPayload() {
        XCTAssertEqual(frame(SamsungRequest.setEqualizer(4)), bytes("fd 04 00 86 04 ba f1 dd"))
    }

    func testTouchLockPayload() {
        XCTAssertEqual(frame(SamsungRequest.lockTouchpad(true)), bytes("fd 04 00 90 01 ca 08 dd"))
        XCTAssertEqual(SamsungRequest.lockTouchpad(false).1, [0x00])
    }

    func testConfirmingPushes() {
        XCTAssertEqual(SamsungRequest.confirmingPush(for: 0x78), 0x77)
        XCTAssertEqual(SamsungRequest.confirmingPush(for: 0x80), 0x81)
        XCTAssertEqual(SamsungRequest.confirmingPush(for: 0x98), 0x9B)
        XCTAssertEqual(SamsungRequest.confirmingPush(for: 0x90), 0x91)
        XCTAssertNil(SamsungRequest.confirmingPush(for: 0x86))
    }

    // MARK: Decoders against the captures (values from GalaxyBudsClient's tests)

    private func status(_ capture: [UInt8], _ code: String) -> SamsungStatus? {
        let model = SamsungModelCatalog.models.first { $0.code == code }
        XCTAssertNotNil(model, code)
        return SamsungReply.extendedStatus(SamsungCaptures.payload(capture), layout: model?.layout)
    }

    func testBudsPlusStatus() throws {
        let s = try XCTUnwrap(status(SamsungCaptures.budsPlusRev13, "SM-R175"))
        XCTAssertEqual(s.revision, 13)
        XCTAssertEqual([s.leftRaw, s.rightRaw, s.caseRaw], [87, 84, 101])
        XCTAssertNil(SamsungStatus.battery(s.caseRaw))  // 101: not known
        XCTAssertEqual([s.leftPlacement, s.rightPlacement], [SamsungPlacement.wearing, SamsungPlacement.wearing])
        XCTAssertEqual(s.ambientOn, false)
        XCTAssertEqual(s.equalizer, 3)
        XCTAssertEqual(s.touchLocked, false)
        XCTAssertNil(s.noiseMode)
        XCTAssertNil(s.charging)
    }

    func testBudsLiveStatus() throws {
        let s = try XCTUnwrap(status(SamsungCaptures.budsLiveRev9, "SM-R180"))
        XCTAssertEqual([s.leftRaw, s.rightRaw, s.caseRaw], [15, 97, 100])
        XCTAssertEqual(s.noiseReductionOn, true)
        XCTAssertEqual(s.equalizer, 0)
        XCTAssertEqual(s.touchLocked, false)
        XCTAssertNil(s.noiseMode)
        XCTAssertNil(s.ambientOn)
    }

    func testBudsProStatus() throws {
        let s = try XCTUnwrap(status(SamsungCaptures.budsProRev10, "SM-R190"))
        XCTAssertEqual([s.leftRaw, s.rightRaw, s.caseRaw], [89, 94, 100])
        XCTAssertEqual([s.leftPlacement, s.rightPlacement], [SamsungPlacement.wearing, SamsungPlacement.inCase])
        XCTAssertEqual(s.noiseMode, SamsungNoiseValue.off)
        XCTAssertEqual(s.noiseLevel, SamsungNoiseLevelValue.high)
        XCTAssertEqual(s.equalizer, 1)
        XCTAssertEqual(s.touchLocked, false)
        XCTAssertNil(s.charging)
    }

    func testBuds2Status() throws {
        let s = try XCTUnwrap(status(SamsungCaptures.buds2Rev10, "SM-R177"))
        XCTAssertEqual([s.leftRaw, s.rightRaw, s.caseRaw], [100, 100, 51])
        XCTAssertEqual(s.noiseMode, SamsungNoiseValue.noiseReduction)
        XCTAssertEqual(s.equalizer, 3)
        XCTAssertNil(s.touchLocked)  // a gesture bit field on this model
        XCTAssertEqual(s.charging, SamsungCharging(left: false, right: false, chargingCase: false))
    }

    func testBuds2ProStatus() throws {
        let s = try XCTUnwrap(status(SamsungCaptures.buds2ProRev13, "SM-R510"))
        XCTAssertEqual(s.revision, 13)
        XCTAssertEqual([s.leftRaw, s.rightRaw, s.caseRaw], [100, 100, 88])
        XCTAssertEqual([s.leftPlacement, s.rightPlacement], [SamsungPlacement.inCase, SamsungPlacement.inCase])
        XCTAssertEqual(s.noiseMode, SamsungNoiseValue.off)
        XCTAssertEqual(s.equalizer, 1)
        XCTAssertEqual(s.charging, SamsungCharging(left: false, right: false, chargingCase: false))
    }

    func testBudsFEStatus() throws {
        let s = try XCTUnwrap(status(SamsungCaptures.budsFeRev2, "SM-R400N"))
        XCTAssertEqual([s.leftRaw, s.rightRaw, s.caseRaw], [58, 89, 0])
        XCTAssertEqual(s.noiseMode, SamsungNoiseValue.off)
        XCTAssertEqual(s.noiseLevel, SamsungNoiseLevelValue.low)
        XCTAssertEqual(s.equalizer, 0)
        XCTAssertNil(s.charging)  // the doubtful tail isn't read
    }

    func testBuds4ProStatus() throws {
        let s = try XCTUnwrap(status(SamsungCaptures.buds4ProRev4, "SM-R640"))
        XCTAssertEqual([s.leftRaw, s.rightRaw, s.caseRaw], [70, 89, 0])
        XCTAssertEqual(s.noiseMode, SamsungNoiseValue.noiseReduction)
        XCTAssertEqual(s.equalizer, 0)
        XCTAssertNil(s.noiseLevel)
        XCTAssertNil(s.touchLocked)
        XCTAssertEqual(s.charging, SamsungCharging(left: false, right: false, chargingCase: false))
    }

    func testStatusHeadWithoutLayout() throws {
        let s = try XCTUnwrap(SamsungReply.extendedStatus(SamsungCaptures.payload(SamsungCaptures.buds2ProRev13),
                                                          layout: nil))
        XCTAssertEqual([s.leftRaw, s.rightRaw, s.caseRaw], [100, 100, 88])
        XCTAssertNil(s.noiseMode)
        XCTAssertNil(s.equalizer)
        XCTAssertNil(s.charging)
        XCTAssertNil(SamsungReply.extendedStatus([0x0D, 0x04, 0x64], layout: nil))
    }

    func testChargingFromTheTailNeedsTheRevision() throws {
        var payload = SamsungCaptures.payload(SamsungCaptures.buds2Rev10)
        payload[36] = 0x15  // left, right, case
        let layout = SamsungModelCatalog.model(deviceID: 0x0139)?.layout
        XCTAssertEqual(SamsungReply.extendedStatus(payload, layout: layout)?.charging,
                       SamsungCharging(left: true, right: true, chargingCase: true))
        payload[0] = 9
        XCTAssertNil(SamsungReply.extendedStatus(payload, layout: layout)?.charging)
    }

    func testStatusUpdate() throws {
        let payload: [UInt8] = [0x0A, 55, 60, 0x01, 0x00, 0x13, 77, 0x11]
        let s = try XCTUnwrap(SamsungReply.status(payload, chargingFrom: 10, extendedRevision: 10))
        XCTAssertEqual([s.leftRaw, s.rightRaw, s.caseRaw], [55, 60, 77])
        XCTAssertEqual([s.leftPlacement, s.rightPlacement], [SamsungPlacement.wearing, SamsungPlacement.inCase])
        XCTAssertEqual(s.charging, SamsungCharging(left: true, right: false, chargingCase: true))
        // Before the revision that adds it, or on a model without it: no charging.
        XCTAssertNil(SamsungReply.status(payload, chargingFrom: 11, extendedRevision: 10)?.charging)
        XCTAssertNil(SamsungReply.status(payload, chargingFrom: nil, extendedRevision: 10)?.charging)
        XCTAssertNil(SamsungReply.status(payload, chargingFrom: 0, extendedRevision: nil)?.charging)
        XCTAssertNil(SamsungReply.status(Array(payload.prefix(7)), chargingFrom: 0, extendedRevision: 1)?.charging)
        XCTAssertNil(SamsungReply.status(Array(payload.prefix(6)), chargingFrom: nil, extendedRevision: nil))
    }

    func testAcknowledgementAndResponse() {
        let ack = SamsungReply.acknowledgement([0x78, 0x02])
        XCTAssertEqual(ack?.id, 0x78)
        XCTAssertEqual(ack?.values, [0x02])
        XCTAssertEqual(SamsungReply.acknowledgement([0x80])?.values, [])
        XCTAssertNil(SamsungReply.acknowledgement([]))
        let response = SamsungReply.response([0x78, 0x01])
        XCTAssertEqual(response?.id, 0x78)
        XCTAssertEqual(response?.result, 0x01)
        XCTAssertNil(SamsungReply.response([0x78]))
    }

    func testBatteryAndPlacement() {
        XCTAssertNil(SamsungStatus.battery(0))
        XCTAssertEqual(SamsungStatus.battery(1), 1)
        XCTAssertEqual(SamsungStatus.battery(100), 100)
        XCTAssertNil(SamsungStatus.battery(101))
        XCTAssertNil(SamsungPlacement.inEar(SamsungPlacement.disconnected))
        XCTAssertEqual(SamsungPlacement.inEar(SamsungPlacement.wearing), true)
        XCTAssertEqual(SamsungPlacement.inEar(SamsungPlacement.idle), false)
        XCTAssertEqual(SamsungPlacement.inEar(SamsungPlacement.inCase), false)
        XCTAssertEqual(SamsungPlacement.inEar(SamsungPlacement.closedCase), false)
        XCTAssertEqual(SamsungCharging(byte: 0x10), SamsungCharging(left: true, right: false, chargingCase: false))
        XCTAssertEqual(SamsungCharging(byte: 0x04), SamsungCharging(left: false, right: true, chargingCase: false))
        XCTAssertEqual(SamsungCharging(byte: 0x01), SamsungCharging(left: false, right: false, chargingCase: true))
    }

    // MARK: Models

    func testModelsByDeviceID() {
        // GalaxyBudsClient's DeviceIds and BudsLink's detector agree on these.
        let expected: [(UInt16, String)] = [(0x0102, "Galaxy Buds+"), (0x010A, "Galaxy Buds+"),
                                            (0x0116, "Galaxy Buds Live"), (0x011C, "Galaxy Buds Live"),
                                            (0x012A, "Galaxy Buds Pro"), (0x012D, "Galaxy Buds Pro"),
                                            (0x0139, "Galaxy Buds2"), (0x0141, "Galaxy Buds2"), (0x3801, "Galaxy Buds2"),
                                            (0x0145, "Galaxy Buds2 Pro"), (0x0148, "Galaxy Buds2 Pro"),
                                            (0x014A, "Galaxy Buds FE"), (0x014B, "Galaxy Buds FE"),
                                            (0x0167, "Galaxy Buds4 Pro"), (0x0169, "Galaxy Buds4 Pro")]
        for (id, name) in expected {
            XCTAssertEqual(SamsungModelCatalog.model(deviceID: id)?.name, name, String(format: "%04X", id))
        }
        // Buds (2019), Buds Core, Buds3, Buds3 Pro, Buds3 FE, Buds4: candidates.
        for id: UInt16 in [0x0101, 0x0142, 0x014D, 0x0154, 0x015B, 0x0163] {
            XCTAssertNil(SamsungModelCatalog.model(deviceID: id), String(format: "%04X", id))
        }
    }

    func testDeviceIDsAreUnique() {
        let ids = SamsungModelCatalog.models.flatMap { $0.deviceIDs }
        XCTAssertEqual(ids.count, Set(ids).count)
    }

    func testModelsByName() {
        let expected = ["Galaxy Buds+ (A1B2)": "Galaxy Buds+", "Galaxy Buds Live (1F2E)": "Galaxy Buds Live",
                        "Galaxy Buds Pro (9C1D)": "Galaxy Buds Pro", "Galaxy Buds2 (77AB)": "Galaxy Buds2",
                        "Galaxy Buds2 Pro (D3F1)": "Galaxy Buds2 Pro", "Galaxy Buds FE (0A0B)": "Galaxy Buds FE",
                        "Galaxy Buds4 Pro (55AA)": "Galaxy Buds4 Pro"]
        for (name, model) in expected {
            XCTAssertEqual(SamsungModelCatalog.model(bluetoothName: name)?.name, model, name)
        }
        for name in ["Galaxy Buds (1234)", "Galaxy Buds3 (1234)", "Galaxy Buds3 Pro (1234)", "Galaxy Buds3 FE (1234)",
                     "Galaxy Buds4 (1234)", "Galaxy Buds Core (1234)", "Anna's earbuds"] {
            XCTAssertNil(SamsungModelCatalog.model(bluetoothName: name), name)
        }
    }

    func testDeviceIDWinsOverName() {
        let prefix = SamsungProtocol.deviceIDServicePrefix
        XCTAssertEqual(SamsungModelCatalog.model(deviceName: "My buds", serviceUUIDs: [prefix + "0146"])?.name,
                       "Galaxy Buds2 Pro")
        // A renamed pair of Buds3 Pro called "Galaxy Buds Pro": the id decides.
        XCTAssertNil(SamsungModelCatalog.model(deviceName: "Galaxy Buds Pro (X)", serviceUUIDs: [prefix + "0154"]))
        XCTAssertEqual(SamsungModelCatalog.model(deviceName: "Galaxy Buds Pro (X)", serviceUUIDs: [])?.name,
                       "Galaxy Buds Pro")
    }

    func testNoiseOptions() {
        func options(_ code: String) -> [HeadsetNoiseSelection] {
            SamsungModelCatalog.models.first { $0.code == code }?.noiseOptions ?? []
        }
        XCTAssertEqual(options("SM-R175"), [.transparency, .off])
        XCTAssertEqual(options("SM-R180"), [.noiseCancelling, .off])
        XCTAssertEqual(options("SM-R190"), [.noiseCancelling, .init(.noiseCancelling, level: .light),
                                            .init(.noiseCancelling, level: .deep), .transparency, .off])
        XCTAssertEqual(options("SM-R177"), [.noiseCancelling, .transparency, .off])
        XCTAssertEqual(options("SM-R510"), [.noiseCancelling, .transparency, .off])
        XCTAssertEqual(options("SM-R400N"), options("SM-R190"))
        XCTAssertEqual(options("SM-R640"), [.noiseCancelling, .transparency, .adaptive, .off])
    }

    func testTouchLockOnlyWhereItIsOneByte() {
        let withLock = SamsungModelCatalog.models.filter { $0.hasTouchLock }.map { $0.code }
        XCTAssertEqual(withLock, ["SM-R175", "SM-R180", "SM-R190"])
    }

    func testEqualizerPresets() {
        let names = SamsungModelCatalog.presets.map { $0.name }
        XCTAssertEqual(names, ["Off", "Bass Boost", "Soft", "Dynamic", "Clear", "Treble Boost"])
        XCTAssertEqual(SamsungModelCatalog.presets.map { $0.id }, [0, 1, 2, 3, 4, 5])
    }

    // MARK: Device-id service and detection

    func testDeviceIDFromServiceUUID() {
        XCTAssertEqual(SamsungProtocol.deviceID(fromServiceUUID: "d908aab5-7a90-4cbe-8641-86a553db0146"), 0x0146)
        XCTAssertEqual(SamsungProtocol.deviceID(fromServiceUUID: "D908AAB5-7A90-4CBE-8641-86A553DB3801"), 0x3801)
        XCTAssertNil(SamsungProtocol.deviceID(fromServiceUUID: "D908AAB5-7A90-4CBE-8641-86A553DB01"))
        XCTAssertNil(SamsungProtocol.deviceID(fromServiceUUID: SamsungProtocol.serviceUUID))
        XCTAssertTrue(SamsungProtocol.isDetectionUUID("d908aab5-7a90-4cbe-8641-86a553db0146"))
        XCTAssertTrue(SamsungProtocol.isDetectionUUID("00001102-0000-1000-8000-00805f9b34fd"))
        XCTAssertFalse(SamsungProtocol.isDetectionUUID(SamsungProtocol.serialPortServiceUUID))
        XCTAssertFalse(SamsungProtocol.isDetectionUUID("00001102-0000-1000-8000-00805F9B34FB"))
    }

    func testNameRule() {
        for name in ["Galaxy Buds+ (A1B2)", "Galaxy Buds2 Pro (D3F1)", "galaxy buds live (1F2E)", "Galaxy Buds3 Pro"] {
            XCTAssertTrue(SamsungProtocol.nameLooksLikeGalaxyBuds(name), name)
        }
        for name in ["Galaxy Buds (1234)", "Galaxy Buds", "Buds2 Pro", "Galaxy S24", "My Galaxy Buds2"] {
            XCTAssertFalse(SamsungProtocol.nameLooksLikeGalaxyBuds(name), name)
        }
    }

    private func detect(_ name: String, _ uuids: [String] = []) -> HeadsetBrandDetector.Match? {
        HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: name, serviceUUIDs: uuids, isAudioDevice: true))
    }

    func testDetectionByServiceUUIDs() {
        XCTAssertEqual(detect("Buds", ["2e73a4ad-332d-41fc-90e2-16bef06523f2"]),
                       .init(brand: .samsung, evidence: .serviceUUID(SamsungProtocol.serviceUUID)))
        let idService = "D908AAB5-7A90-4CBE-8641-86A553DB012A"
        XCTAssertEqual(detect("Buds", [SamsungProtocol.serialPortServiceUUID, idService.lowercased()]),
                       .init(brand: .samsung, evidence: .serviceUUID(idService)))
    }

    func testDetectionNeverFromSPPOrTheLegacyService() {
        XCTAssertNil(detect("Buds", [SamsungProtocol.serialPortServiceUUID]))
        // The 2019 Galaxy Buds: legacy service, so neither its UUIDs nor its
        // name count, even with the new-style name of a later model.
        let legacy = SamsungProtocol.legacyServiceUUID
        XCTAssertNil(detect("Galaxy Buds (1234)", [legacy, "D908AAB5-7A90-4CBE-8641-86A553DB0101"]))
        XCTAssertNil(detect("Galaxy Buds+ (1234)", [legacy]))
        XCTAssertNil(detect("Galaxy Buds (1234)"))
    }

    func testDetectionByName() {
        XCTAssertEqual(detect("Galaxy Buds2 Pro (D3F1)"), .init(brand: .samsung, evidence: .name))
        XCTAssertEqual(detect("Galaxy Buds Live (1F2E)"), .init(brand: .samsung, evidence: .name))
        XCTAssertNil(detect("Galaxy Watch6 (A1B2)"))
    }

    func testDetectionOrderKeepsSonyAndOtherBrandsFirst() {
        // Sony's UUIDs and names win; another brand's own service UUID wins
        // over a Samsung name.
        XCTAssertEqual(detect("Galaxy Buds2 (1)", [HeadsetBrandDetector.sonyServiceUUIDs[0]])?.brand, .sony)
        XCTAssertEqual(detect("Galaxy Buds2 (1)", [NothingProtocol.serviceUUID])?.brand, .nothing)
        XCTAssertEqual(detect("WF-C510")?.brand, .sony)
        XCTAssertEqual(detect("WF-C510", [SamsungProtocol.serialPortServiceUUID])?.brand, .sony)
    }

    func testBrandListsTheService() {
        XCTAssertTrue(HeadsetBrandDetector.knownServiceUUIDs.contains(SamsungProtocol.serviceUUID))
        XCTAssertFalse(HeadsetBrandDetector.knownServiceUUIDs.contains(SamsungProtocol.serialPortServiceUUID))
        XCTAssertEqual(HeadsetBrand.samsung.displayName, "Samsung")
        XCTAssertTrue(HeadsetBrand.allCases.contains(.samsung))
        XCTAssertEqual(SamsungProtocol.serviceCandidates,
                       [SamsungProtocol.serviceUUID, SamsungProtocol.serialPortServiceUUID])
    }
}
