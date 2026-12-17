//
//  HuaweiCommandTests.swift
//  HeadsetCoreTests
//
//  Huawei / Honor framing, CRC, the stream parser, every request payload and
//  reply decoder, the model table and detection. Byte strings are the
//  device dumps from OpenFreebuds' test suite (HuaweiDumps).
//

import XCTest
@testable import HeadsetCore

final class HuaweiCommandTests: XCTestCase {

    private func bytes(_ hex: String) -> [UInt8] { [UInt8](hex: hex) }

    private func frame(_ hex: String) -> HuaweiFrame {
        guard let frame = HuaweiFrame.decode(bytes(hex)) else {
            XCTFail("not a frame: \(hex)")
            return HuaweiFrame(HuaweiCommand(0, 0))
        }
        return frame
    }

    // MARK: CRC and framing

    func testCRCIsXmodem() {
        XCTAssertEqual(HuaweiCRC.xmodem(Array("123456789".utf8)), 0x31C3)
        XCTAssertEqual(HuaweiCRC.xmodem([]), 0)
    }

    func testEveryDumpHasAValidCRC() {
        let dumps = [HuaweiDumps.batteryRequest, HuaweiDumps.batteryReply, HuaweiDumps.batteryReplyLegacy,
                     HuaweiDumps.autoPauseRead, HuaweiDumps.autoPauseReplyOff, HuaweiDumps.autoPauseWriteOn,
                     HuaweiDumps.autoPauseWriteReply, HuaweiDumps.soundQualityRead,
                     HuaweiDumps.soundQualityReplyConnectivity, HuaweiDumps.soundQualityWriteQuality,
                     HuaweiDumps.soundQualityWriteReply, HuaweiDumps.lowLatencyRead, HuaweiDumps.lowLatencyReplyOff,
                     HuaweiDumps.lowLatencyWriteOn, HuaweiDumps.lowLatencyWriteReply, HuaweiDumps.swipeRead,
                     HuaweiDumps.swipeReply, HuaweiDumps.swipeWriteOff, HuaweiDumps.swipeWriteReply,
                     HuaweiDumps.doubleTapRead, HuaweiDumps.doubleTapReply, HuaweiDumps.doubleTapWriteLeftNext,
                     HuaweiDumps.doubleTapWriteLeftReply, HuaweiDumps.doubleTapWriteInCallAnswer,
                     HuaweiDumps.doubleTapWriteInCallReply, HuaweiDumps.longTapRead, HuaweiDumps.longTapReply,
                     HuaweiDumps.longTapNoiseRead, HuaweiDumps.longTapNoiseReply,
                     HuaweiDumps.longTapNoiseWriteRightOffAware, HuaweiDumps.longTapNoiseWriteReply,
                     HuaweiDumps.longTapWriteLeftOff, HuaweiDumps.longTapWriteReply, HuaweiDumps.freeBuds7Symphony]
        for dump in dumps {
            let decoded = HuaweiFrame.decode(bytes(dump))
            XCTAssertNotNil(decoded, dump)
            // Re-encoding gives the same bytes: layout, length and CRC agree.
            XCTAssertEqual(decoded?.encoded(), bytes(dump), dump)
        }
    }

    func testEncodeLayout() {
        let encoded = HuaweiFrame(HuaweiCommand(0x2B, 0x10), [HuaweiParameter(1, [0x01])]).encoded()
        XCTAssertEqual(encoded, bytes(HuaweiDumps.autoPauseWriteOn))
        XCTAssertEqual(Array(encoded.prefix(6)), [0x5A, 0x00, 0x06, 0x00, 0x2B, 0x10])
    }

    func testDecodeRejectsBadFrames() {
        var bad = bytes(HuaweiDumps.batteryReply)
        bad[bad.count - 1] ^= 0xFF
        XCTAssertNil(HuaweiFrame.decode(bad), "bad CRC")
        XCTAssertNil(HuaweiFrame.decode(Array(bytes(HuaweiDumps.batteryReply).dropLast())), "short")
        var marker = bytes(HuaweiDumps.batteryReply)
        marker[3] = 0x01
        XCTAssertNil(HuaweiFrame.decode(marker), "byte 3 must be 00")
        // The truncated literal in OpenFreebuds' test_low_latency.py.
        XCTAssertNil(HuaweiFrame.decode(bytes("5a0006002b6c020101fd")))
    }

