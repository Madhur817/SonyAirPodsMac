//
//  NothingCommandTests.swift
//  HeadsetCoreTests
//
//  The Nothing / CMF framing, CRC, stream parser, every request payload and
//  reply decoder, the model table and brand detection. Captured frames are
//  quoted from the sources named in docs/multi-brand.md.
//

import XCTest
@testable import HeadsetCore

final class NothingCommandTests: XCTestCase {

    private func hex(_ string: String) -> [UInt8] {
        string.split(separator: " ").map { UInt8($0, radix: 16)! }
    }

    // MARK: CRC and framing

    func testCRCIsModbus() {
        XCTAssertEqual(NothingCRC.modbus(Array("123456789".utf8)), 0x4B37)
        XCTAssertEqual(NothingCRC.modbus([UInt8]()), 0xFFFF)
    }

    func testEncodesCapturedEarAWrites() {
        // EarA's captures from a Nothing Ear (a): Transparency and Off.
        let transparency = NothingFrame(command: 0xF00F, fsn: 0xCB, payload: [0x01, 0x07, 0x00])
        XCTAssertEqual(transparency.encoded(), hex("55 60 01 0F F0 03 00 CB 01 07 00 C5 AF"))
        let off = NothingFrame(command: NothingRequest.setNoiseControl(NothingNoiseValue.off).0, fsn: 0xCD,
                               payload: NothingRequest.setNoiseControl(NothingNoiseValue.off).1)
        XCTAssertEqual(off.encoded(), hex("55 60 01 0F F0 03 00 CD 01 05 00 C4 47"))
    }

    func testEncodesQueryWithoutPayload() {
        XCTAssertEqual(NothingFrame(command: 0xC007, fsn: 1).encoded(), hex("55 60 01 07 C0 00 00 01 AC DF"))
    }

    func testFrameWithoutCRCBitHasNoChecksum() {
        let frame = NothingFrame(control: 0x0100, command: 0xC007, fsn: 2)
        XCTAssertFalse(frame.hasCRC)
        XCTAssertEqual(frame.encoded(), hex("55 00 01 07 C0 00 00 02"))
        XCTAssertEqual(NothingStreamParser().append(frame.encoded()), [frame])
    }

    func testReplyAndPushFlags() {
        let ack = NothingFrame(control: 0x0120, command: 0x7004, fsn: 0)
        XCTAssertTrue(ack.isReply)
        XCTAssertEqual(ack.requestCommand, 0xF004)
        XCTAssertEqual(ack.responseCode, 0)
        XCTAssertEqual(NothingFrame(control: 0x0121, command: 0x700F, fsn: 0).responseCode, 1)
        let push = NothingFrame(control: 0x0120, command: 0xE003, fsn: 0)
        XCTAssertFalse(push.isReply)
        XCTAssertEqual(push.requestCommand, 0xE003)
    }

    // MARK: Parser

    func testParsesGadgetbridgeAckHeader() {
        // Gadgetbridge quotes "55 20 01 04 70 00 00 00" for the in-ear write ack.
        let bytes = hex("55 20 01 04 70 00 00 00")
        let frames = NothingStreamParser().append(bytes + NothingFrame.le(NothingCRC.modbus(bytes)))
        XCTAssertEqual(frames, [NothingFrame(control: 0x0120, command: 0x7004, fsn: 0)])
    }

    func testAcceptsPayloadOnlyCRCOnReplies() {
        // EarA's CMF Buds Pro 2 battery reply: the CRC covers only the payload.
        let captured = hex("55 60 01 07 40 05 00 02 02 02 5F 03 5F 2C A2")
        let frames = NothingStreamParser().append(captured)
        XCTAssertEqual(frames.first?.command, 0x4007)
        XCTAssertEqual(frames.first?.payload, [0x02, 0x02, 0x5F, 0x03, 0x5F])
        // Not for a push: a push with a payload-only CRC is dropped.
        var push = NothingFrame(control: 0x0120, command: 0xE001, fsn: 0, payload: [0x01, 0x02, 0x50]).encoded()
        push.removeLast(2)
        push += NothingFrame.le(NothingCRC.modbus([0x01, 0x02, 0x50]))
        XCTAssertTrue(NothingStreamParser().append(push).isEmpty)
    }

