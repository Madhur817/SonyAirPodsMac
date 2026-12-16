//
//  BoseCommandTests.swift
//  HeadsetCoreTests
//
//  Bose BMAP: framing, the stream parser, every request payload and reply
//  decoder, the model table and detection. The expected bytes are the ones
//  the sources document (docs/multi-brand.md, section 1e).
//

import XCTest
@testable import HeadsetCore

final class BoseCommandTests: XCTestCase {

    // MARK: Framing

    func testFrameEncoding() {
        // based-connect's QC35 noise write: 01 06 02 01 03.
        XCTAssertEqual(BoseFrame(0x01, 0x06, .setGet, [0x03]).encoded(), [0x01, 0x06, 0x02, 0x01, 0x03])
        XCTAssertEqual(BoseFrame(BoseFunction.bmapVersion, .get).encoded(), [0x00, 0x01, 0x01, 0x00])
    }

    func testOperatorValues() {
        XCTAssertEqual([BoseOperator.set, .get, .setGet, .status, .error, .start, .result, .processing].map(\.rawValue),
                       [0, 1, 2, 3, 4, 5, 6, 7])
    }

    // MARK: Parser

    func testParserSplitsJoinedFrames() {
        let parser = BoseStreamParser()
        // based-connect's init reply: 00 01 03 05 "1.0.4", then a battery reply.
        let frames = parser.append([0x00, 0x01, 0x03, 0x05] + Array("1.0.4".utf8) + [0x02, 0x02, 0x03, 0x01, 0x50])
        XCTAssertEqual(frames, [BoseFrame(0x00, 0x01, .status, Array("1.0.4".utf8)),
                                BoseFrame(0x02, 0x02, .status, [0x50])])
    }

    func testParserWaitsForPartialFrames() {
        let parser = BoseStreamParser()
        XCTAssertEqual(parser.append([0x01]), [])
        XCTAssertEqual(parser.append([0x06, 0x03]), [])
        XCTAssertEqual(parser.append([0x02, 0x01]), [])
        XCTAssertEqual(parser.append([0x0B]), [BoseFrame(0x01, 0x06, .status, [0x01, 0x0B])])
    }

    func testParserByteByByte() {
        let parser = BoseStreamParser()
        let bytes = BoseFrame(0x1F, 0x03, .result, [0x02]).encoded() + BoseFrame(0x1F, 0x01, .result).encoded()
        var frames: [BoseFrame] = []
        for byte in bytes { frames += parser.append([byte]) }
        XCTAssertEqual(frames, [BoseFrame(0x1F, 0x03, .result, [0x02]), BoseFrame(0x1F, 0x01, .result)])
    }

    func testParserSkipsGarbage() {
        let parser = BoseStreamParser()
        var problems: [BoseStreamParser.Problem] = []
        parser.onProblem = { problems.append($0) }
        // Bytes that can't start a frame between two frames. (BMAP has no
        // checksum: garbage that looks like a header is read as one.)
        let frames = parser.append([0x02, 0x02, 0x03, 0x01, 0x40, 0xFF, 0x55, 0xEE, 0x1F, 0x03, 0x03, 0x01, 0x02])
        XCTAssertEqual(frames, [BoseFrame(0x02, 0x02, .status, [0x40]), BoseFrame(0x1F, 0x03, .status, [0x02])])
        XCTAssertEqual(problems, [.skippedBytes(3)])
        // A port number in the flags (only after a routing setup this driver never sends).
        XCTAssertEqual(parser.append([0x00, 0x05, 0x13, 0x00]), [])
    }

    func testParserDropsBytesWithAnUndefinedOperator() {
        let parser = BoseStreamParser()
        var problems: [BoseStreamParser.Problem] = []
        parser.onProblem = { problems.append($0) }
        // 0x0F is no operator: `01` can't start a frame, so it's dropped at once.
        XCTAssertEqual(parser.append([0x01, 0x05, 0x0F]), [])
        XCTAssertEqual(problems, [.skippedBytes(1)])
        // Bytes above the last function block never start one: text is skipped whole.
        parser.reset()
        problems = []
        XCTAssertEqual(parser.append(Array("AT+BRSF".utf8) + [0x02, 0x02, 0x03, 0x01, 0x22]),
                       [BoseFrame(0x02, 0x02, .status, [0x22])])
        XCTAssertEqual(problems, [.skippedBytes(7)])
    }

    func testParserMasksTheFlagsHighBits() {
        let parser = BoseStreamParser()
        // Device id and port live in the high bits of the flags byte (bosectl).
        XCTAssertEqual(parser.append([0x02, 0x02, 0x43, 0x01, 0x33]), [BoseFrame(0x02, 0x02, .status, [0x33])])
    }