    func testDecodeParameters() {
        let battery = frame(HuaweiDumps.batteryReply)
        XCTAssertEqual(battery.command, HuaweiCommands.battery)
        XCTAssertEqual(battery.parameters, [HuaweiParameter(1, [0x40]), HuaweiParameter(2, [0x10, 0x20, 0x30]),
                                            HuaweiParameter(3, [0x00, 0x01, 0x00]), HuaweiParameter(4, [0x14, 0x0A])])
        XCTAssertEqual(battery.value(2), [0x10, 0x20, 0x30])
        XCTAssertNil(battery.value(9))
    }

    // MARK: Stream parser

    func testParserSplitsJoinsAndResyncs() {
        let parser = HuaweiStreamParser()
        var problems: [HuaweiStreamParser.Problem] = []
        parser.onProblem = { problems.append($0) }
        let one = bytes(HuaweiDumps.batteryReply)
        let two = bytes(HuaweiDumps.swipeReply)

        XCTAssertEqual(parser.append(Array(one.prefix(5))), [])
        XCTAssertEqual(parser.append(Array(one.dropFirst(5))).map(\.command), [HuaweiCommands.battery])

        XCTAssertEqual(parser.append([0x00, 0x11] + one + two).map(\.command),
                       [HuaweiCommands.battery, HuaweiCommands.swipeRead])
        XCTAssertEqual(problems, [.skippedBytes(2)])

        problems.removeAll()
        var corrupt = one
        corrupt[corrupt.count - 2] ^= 0x55
        XCTAssertEqual(parser.append(corrupt + two).map(\.command), [HuaweiCommands.swipeRead])
        XCTAssertTrue(problems.contains(.badFrame))
    }

    func testParserDoesNotWaitForAnAbsurdLength() {
        let parser = HuaweiStreamParser()
        XCTAssertEqual(parser.append([0x5A, 0xFF, 0xFF, 0x00] + bytes(HuaweiDumps.swipeReply)).map(\.command),
                       [HuaweiCommands.swipeRead])
    }

    // MARK: Requests (each against OpenFreebuds' bytes)

    func testReadRequests() {
        XCTAssertEqual(HuaweiRequest.battery().encoded(), bytes(HuaweiDumps.batteryRequest))
        XCTAssertEqual(HuaweiRequest.autoPause().encoded(), bytes(HuaweiDumps.autoPauseRead))
        XCTAssertEqual(HuaweiRequest.soundQuality().encoded(), bytes(HuaweiDumps.soundQualityRead))
        XCTAssertEqual(HuaweiRequest.lowLatency().encoded(), bytes(HuaweiDumps.lowLatencyRead))
        XCTAssertEqual(HuaweiRequest.gesture(HuaweiCommands.swipeRead).encoded(), bytes(HuaweiDumps.swipeRead))
        XCTAssertEqual(HuaweiRequest.gesture(HuaweiCommands.doubleTapRead).encoded(), bytes(HuaweiDumps.doubleTapRead))
        XCTAssertEqual(HuaweiRequest.gesture(HuaweiCommands.longTapRead).encoded(), bytes(HuaweiDumps.longTapRead))
        XCTAssertEqual(HuaweiRequest.gesture(HuaweiCommands.longTapNoiseRead).encoded(),
                       bytes(HuaweiDumps.longTapNoiseRead))
        // anc.py read_rq(2B2A, [1, 2]); config_equalizer.py read_rq(2B4A, [1…8]);
        // dual_connect read_rq(2B2F, [1]); info.py read_rq(0107, range(32)).
        XCTAssertEqual(HuaweiRequest.noiseControl(), HuaweiFrame(HuaweiCommand(0x2B, 0x2A),
                                                                 [HuaweiParameter(1), HuaweiParameter(2)]))
        XCTAssertEqual(HuaweiRequest.equalizer().parameters.map(\.type), Array(1...8))
        XCTAssertEqual(HuaweiRequest.equalizer().command, HuaweiCommand(0x2B, 0x4A))
        XCTAssertEqual(HuaweiRequest.dualConnect(), HuaweiFrame(HuaweiCommand(0x2B, 0x2F), [HuaweiParameter(1)]))
        let info = HuaweiRequest.deviceInfo()
        XCTAssertEqual(info.command, HuaweiCommand(0x01, 0x07))
        XCTAssertEqual(info.parameters.map(\.type), Array(0...31))
        XCTAssertTrue(info.parameters.allSatisfy { $0.value.isEmpty })
        XCTAssertEqual(HuaweiRequest.gesture(HuaweiCommands.tripleTapRead).encoded().prefix(6),
                       [0x5A, 0x00, 0x07, 0x00, 0x01, 0x26])
    }