    func testParserWaitsForSplitReadsAndSkipsGarbage() {
        let parser = NothingStreamParser()
        var problems: [NothingStreamParser.Problem] = []
        parser.onProblem = { problems.append($0) }
        let frame = NothingFrame(control: 0x0120, command: 0x401E, fsn: 7, payload: [0x01, 0x07, 0x00, 0x02, 0x04, 0x00])
        let bytes = [0x00, 0x13, 0x37] + frame.encoded()
        var out: [NothingFrame] = []
        for byte in bytes { out += parser.append([byte]) }
        XCTAssertEqual(out, [frame])
        XCTAssertEqual(problems, [.skippedBytes(1), .skippedBytes(1), .skippedBytes(1)])
    }

    func testParserSplitsJoinedFrames() {
        let a = NothingFrame(control: 0x0120, command: 0x4007, fsn: 1, payload: [0x01, 0x02, 0x50])
        let b = NothingFrame(control: 0x0120, command: 0xE003, fsn: 0, payload: [0x01, 0x05, 0x00])
        let c = NothingFrame(control: 0x0120, command: 0x7010, fsn: 2)
        let parser = NothingStreamParser()
        let joined = a.encoded() + b.encoded() + c.encoded()
        XCTAssertEqual(parser.append(Array(joined.prefix(20))), [a])
        XCTAssertEqual(parser.append(Array(joined.dropFirst(20))), [b, c])
    }

    func testParserDropsBadCRCAndResyncs() {
        let parser = NothingStreamParser()
        var problems: [NothingStreamParser.Problem] = []
        parser.onProblem = { problems.append($0) }
        var corrupt = NothingFrame(control: 0x0120, command: 0xE001, fsn: 0, payload: [0x01, 0x02, 0x50]).encoded()
        corrupt[corrupt.count - 1] ^= 0xFF
        let good = NothingFrame(control: 0x0120, command: 0x4007, fsn: 3, payload: [0x01, 0x03, 0x40])
        XCTAssertEqual(parser.append(corrupt + good.encoded()), [good])
        XCTAssertEqual(problems.first, .badCRC(command: 0xE001))
    }

    func testParserDropsImpossibleLength() {
        let parser = NothingStreamParser()
        var problems: [NothingStreamParser.Problem] = []
        parser.onProblem = { problems.append($0) }
        let good = NothingFrame(control: 0x0120, command: 0x7010, fsn: 4)
        XCTAssertEqual(parser.append(hex("55 20 01 07 40 FF FF 01") + good.encoded()), [good])
        XCTAssertEqual(problems.first, .badLength(0xFFFF))
        parser.append(hex("55 20 01")).forEach { XCTFail("partial header parsed: \($0)") }
        parser.reset()
        XCTAssertEqual(parser.append(good.encoded()), [good])
    }

    // MARK: Requests

    func testQueryPayloads() {
        XCTAssertEqual(NothingRequest.protocolVersion().0, 0xC001)
        XCTAssertEqual(NothingRequest.activate().0, 0xF001)
        XCTAssertEqual(NothingRequest.modelID().0, 0xC01C)
        XCTAssertEqual(NothingRequest.battery().0, 0xC007)
        XCTAssertEqual(NothingRequest.earphoneStatus().0, 0xC00A)
        XCTAssertEqual(NothingRequest.noiseControl().0, 0xC01E)
        XCTAssertEqual(NothingRequest.firmware().0, 0xC042)
        XCTAssertEqual(NothingRequest.equalizer(.equalizer).0, 0xC01F)
        XCTAssertEqual(NothingRequest.equalizer(.listeningMode).0, 0xC050)
        for request in [NothingRequest.protocolVersion(), NothingRequest.activate(), NothingRequest.modelID(),
                        NothingRequest.battery(), NothingRequest.earphoneStatus(), NothingRequest.noiseControl(),
                        NothingRequest.firmware(), NothingRequest.equalizer(.equalizer)] {
            XCTAssertEqual(request.1, [], String(format: "%04X", request.0))
        }
    }

    func testNoiseControlSetPayloads() {
        let values: [(UInt8, UInt8)] = [(NothingNoiseValue.high, 0x01), (NothingNoiseValue.mid, 0x02),
                                        (NothingNoiseValue.low, 0x03), (NothingNoiseValue.adaptive, 0x04),
                                        (NothingNoiseValue.off, 0x05), (NothingNoiseValue.transparency, 0x07)]
        for (value, byte) in values {
            let request = NothingRequest.setNoiseControl(value)
            XCTAssertEqual(request.0, 0xF00F)
            XCTAssertEqual(request.1, [0x01, byte, 0x00])
        }
    }