    func testParserReset() {
        let parser = BoseStreamParser()
        XCTAssertEqual(parser.append([0x02, 0x02, 0x03, 0x04, 0x50]), [])
        parser.reset()
        XCTAssertEqual(parser.append([0x02, 0x02, 0x03, 0x01, 0x50]), [BoseFrame(0x02, 0x02, .status, [0x50])])
    }

    // MARK: Requests

    func testRequestPayloads() {
        XCTAssertEqual(BoseRequest.bmapVersion().encoded(), [0x00, 0x01, 0x01, 0x00])
        XCTAssertEqual(BoseRequest.productID().encoded(), [0x00, 0x03, 0x01, 0x00])
        XCTAssertEqual(BoseRequest.firmware().encoded(), [0x00, 0x05, 0x01, 0x00])
        XCTAssertEqual(BoseRequest.battery().encoded(), [0x02, 0x02, 0x01, 0x00])
        XCTAssertEqual(BoseRequest.anr().encoded(), [0x01, 0x06, 0x01, 0x00])
        XCTAssertEqual(BoseRequest.setANR(BoseANRLevel.high).encoded(), [0x01, 0x06, 0x02, 0x01, 0x01])
        XCTAssertEqual(BoseRequest.setANR(BoseANRLevel.low).encoded(), [0x01, 0x06, 0x02, 0x01, 0x03])
        XCTAssertEqual(BoseRequest.setANR(BoseANRLevel.off).encoded(), [0x01, 0x06, 0x02, 0x01, 0x00])
        XCTAssertEqual(BoseRequest.cnc().encoded(), [0x01, 0x05, 0x01, 0x00])
        // bosectl's NC 700 conformance case: level 3 is `01 05 02 02 03 01`.
        XCTAssertEqual(BoseRequest.setCNC(step: 3).encoded(), [0x01, 0x05, 0x02, 0x02, 0x03, 0x01])
        XCTAssertEqual(BoseRequest.equalizer().encoded(), [0x01, 0x07, 0x01, 0x00])
        XCTAssertEqual(BoseRequest.setEqualizer(band: 0, value: 0).encoded(), [0x01, 0x07, 0x02, 0x02, 0x00, 0x00])
        XCTAssertEqual(BoseRequest.setEqualizer(band: 2, value: -6).encoded(), [0x01, 0x07, 0x02, 0x02, 0xFA, 0x02])
        XCTAssertEqual(BoseRequest.setEqualizer(band: 1, value: 200).encoded(), [0x01, 0x07, 0x02, 0x02, 0x7F, 0x01])
        XCTAssertEqual(BoseRequest.listModes().encoded(), [0x1F, 0x01, 0x05, 0x00])
        XCTAssertEqual(BoseRequest.currentMode().encoded(), [0x1F, 0x03, 0x01, 0x00])
        // bose-rfcomm and bosectl: `1f 03 05 02 <index> <announce>`.
        XCTAssertEqual(BoseRequest.setMode(1).encoded(), [0x1F, 0x03, 0x05, 0x02, 0x01, 0x00])
        XCTAssertEqual(BoseRequest.autoOff().encoded(), [0x01, 0x04, 0x01, 0x00])
        XCTAssertEqual(BoseRequest.setAutoOff(minutes: 60).encoded(), [0x01, 0x04, 0x02, 0x01, 0x3C])
        XCTAssertEqual(BoseRequest.voicePrompts().encoded(), [0x01, 0x03, 0x01, 0x00])
        XCTAssertEqual(BoseRequest.setVoicePrompts(false, languageFlags: 0x21).encoded(), [0x01, 0x03, 0x02, 0x01, 0x01])
        XCTAssertEqual(BoseRequest.setVoicePrompts(true, languageFlags: 0x01).encoded(), [0x01, 0x03, 0x02, 0x01, 0x21])
        XCTAssertEqual(BoseRequest.enableNotifications().encoded(), [0x09, 0x02, 0x02, 0x05, 0x01, 0x00, 0x05, 0x02, 0x37])
    }

    // MARK: Replies

    func testTextReplies() {
        XCTAssertEqual(BoseReply.text(Array("4.0.4-4360+de6a887".utf8)), "4.0.4-4360+de6a887")
        XCTAssertEqual(BoseReply.text(Array("1.0.4".utf8) + [0, 0]), "1.0.4")
        XCTAssertNil(BoseReply.text([]))
    }

    func testProductID() {
        let reply = BoseReply.productID([0x40, 0x0C, 0x01])
        XCTAssertEqual(reply?.id, 0x400C)
        XCTAssertEqual(reply?.variant, 0x01)
        XCTAssertEqual(BoseReply.productID([0x40, 0x66])?.id, 0x4066)
        XCTAssertNil(BoseReply.productID([0x40])?.id)
    }