    func testWriteRequests() {
        XCTAssertEqual(HuaweiRequest.setAutoPause(true).encoded(), bytes(HuaweiDumps.autoPauseWriteOn))
        XCTAssertEqual(HuaweiRequest.setLowLatency(true).encoded(), bytes(HuaweiDumps.lowLatencyWriteOn))
        XCTAssertEqual(HuaweiRequest.setSoundQuality(.quality).encoded(), bytes(HuaweiDumps.soundQualityWriteQuality))
        XCTAssertEqual(HuaweiRequest.setGesture(HuaweiCommands.swipeWrite, [(1, -1), (2, -1)]).encoded(),
                       bytes(HuaweiDumps.swipeWriteOff))
        XCTAssertEqual(HuaweiRequest.setGesture(HuaweiCommands.doubleTapWrite, [(1, 2)]).encoded(),
                       bytes(HuaweiDumps.doubleTapWriteLeftNext))
        XCTAssertEqual(HuaweiRequest.setGesture(HuaweiCommands.doubleTapWrite, [(4, 0)]).encoded(),
                       bytes(HuaweiDumps.doubleTapWriteInCallAnswer))
        XCTAssertEqual(HuaweiRequest.setGesture(HuaweiCommands.longTapNoiseWrite, [(2, 4)]).encoded(),
                       bytes(HuaweiDumps.longTapNoiseWriteRightOffAware))
        XCTAssertEqual(HuaweiRequest.setGesture(HuaweiCommands.longTapWrite, [(1, -1)]).encoded(),
                       bytes(HuaweiDumps.longTapWriteLeftOff))
        XCTAssertEqual(HuaweiRequest.setAutoPause(false).value(1), [0x00])
        XCTAssertEqual(HuaweiRequest.setLowLatency(false).value(1), [0x00])
        XCTAssertEqual(HuaweiRequest.setSoundQuality(.connectivity).value(1), [0x00])
    }

    func testNoiseControlWrites() {
        // anc.py: a mode change is <mode> FF (see HuaweiRequest.setNoiseMode).
        XCTAssertEqual(HuaweiRequest.setNoiseMode(.off), HuaweiFrame(HuaweiCommand(0x2B, 0x04),
                                                                     [HuaweiParameter(1, [0x00, 0xFF])]))
        XCTAssertEqual(HuaweiRequest.setNoiseMode(.cancellation).value(1), [0x01, 0xFF])
        XCTAssertEqual(HuaweiRequest.setNoiseMode(.awareness).value(1), [0x02, 0xFF])
        XCTAssertEqual(HuaweiRequest.setNoiseLevel(mode: .cancellation, level: 2).value(1), [0x01, 0x02])
        XCTAssertEqual(HuaweiRequest.setNoiseLevel(mode: .awareness, level: HuaweiAwarenessLevel.voiceBoost).value(1),
                       [0x02, 0x01])
        XCTAssertEqual(HuaweiRequest.setNoiseMode(.cancellation).encoded().prefix(6), [0x5A, 0x00, 0x07, 0x00, 0x2B, 0x04])
    }

    func testEqualizerAndDualConnectWrites() {
        XCTAssertEqual(HuaweiRequest.setEqualizerPreset(9), HuaweiFrame(HuaweiCommand(0x2B, 0x49),
                                                                        [HuaweiParameter(1, [0x09])]))
        XCTAssertEqual(HuaweiRequest.setDualConnect(true), HuaweiFrame(HuaweiCommand(0x2B, 0x2E),
                                                                       [HuaweiParameter(1, [0x01])]))
        XCTAssertEqual(HuaweiRequest.setDualConnect(false).value(1), [0x00])
        // FreeBuds 7's Symphony is the captured frame, byte for byte.
        let symphony = HuaweiModelCatalog.model(named: "HUAWEI FreeBuds 7")?.equalizer?.rawWrites[0xC9]
        XCTAssertEqual(symphony.map { HuaweiFrame(HuaweiCommands.equalizerWrite, $0).encoded() },
                       bytes(HuaweiDumps.freeBuds7Symphony))
    }

    // MARK: Replies