    func testEqualizerSetPayloads() {
        XCTAssertEqual(NothingRequest.setEqualizer(3, .equalizer).0, 0xF010)
        XCTAssertEqual(NothingRequest.setEqualizer(3, .equalizer).1, [0x03, 0x00])
        XCTAssertEqual(NothingRequest.setEqualizer(5, .listeningMode).0, 0xF01D)
        XCTAssertEqual(NothingRequest.setEqualizer(5, .listeningMode).1, [0x05, 0x00])
    }

    // MARK: Replies

    func testBatteries() {
        let parts = NothingReply.batteries([0x03, 0x02, 0x5A, 0x03, 0xD5, 0x04, 0x40])!
        XCTAssertEqual(parts.map { $0.part }, [0x02, 0x03, 0x04])
        XCTAssertEqual(parts.map { $0.battery }, [HeadsetBattery(level: 90), HeadsetBattery(level: 85, isCharging: true),
                                                  HeadsetBattery(level: 64)])
        let single = NothingReply.batteries([0x01, 0x06, 0xE4])!
        XCTAssertEqual(single.first?.part, 0x06)
        XCTAssertEqual(single.first?.battery, HeadsetBattery(level: 100, isCharging: true))
        XCTAssertEqual(NothingReply.batteries([0x02, 0x02, 0x7F, 0x03])?.count, 0, "127 % is not a level; cut pair ignored")
        XCTAssertNil(NothingReply.batteries([]))
    }

    func testEarphoneStatus() {
        let parts = NothingReply.earphoneStatus([0x03, 0x02, 0x84, 0x03, 0x81, 0x04, 0x01])!
        XCTAssertEqual(parts.map { $0.part }, [0x02, 0x03, 0x04])
        XCTAssertEqual(parts.map { $0.inEar }, [true, false, false])
    }

    func testNoiseReportsMeasuredOnCMFBuds2Plus() {
        // nada's measurements: Transparency, then ANC High.
        XCTAssertEqual(NothingReply.noiseControl([0x01, 0x07, 0x00, 0x02, 0x04, 0x00]),
                       NothingNoiseReport(mode: 0x07, level: 0x04))
        XCTAssertEqual(NothingReply.noiseControl([0x01, 0x01, 0x00, 0x02, 0x01, 0x00]),
                       NothingNoiseReport(mode: 0x01, level: 0x01))
        // Gadgetbridge's three-byte form, and a bare pair from old firmware.
        XCTAssertEqual(NothingReply.noiseControl([0x01, 0x03, 0x00]), NothingNoiseReport(mode: 0x03, level: nil))
        XCTAssertEqual(NothingReply.noiseControl([0x00, 0x05]), NothingNoiseReport(mode: 0x05, level: nil))
        XCTAssertNil(NothingReply.noiseControl([0x01]))
    }

    func testModelIDFirmwareAndPreset() {
        XCTAssertEqual(NothingReply.modelID([0x55, 0xB1]), "B155")
        XCTAssertEqual(NothingReply.modelID([0x72, 0xB1, 0x00]), "B172")
        XCTAssertNil(NothingReply.modelID([0x55]))
        XCTAssertEqual(NothingReply.text(Array("2.0.5".utf8) + [0, 0]), "2.0.5")
        XCTAssertNil(NothingReply.text([0x00]))
        XCTAssertEqual(NothingReply.equalizerPreset([0x03]), 3)
        XCTAssertNil(NothingReply.equalizerPreset([]))
    }

    // MARK: Model table

    func testModelLookupByIDAndName() {
        XCTAssertEqual(NothingModelCatalog.model(modelID: "B155")?.name, "Nothing Ear (2)")
        XCTAssertEqual(NothingModelCatalog.model(modelID: "b183")?.name, "Nothing Ear (a)")
        XCTAssertEqual(NothingModelCatalog.model(modelID: "B187")?.name, "CMF Buds Pro 2")
        XCTAssertNil(NothingModelCatalog.model(modelID: "B195"), "a third CMF Buds Pro 2 id with other settings")
        XCTAssertEqual(NothingModelCatalog.model(bluetoothName: "Nothing ear (1)")?.modelIDs, ["B181"])
        XCTAssertEqual(NothingModelCatalog.model(bluetoothName: "ear (STICK)")?.modelIDs, ["B157"])
        XCTAssertNil(NothingModelCatalog.model(bluetoothName: "Nothing Ear"))
        XCTAssertNil(NothingModelCatalog.model(bluetoothName: "My Ear (2)"))
        let ids = NothingModelCatalog.models.flatMap { $0.modelIDs }
        XCTAssertEqual(Set(ids).count, ids.count, "each id once")
    }