    func testBatteryReplies() {
        // QC35: one byte.
        XCTAssertEqual(BoseReply.battery([0x50]), [BoseBatteryCell(index: nil, level: 80)])
        // QC45: one record, index 00.
        XCTAssertEqual(BoseReply.battery([0x14, 0xFF, 0xFF, 0x00]), [BoseBatteryCell(index: 0, level: 20)])
        // QC Ultra Earbuds (2nd Gen): four records (bosectl's fixture).
        XCTAssertEqual(BoseReply.battery([0x3C, 0xFF, 0xFF, 0x01, 0x3C, 0xFF, 0xFF, 0x02,
                                          0x3C, 0xFF, 0xFF, 0x04, 0x50, 0xFF, 0xFF, 0x03]),
                       [BoseBatteryCell(index: 1, level: 60), BoseBatteryCell(index: 2, level: 60),
                        BoseBatteryCell(index: 4, level: 60), BoseBatteryCell(index: 3, level: 80)])
        // Sport Earbuds: `00 00` in the middle (bose-rfcomm).
        XCTAssertEqual(BoseReply.battery([0x64, 0x00, 0x00, 0x01])?.first?.level, 100)
        // A level over 100 is a missing cell.
        XCTAssertEqual(BoseReply.battery([0xFF, 0xFF, 0xFF, 0x03, 0x30, 0xFF, 0xFF, 0x01]),
                       [BoseBatteryCell(index: 1, level: 48)])
        XCTAssertEqual(BoseReply.battery([0xFF]), [])
        XCTAssertNil(BoseReply.battery([0x50, 0xFF, 0xFF]))
        XCTAssertNil(BoseReply.battery([]))
    }

    func testANRReply() {
        let reply = BoseReply.anr([0x01, 0x0B])
        XCTAssertEqual(reply?.level, 0x01)
        XCTAssertEqual(reply?.mask, 0x0B)
        XCTAssertNil(BoseReply.anr([0x03])?.mask)
        XCTAssertNil(BoseReply.anr([]))
    }

    func testCNCReply() {
        XCTAssertEqual(BoseReply.cnc([0x0B, 0x00, 0x03]), BoseCNCState(steps: 11, step: 0, flags: 0x03))
        XCTAssertEqual(BoseReply.cnc([0x0B, 0x0A]), BoseCNCState(steps: 11, step: 10, flags: nil))
        XCTAssertNil(BoseReply.cnc([0x0B, 0x0B, 0x01]), "the step is below the step count")
        XCTAssertNil(BoseReply.cnc([0x0B]))
    }

    func testEqualizerReply() {
        // bosectl's QC Ultra 2 capture: bass 0, mid −2, treble −6.
        let bands = BoseReply.equalizer([0xF6, 0x0A, 0x00, 0x00, 0xF6, 0x0A, 0xFE, 0x01, 0xF6, 0x0A, 0xFA, 0x02])
        XCTAssertEqual(bands, [BoseEqualizerBand(band: 0, range: -10...10, value: 0),
                               BoseEqualizerBand(band: 1, range: -10...10, value: -2),
                               BoseEqualizerBand(band: 2, range: -10...10, value: -6)])
        XCTAssertNil(BoseReply.equalizer([0xF6, 0x0A, 0x00]))
        XCTAssertNil(BoseReply.equalizer([0x0A, 0xF6, 0x00, 0x00]), "min above max")
    }

    func testModeRecord() {
        let record = BoseReply.modeRecord(FakeBoseHeadset.modeRecord(1, prompt: 0x02, name: "Aware", cnc: 10))
        XCTAssertEqual(record, BoseModeRecord(index: 1, promptID: 0x02, name: "Aware"))
        XCTAssertEqual(record?.isEmptySlot, false)
        XCTAssertEqual(BoseReply.modeRecord(FakeBoseHeadset.modeRecord(9, prompt: 0, name: "None", cnc: 10))?.isEmptySlot,
                       true)
        XCTAssertEqual(BoseReply.modeRecord(FakeBoseHeadset.modeRecord(3, prompt: 0, name: "", cnc: 0))?.isEmptySlot, true)
        // A user's silent mode: prompt 0, a real name.
        XCTAssertEqual(BoseReply.modeRecord(FakeBoseHeadset.modeRecord(5, prompt: 0, name: "Desk", cnc: 2))?.isEmptySlot,
                       false)
        XCTAssertNil(BoseReply.modeRecord([0x00, 0x00, 0x01]))
    }

    func testModeTitles() {
        XCTAssertEqual(BoseModeRecord(index: 2, promptID: 0x22, name: "").title, "Immersion")
        XCTAssertEqual(BoseModeRecord(index: 4, promptID: 0x0D, name: "My focus").title, "My focus")
        XCTAssertEqual(BoseModeRecord(index: 6, promptID: 0x30, name: "").title, "Mode 7")
    }