    func testBatteryReplies() {
        XCTAssertEqual(HuaweiReply.battery(frame(HuaweiDumps.batteryReply)),
                       HuaweiBatteryReport(overall: 0x40, left: 0x10, right: 0x20, chargingCase: 0x30, isCharging: true))
        XCTAssertEqual(HuaweiReply.battery(frame(HuaweiDumps.batteryReplyLegacy)),
                       HuaweiBatteryReport(overall: 0x40, isCharging: false))
        XCTAssertNil(HuaweiReply.battery(HuaweiFrame(HuaweiCommands.battery, [HuaweiParameter(3, [0x01])])))
        // A malformed L/R/case value is ignored.
        XCTAssertEqual(HuaweiReply.battery(HuaweiFrame(HuaweiCommands.battery, [HuaweiParameter(1, [0x50]),
                                                                                HuaweiParameter(2, [0x10, 0x20])])),
                       HuaweiBatteryReport(overall: 0x50))
    }

    func testDeviceInfoReply() {
        let info = HuaweiReply.deviceInfo(HuaweiFrame(HuaweiCommands.deviceInfo, [
            HuaweiParameter(3, Array("HL1SAKM_Ver.A".utf8)), HuaweiParameter(7, Array("6.1.0.352\u{0}".utf8)),
            HuaweiParameter(10, Array("BTFT0027-000167".utf8)), HuaweiParameter(15, Array("BTFT0027".utf8)),
            HuaweiParameter(9, [])
        ]))
        XCTAssertEqual(info, HuaweiDeviceInfo(hardwareVersion: "HL1SAKM_Ver.A", softwareVersion: "6.1.0.352",
                                              model: "BTFT0027", subModel: "BTFT0027-000167"))
        XCTAssertEqual(HuaweiReply.deviceInfo(HuaweiFrame(HuaweiCommands.deviceInfo)), HuaweiDeviceInfo())
    }

    func testNoiseReply() {
        XCTAssertEqual(HuaweiReply.noiseControl(HuaweiFrame(HuaweiCommands.noiseControlRead,
                                                            [HuaweiParameter(1, [0x02, 0x01])])),
                       HuaweiNoiseReport(level: 2, mode: 1))
        XCTAssertNil(HuaweiReply.noiseControl(HuaweiFrame(HuaweiCommands.noiseControlRead, [HuaweiParameter(1, [0x01])])))
    }

    func testSettingReplies() {
        XCTAssertEqual(HuaweiReply.autoPause(frame(HuaweiDumps.autoPauseReplyOff)), false)
        XCTAssertNil(HuaweiReply.autoPause(frame(HuaweiDumps.autoPauseWriteReply)))
        XCTAssertEqual(HuaweiReply.lowLatency(frame(HuaweiDumps.lowLatencyReplyOff)), false)
        XCTAssertNil(HuaweiReply.lowLatency(frame(HuaweiDumps.lowLatencyWriteReply)), "a write's status is no value")
        XCTAssertEqual(HuaweiReply.soundQuality(frame(HuaweiDumps.soundQualityReplyConnectivity)), .connectivity)
        XCTAssertEqual(HuaweiReply.soundQuality(frame(HuaweiDumps.soundQualityWriteReply)), .quality)
        XCTAssertEqual(HuaweiReply.dualConnect(HuaweiFrame(HuaweiCommands.dualConnectRead, [HuaweiParameter(1, [1])])),
                       true)
        XCTAssertEqual(HuaweiReply.equalizer(HuaweiFrame(HuaweiCommands.equalizerRead,
                                                         [HuaweiParameter(2, [0x09]), HuaweiParameter(3, [1, 2, 3, 9])])),
                       HuaweiEqualizerReport(current: 9, available: [1, 2, 3, 9]))
    }

    func testGestureReplies() {
        XCTAssertEqual(HuaweiReply.gesture(frame(HuaweiDumps.doubleTapReply)),
                       HuaweiGestureReport(left: 1, right: 2, inCall: -1, available: [1, 7, 2, 0, -1]))
        XCTAssertEqual(HuaweiReply.gesture(frame(HuaweiDumps.swipeReply)),
                       HuaweiGestureReport(left: 0, right: nil, inCall: nil, available: [0, -1]))
        let longTap = HuaweiReply.gesture(frame(HuaweiDumps.longTapReply))
        XCTAssertEqual(longTap.left, 10)
        XCTAssertEqual(longTap.right, 10)
        XCTAssertEqual(longTap.inCall, 0)
        let noise = HuaweiReply.gesture(frame(HuaweiDumps.longTapNoiseReply))
        XCTAssertEqual(noise.left, 2)
        XCTAssertEqual(noise.right, 2)
    }