    func testFullNoiseTable() {
        let ear2 = NothingModelCatalog.model(modelID: "B155")!
        XCTAssertEqual(ear2.noiseOptions.map { $0.selection },
                       [.noiseCancelling, .init(.noiseCancelling, level: .deep), .init(.noiseCancelling, level: .medium),
                        .init(.noiseCancelling, level: .light), .init(.noiseCancelling, level: .automatic),
                        .transparency, .off])
        XCTAssertEqual(ear2.noiseOption(for: .init(.noiseCancelling, level: .automatic))?.value, 0x04)
        XCTAssertEqual(ear2.noiseOption(forReport: 0x01)?.selection, .init(.noiseCancelling, level: .deep))
        XCTAssertEqual(ear2.noiseOption(forReport: 0x02)?.selection, .init(.noiseCancelling, level: .medium))
        XCTAssertEqual(ear2.noiseOption(forReport: 0x07)?.selection, .transparency)
        XCTAssertEqual(ear2.noiseOption(forReport: 0xFE)?.selection, .transparency)
        XCTAssertEqual(ear2.noiseOption(forReport: 0x05)?.selection, .off)
        XCTAssertEqual(ear2.noiseOption(forReport: 0x00)?.selection, .off, "0 is Off, not the plain NC option")
        XCTAssertNil(ear2.noiseOption(forReport: 0x06))
        XCTAssertEqual(ear2.equalizerCommands, .equalizer)
        XCTAssertEqual(ear2.equalizerPresets.map { $0.id }, [0, 3, 2, 1])
    }

    func testModelsWithoutSomeControls() {
        let earOne = NothingModelCatalog.model(modelID: "B181")!
        XCTAssertEqual(earOne.noiseLevelOptions.map { $0.value }, [0x01, 0x03], "High and Light only")
        XCTAssertNil(earOne.noiseOption(forReport: 0x04))
        let stick = NothingModelCatalog.model(modelID: "B157")!
        XCTAssertTrue(stick.noiseOptions.isEmpty)
        XCTAssertFalse(stick.equalizerPresets.isEmpty)
        let open = NothingModelCatalog.model(modelID: "B174")!
        XCTAssertTrue(open.noiseOptions.isEmpty)
        XCTAssertFalse(open.hasWearSensor)
        let cmf = NothingModelCatalog.model(modelID: "B172")!
        XCTAssertEqual(cmf.equalizerCommands, .listeningMode)
        XCTAssertEqual(cmf.equalizerPresets.map { $0.name },
                       ["Dirac Opteo", "Rock", "Electronic", "Pop", "Enhance Vocals", "Classical"])
    }
}

final class NothingBrandDetectorTests: XCTestCase {

    func testServiceUUIDWins() {
        let device = HeadsetDeviceInfo(name: "Kitchen speaker",
                                       serviceUUIDs: ["aeac4a03-dff5-498f-843a-34487cf133eb",
                                                      "00001101-0000-1000-8000-00805F9B34FB"])
        XCTAssertEqual(HeadsetBrandDetector.detect(device),
                       .init(brand: .nothing, evidence: .serviceUUID(NothingProtocol.serviceUUID)))
        // A Sony UUID still wins over a Nothing-like name.
        let sony = HeadsetDeviceInfo(name: "Ear (2)", serviceUUIDs: ["956C7B26-D49A-4BA8-B03F-B17D393CB6E2"])
        XCTAssertEqual(HeadsetBrandDetector.detect(sony)?.brand, .sony)
    }

    func testPlainSPPIsNotEvidence() {
        let device = HeadsetDeviceInfo(name: "Buds", serviceUUIDs: ["00001101-0000-1000-8000-00805F9B34FB"])
        XCTAssertNil(HeadsetBrandDetector.detect(device))
    }

    func testNameFallbacks() {
        for name in ["Nothing ear (1)", "Ear (2)", "Ear (stick)", "Nothing Ear (a)", "Nothing Ear (open)",
                     "Nothing Ear", "Nothing Ear (3)", "CMF Buds Pro 2", "CMF Buds", "Nothing Headphone (1)",
                     "CMF Neckband Pro"] {
            XCTAssertEqual(HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: name)),
                           .init(brand: .nothing, evidence: .name), name)
        }
        for name in ["Ear (2) speaker", "Earbuds", "Buds Pro", "Nothing", "WF-1000XM5", "OnePlus Buds 4"] {
            XCTAssertNotEqual(HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: name))?.brand, .nothing, name)
        }
        XCTAssertEqual(HeadsetBrand.nothing.displayName, "Nothing, CMF")
    }
}