    func testSettingsReplies() {
        XCTAssertEqual(BoseReply.autoOff([0x14]), 20)
        let prompts = BoseReply.voicePrompts([0x21, 0x00, 0x00, 0x00, 0xDE])
        XCTAssertEqual(prompts?.isOn, true)
        XCTAssertEqual(prompts?.flags, 0x21)
        XCTAssertEqual(BoseReply.voicePrompts([0x01])?.isOn, false)
        XCTAssertEqual(BoseReply.errorCode([0x06]), BoseErrorCode.invalidData)
    }

    // MARK: Models

    func testModelTable() {
        XCTAssertEqual(BoseModelCatalog.model(productID: 0x400C)?.noise, .anr)
        XCTAssertEqual(BoseModelCatalog.model(productID: 0x4020)?.noise, .anr)
        XCTAssertEqual(BoseModelCatalog.model(productID: 0x4024)?.noise, .cncSteps)
        XCTAssertEqual(BoseModelCatalog.model(productID: 0x4024)?.needsNotificationSetup, true)
        for id: UInt16 in [0x4039, 0x4075, 0x4066, 0x4082, 0x4062, 0x4064, 0x402F] {
            XCTAssertEqual(BoseModelCatalog.model(productID: id)?.noise, .audioModes(quiet: 0, aware: 1),
                           String(format: "%04X", id))
        }
        XCTAssertEqual(BoseModelCatalog.model(productID: 0x4062)?.batteryCells,
                       [0x01: .right, 0x02: .left, 0x03: .chargingCase])
        XCTAssertEqual(BoseModelCatalog.model(productID: 0x4062)?.form, .earbuds)
        // Candidates are not in the table.
        for id: UInt16 in [0x4014, 0x4018, 0x402D, 0x4072, 0x4068, 0x4083, 0xBC61] {
            XCTAssertNil(BoseModelCatalog.model(productID: id), String(format: "%04X", id))
        }
        let ids = BoseModelCatalog.models.flatMap(\.productIDs)
        XCTAssertEqual(ids.count, Set(ids).count, "no product id twice")
    }

    // MARK: Detection

    private func detect(_ name: String, _ uuids: [String] = [], audio: Bool? = true) -> HeadsetBrandDetector.Match? {
        HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: name, serviceUUIDs: uuids, isAudioDevice: audio))
    }

    func testBoseServiceIsEvidence() {
        XCTAssertEqual(detect("Headphones", [BoseProtocol.vendorServiceUUID.lowercased()]),
                       .init(brand: .bose, evidence: .serviceUUID(BoseProtocol.vendorServiceUUID)))
        XCTAssertTrue(HeadsetBrandDetector.knownServiceUUIDs.contains(BoseProtocol.vendorServiceUUID))
    }

    func testPlainSPPIsNotEvidence() {
        XCTAssertNil(detect("Headphones", [BoseProtocol.serialPortServiceUUID]))
        XCTAssertFalse(HeadsetBrandDetector.knownServiceUUIDs.contains(BoseProtocol.serialPortServiceUUID))
    }

    func testBoseNames() {
        for name in ["Bose QC35 II", "Bose QuietComfort 35", "Bose QC45", "Bose NC 700 HP", "Bose QC Ultra Earbuds",
                     "BOSE QC Earbuds II"] {
            XCTAssertEqual(detect(name)?.brand, .bose, name)
            XCTAssertEqual(detect(name)?.evidence, .name, name)
        }
        for name in ["Bose SoundLink Flex", "Bose Smart Soundbar 600", "Bose Home Speaker 500", "Bosero Buds",
                     "My Bose", "Bose Portable Speaker"] {
            XCTAssertNotEqual(detect(name)?.brand, .bose, name)
        }
    }

    func testSonyComesFirst() {
        // A Sony service beats Bose's, and Sony's names beat Bose's name rule.
        XCTAssertEqual(detect("Bose QC45", [BoseProtocol.vendorServiceUUID, SonyServiceUUID.mdrV2])?.brand, .sony)
        XCTAssertEqual(detect("Bose WF-C510")?.brand, .sony)
        XCTAssertEqual(detect("WF-C510", [BoseProtocol.vendorServiceUUID])?.brand, .bose,
                       "a service is stronger evidence than a name")
    }

    func testOtherBrandsUnchanged() {
        XCTAssertEqual(detect("Nothing Ear (2)")?.brand, .nothing)
        XCTAssertEqual(detect("OnePlus Buds 4")?.brand, .oppoFamily)
        XCTAssertEqual(detect("Soundcore Liberty 4 NC")?.brand, .soundcore)
        XCTAssertEqual(HeadsetBrand.bose.displayName, "Bose")
    }
}