    func testWearReplies() {
        let both = HuaweiFrame(HuaweiCommands.wearNotify, [HuaweiParameter(1, [1]), HuaweiParameter(2, [1])])
        XCTAssertEqual(HuaweiReply.wear(both)?.first, true)
        XCTAssertEqual(HuaweiReply.wear(both)?.second, true)
        let mixed = HuaweiFrame(HuaweiCommands.wearNotify, [HuaweiParameter(1, [0]), HuaweiParameter(2, [1])])
        XCTAssertEqual(HuaweiReply.wear(mixed)?.first, false)
        XCTAssertNil(HuaweiReply.wear(HuaweiFrame(HuaweiCommands.wearNotify, [HuaweiParameter(1, [1])])))
        for type: UInt8 in [8, 9] {
            XCTAssertEqual(HuaweiReply.legacyInEar(HuaweiFrame(HuaweiCommands.stateNotify, [HuaweiParameter(type, [1])])),
                           true)
            XCTAssertEqual(HuaweiReply.legacyInEar(HuaweiFrame(HuaweiCommands.stateNotify, [HuaweiParameter(type, [0])])),
                           false)
        }
        XCTAssertTrue(HuaweiReply.legacyNoiseChange(HuaweiFrame(HuaweiCommands.stateNotify, [HuaweiParameter(1, [2])])))
        XCTAssertFalse(HuaweiReply.legacyNoiseChange(HuaweiFrame(HuaweiCommands.stateNotify, [HuaweiParameter(1, [3])])))
        XCTAssertFalse(HuaweiReply.legacyNoiseChange(HuaweiFrame(HuaweiCommands.stateNotify, [HuaweiParameter(8, [1])])))
    }

    // MARK: Model table

    func testEveryOpenFreebudsNameHasItsModel() {
        // constants.py DEVICE_TO_DRIVER_MAP, without the debug entry.
        let map: [String: String] = [
            "HONOR Earbuds 2": "HUAWEI FreeBuds 4i", "HONOR Earbuds 2 SE": "HUAWEI FreeBuds 4i",
            "HONOR Earbuds 2 Lite": "HUAWEI FreeBuds 4i", "HONOR Earbuds S2": "HONOR Earbuds S2",
            "荣耀Earbuds S2": "HONOR Earbuds S2", "HUAWEI FreeBuds 3": "HUAWEI FreeBuds 3",
            "FreeBuds 3": "HUAWEI FreeBuds 3", "HUAWEI FreeBuds 4i": "HUAWEI FreeBuds 4i",
            "HUAWEI FreeBuds 5i": "HUAWEI FreeBuds 5i", "HUAWEI FreeBuds 6i": "HUAWEI FreeBuds 6i",
            "HUAWEI FreeBuds 7": "HUAWEI FreeBuds 7", "HUAWEI FreeBuds Pro": "HUAWEI FreeBuds Pro",
            "HUAWEI FreeBuds Pro 2": "HUAWEI FreeBuds Pro 2", "HUAWEI FreeBuds Pro 3": "HUAWEI FreeBuds Pro 3",
            "HUAWEI FreeBuds Pro 4": "HUAWEI FreeBuds Pro 4", "HUAWEI FreeBuds Pro 5": "HUAWEI FreeBuds Pro 5",
            "HUAWEI FreeClip": "HUAWEI FreeClip", "HUAWEI FreeClip 2": "HUAWEI FreeClip 2",
            "HUAWEI FreeBuds SE": "HUAWEI FreeBuds SE", "HUAWEI FreeBuds SE 2": "HUAWEI FreeBuds SE 2",
            "HUAWEI FreeBuds SE 4 ANC": "HUAWEI FreeBuds SE 4 ANC", "HUAWEI FreeBuds Studio": "HUAWEI FreeBuds Studio",
            "HUAWEI FreeLace Pro": "HUAWEI FreeLace Pro", "HUAWEI FreeLace Pro 2": "HUAWEI FreeLace Pro 2"
        ]
        for (name, model) in map {
            XCTAssertEqual(HuaweiModelCatalog.model(named: name)?.name, model, name)
            XCTAssertTrue(HuaweiProtocol.nameLooksLikeHuawei(name), name)
        }
        XCTAssertEqual(HuaweiModelCatalog.model(named: " huawei freebuds 5i ")?.name, "HUAWEI FreeBuds 5i")
        XCTAssertNil(HuaweiModelCatalog.model(named: "HUAWEI FreeBuds 9"))
        XCTAssertNil(HuaweiModelCatalog.model(named: "Anna's FreeBuds"))
        // Every name is listed once.
        let names = HuaweiModelCatalog.models.flatMap(\.names).map { $0.lowercased() }
        XCTAssertEqual(names.count, Set(names).count)
    }

    func testModelEntriesFollowTheirHandlers() {
        func model(_ name: String) -> HuaweiModel { HuaweiModelCatalog.model(named: name)! }

        let buds3 = model("FreeBuds 3")
        XCTAssertNil(buds3.noise)
        XCTAssertTrue(buds3.wearDetection)
        XCTAssertEqual(buds3.doubleTap?.actions.map(\.code), [0, 1, 3, 4, -1])
        XCTAssertNil(buds3.equalizer)

        let fourI = model("HUAWEI FreeBuds 4i")
        XCTAssertEqual(fourI.noise, .plain)
        XCTAssertEqual(fourI.longTap, HuaweiLongTapSupport())
        XCTAssertTrue(fourI.autoPause)
        XCTAssertFalse(fourI.lowLatency)

        let fiveI = model("HUAWEI FreeBuds 5i")
        XCTAssertEqual(fiveI.noise?.levels, [.comfort, .normal, .ultra, .dynamic])
        XCTAssertEqual(fiveI.noise?.voiceBoost, false)
        XCTAssertEqual(fiveI.equalizer?.presets.map(\.id), [1, 2, 3, 9])
        XCTAssertEqual(fiveI.doubleTap?.inCall, true)
        XCTAssertNotNil(fiveI.tripleTap)
        XCTAssertTrue(fiveI.swipe && fiveI.autoPause && fiveI.lowLatency && fiveI.soundQuality && fiveI.dualConnect)

        let seven = model("HUAWEI FreeBuds 7")
        XCTAssertEqual(seven.equalizer?.presets.map(\.id), [5, 9, 2, 0xC9, 13, 15, 14, 16])
        XCTAssertEqual(seven.doubleTap, HuaweiTapSupport(inCall: true, knownOnly: true, linked: true))
        XCTAssertEqual(seven.tripleTap?.knownOnly, true)

        let pro = model("HUAWEI FreeBuds Pro")
        XCTAssertEqual(pro.noise, .dynamicVoiceBoost)
        XCTAssertNil(pro.equalizer)
        XCTAssertNil(pro.doubleTap)

        XCTAssertEqual(model("HUAWEI FreeBuds Pro 2").noise, .levels)
        XCTAssertEqual(model("HUAWEI FreeBuds Pro 2").equalizer?.presets.map(\.id), [1, 2, 3])
        for name in ["HUAWEI FreeBuds Pro 3", "HUAWEI FreeBuds Pro 4", "HUAWEI FreeBuds Pro 5", "HUAWEI FreeClip"] {
            XCTAssertEqual(model(name).equalizer?.presets.map(\.id), [5, 1, 2, 9], name)
            XCTAssertEqual(model(name).noise, .dynamicVoiceBoost, name)
        }

        let se = model("HUAWEI FreeBuds SE")
        XCTAssertNil(se.noise)
        XCTAssertFalse(se.wearDetection)
        XCTAssertEqual(se.doubleTap, HuaweiTapSupport())

        let se2 = model("HUAWEI FreeBuds SE 2")
        XCTAssertEqual(se2.longTap, HuaweiLongTapSupport(left: false, inCall: true, noiseCycle: false))
        XCTAssertNil(se2.noise)

        let se4 = model("HUAWEI FreeBuds SE 4 ANC")
        XCTAssertEqual(se4.longTap?.actions.map(\.code), [10, 0, 18, 19, -1])

        let studio = model("HUAWEI FreeBuds Studio")
        XCTAssertEqual(studio.form, .overEar)
        XCTAssertFalse(studio.twsBattery)
        XCTAssertEqual(studio.equalizer?.readable, false)

        XCTAssertEqual(model("HONOR Earbuds S2").noise, .levels)
        XCTAssertNil(model("HONOR Earbuds S2").doubleTap)

        let lace = model("HUAWEI FreeLace Pro")
        XCTAssertTrue(lace.legacyNoiseChange && lace.legacyLongTap && lace.powerButton)
        XCTAssertEqual(lace.settleDelay, 2)
        XCTAssertNil(lace.longTap)

        let lace2 = model("HUAWEI FreeLace Pro 2")
        XCTAssertFalse(lace2.twsBattery)
        XCTAssertEqual(lace2.equalizer?.presets, [], "presets come from the buds' list")

        let clip2 = model("HUAWEI FreeClip 2")
        XCTAssertNil(clip2.noise)
        XCTAssertEqual(clip2.longTap?.actions.map(\.code), [10, 0, 18, 19, -1])
    }

    func testActionTables() {
        XCTAssertEqual(HuaweiActions.tap.map(\.code), [1, 2, 7, 0, -1])
        XCTAssertEqual(HuaweiActions.inCall.map(\.code), [0, -1])
        XCTAssertEqual(HuaweiActions.longTapNoiseCycle.map(\.code), [1, 2, 3, 4])
        XCTAssertEqual(HuaweiActions.legacyLongTap.map(\.code), [3, 5, 6, -1])
        XCTAssertEqual(HuaweiActions.swipe.map(\.code), [0, -1])
        XCTAssertEqual(HuaweiActions.powerButton.map(\.code), [12, -1])
        XCTAssertEqual(HuaweiCancelLevel.allCases.map(\.headsetLevel), [.medium, .light, .deep, .automatic])
    }

    // MARK: Detection

    private func detect(_ name: String, audio: Bool? = true, uuids: [String] = []) -> HeadsetBrandDetector.Match? {
        HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: name, serviceUUIDs: uuids, isAudioDevice: audio))
    }

    func testDetectionByNameNeedsAnAudioDevice() {
        for name in ["HUAWEI FreeBuds 5i", "HUAWEI FreeBuds Pro 3", "HUAWEI FreeClip", "HUAWEI FreeLace Pro 2",
                     "FreeBuds 3", "HONOR Earbuds 2 Lite", "荣耀Earbuds S2", "HUAWEI FreeBuds 9"] {
            XCTAssertEqual(detect(name), .init(brand: .huawei, evidence: .name), name)
            XCTAssertNil(detect(name, audio: nil), name)
            XCTAssertNil(detect(name, audio: false), name)
        }
        for name in ["HUAWEI P60 Pro", "HUAWEI MateBook X", "HUAWEI WATCH GT 4", "HONOR Magic6", "Buds"] {
            XCTAssertNil(detect(name), name)
        }
    }

    func testPlainSPPIsNoEvidence() {
        XCTAssertNil(detect("Earbuds", uuids: [HuaweiProtocol.serialPortServiceUUID]))
        XCTAssertFalse(HeadsetBrandDetector.knownServiceUUIDs.contains(HuaweiProtocol.serialPortServiceUUID))
    }

    func testOtherBrandsKeepTheirOrder() {
        // Sony first, and the existing brands' evidence still wins.
        XCTAssertEqual(detect("HUAWEI WF-C510")?.brand, .sony)
        XCTAssertEqual(detect("HUAWEI FreeBuds 5i", uuids: [SonyServiceUUID.mdrV2])?.brand, .sony)
        XCTAssertEqual(detect("HUAWEI FreeBuds 5i", uuids: [OPPOProtocol.vendorServiceUUIDs[0]])?.brand, .oppoFamily)
        XCTAssertEqual(detect("HUAWEI FreeBuds 5i", uuids: [NothingProtocol.serviceUUID])?.brand, .nothing)
        XCTAssertEqual(detect("HUAWEI FreeBuds 5i", uuids: [BoseProtocol.vendorServiceUUID])?.brand, .bose)
        XCTAssertEqual(detect("HUAWEI FreeBuds 5i", uuids: [SamsungProtocol.serviceUUID])?.brand, .samsung)
        XCTAssertEqual(detect("OnePlus Buds 4")?.brand, .oppoFamily)
        XCTAssertEqual(detect("Galaxy Buds2 Pro")?.brand, .samsung)
        XCTAssertEqual(detect("Bose QC45")?.brand, .bose)
        XCTAssertEqual(HeadsetBrand.huawei.displayName, "Huawei, Honor")
    }
}
