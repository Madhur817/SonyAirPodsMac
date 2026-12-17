//
//  XiaomiCommandTests.swift
//  HeadsetCoreTests
//
//  The Xiaomi / Redmi wire format, authentication, payloads, decoders, model
//  table and detection, checked against frames from the sources
//  (docs/multi-brand.md section 1f): K = redmibuds-app's Redmi Buds 8 Pro
//  HCI capture notes, G = Gadgetbridge's Redmi Buds 5 Pro support,
//  C = redmi-buds-linux's notes.
//

import XCTest
@testable import HeadsetCore

final class XiaomiCommandTests: XCTestCase {

    private func bytes(_ hex: String) -> [UInt8] { XiaomiCaptures.bytes(hex) }

    private func request(_ opcode: UInt8, _ sequence: UInt8, _ payload: [UInt8]) -> [UInt8] {
        XiaomiFrame.request(opcode, sequence: sequence, payload).encoded()
    }

    // MARK: Framing

    /// Our frames, byte for byte as the vendor app sent them [K].
    func testRequestsMatchTheCapture() {
        XCTAssertEqual(request(0x50, 0x14, XiaomiRequest.authChallenge(XiaomiCaptures.phoneChallenge)),
                       bytes("FEDCBA C4 50 0012 14 01 abb2cdc69bb454110e827441213ddc87 EF"))
        XCTAssertEqual(request(0x51, 0x15, XiaomiRequest.authConfirm), bytes("FEDCBA C4 51 0003 15 01 00 EF"))
        XCTAssertEqual(request(0x02, 0x16, XiaomiRequest.allAttributes), bytes("FEDCBA C4 02 0005 16 FFFFFFFF EF"))
        XCTAssertEqual(request(0x09, 0x17, XiaomiRequest.allAttributes), bytes("FEDCBA C4 09 0005 17 FFFFFFFF EF"))
        XCTAssertEqual(request(0x08, 0x52, XiaomiRequest.setNoiseMode(0x02)), bytes("FEDCBA C4 08 0004 52 02 04 02 EF"))
        XCTAssertEqual(request(0x08, 0x59, XiaomiRequest.setNoiseMode(0x01)), bytes("FEDCBA C4 08 0004 59 02 04 01 EF"))
        XCTAssertEqual(request(0x08, 0x5B, XiaomiRequest.setNoiseMode(0x00)), bytes("FEDCBA C4 08 0004 5B 02 04 00 EF"))
        XCTAssertEqual(request(0xF2, 0x86, XiaomiRequest.setEqualizerPreset(0x05)),
                       bytes("FEDCBA C4 F2 0005 86 03 00 07 05 EF"))
        XCTAssertEqual(request(0xF2, 0x82, XiaomiRequest.setSwitch(XiaomiConfigID.adaptiveSound, true)),
                       bytes("FEDCBA C4 F2 0005 82 03 00 29 01 EF"))
    }

    /// Our responses to the buds' half of the handshake [K].
    func testResponsesMatchTheCapture() {
        let theirChallenge = XiaomiFrame(type: 0xC0, opcode: 0x50, sequence: 0x00,
                                         payload: [0x01] + XiaomiCaptures.budsChallenge)
        XCTAssertEqual(XiaomiFrame.response(to: theirChallenge,
                                            XiaomiRequest.authChallenge(XiaomiCaptures.recordedAuth[1].response))
                        .encoded(),
                       bytes("FEDCBA 04 50 0013 00 00 01 bd8dd81133b3f22080b918f8122d9e59 EF"))
        let theirConfirm = XiaomiFrame(type: 0xC0, opcode: 0x51, sequence: 0x01, payload: [0x01, 0x00])
        XCTAssertEqual(XiaomiFrame.response(to: theirConfirm, XiaomiRequest.authConfirmResponse).encoded(),
                       bytes("FEDCBA 04 51 0003 00 01 01 EF"))
        // A notification's acknowledgement: empty, same opcode and sequence. [G K]
        let notify = XiaomiFrame(type: 0xC7, opcode: 0x0E, sequence: 0x2A, payload: [0x02, 0x04, 0x01])
        XCTAssertEqual(XiaomiFrame.response(to: notify).encoded(), bytes("FEDCBA 04 0E 0002 00 2A EF"))
    }

    func testParserReadsCapturedFrames() {
        let parser = XiaomiStreamParser()
        let frames = parser.append(bytes("FEDCBA 04 50 0013 00 14 01 25721bd38bd8685e0c96843f6ca2eb2b EF"
                                          + " FEDCBA C0 50 0012 00 01 1edd21d1aefcdfabc31ca55d806cc8aa EF"))
        XCTAssertEqual(frames, [
            XiaomiFrame(type: 0x04, opcode: 0x50, sequence: 0x14, status: 0,
                        payload: [0x01] + XiaomiCaptures.recordedAuth[0].response),
            XiaomiFrame(type: 0xC0, opcode: 0x50, sequence: 0x00, payload: [0x01] + XiaomiCaptures.budsChallenge)
        ])
        XCTAssertTrue(frames[0].isResponse)
        XCTAssertTrue(frames[1].isCommand)
        // A response with a non-zero status. [C]
        XCTAssertEqual(parser.append(bytes("FEDCBA 04 F2 0002 09 18 EF")),
                       [XiaomiFrame(type: 0x04, opcode: 0xF2, sequence: 0x18, status: 0x09)])
    }

    func testParserWaitsSkipsAndResyncs() {
        let parser = XiaomiStreamParser()
        var problems: [XiaomiStreamParser.Problem] = []
        parser.onProblem = { problems.append($0) }
        let frame = bytes("FEDCBA C7 0E 0006 03 04 00 E4 64 2D EF")
        // Byte by byte, after garbage.
        var frames: [XiaomiFrame] = []
        for byte in [0x00, 0x13] + frame { frames += parser.append([byte]) }
        XCTAssertEqual(frames, [XiaomiFrame(type: 0xC7, opcode: 0x0E, sequence: 0x03,
                                            payload: [0x04, 0x00, 0xE4, 0x64, 0x2D])])
        XCTAssertEqual(problems, [.skippedBytes(1), .skippedBytes(1)])
        // A wrong trailer drops that header and finds the next frame.
        problems.removeAll()
        let bad = bytes("FEDCBA C7 0E 0002 03 00 00")
        XCTAssertEqual(parser.append(bad + frame).count, 1)
        XCTAssertTrue(problems.contains(.badTrailer(opcode: 0x0E)))
        // A zero length can't be a frame.
        problems.removeAll()
        XCTAssertEqual(parser.append(bytes("FEDCBA 04 02 0001 00 EF") + frame).count, 1)
        XCTAssertTrue(problems.contains(.badLength(1)))
        parser.reset()
        XCTAssertEqual(parser.append(bytes("FEDC")), [])
        XCTAssertEqual(parser.append(bytes("BA C7 0E 0002 07 00 EF")).count, 1)
    }

    // MARK: Authentication

    func testAuthenticationMatchesRecordedPairs() {
        for pair in XiaomiCaptures.recordedAuth {
            XCTAssertEqual(XiaomiAuthentication.response(to: pair.challenge), pair.response)
        }
    }

    /// The first vectors of redmi-buds-linux's tests/vectors.txt (MIT), made
    /// with its own port, which was checked against the vendor library.
    func testAuthenticationMatchesReferenceVectors() {
        let vectors = [
            ("74a28a17ae6747c3b1cee8674ff49dda", "64edc22e055dc92c05941ed8a95c3652"),
            ("025e650de3d633da49c154ffe378c405", "79985a00e4d5ea795664eb3ee93c12ac"),
            ("684673e7b82f16bf2680a83bd371fb30", "694abec8474015c22a7b9f3e67dc388e"),
            ("470bb70fc183683a0c27aa5e5198b552", "49fbeac85a7a92af52cda4ac92489b9c"),
            ("ea480d773f3fa39314fbb70bf187b6b5", "24714f92e8c0555b203289c0fcfe96f6"),
            ("8a3c7c6749910eb6bdb08ec72abc5aaf", "7639d2e610fe934a8daa41e3b5f56ff1"),
            ("8c8e8d093beed2b28ec3aa8f1fead3b8", "a23354b0ba36092a30d7559c88343c8e")
        ]
        for (challenge, response) in vectors {
            XCTAssertEqual(XiaomiAuthentication.response(to: bytes(challenge)), bytes(response), challenge)
        }
    }

    func testAuthenticationTables() {
        XCTAssertEqual(XiaomiAuthentication.expTable[0], 1)
        XCTAssertEqual(XiaomiAuthentication.expTable[1], 45)
        XCTAssertEqual(XiaomiAuthentication.expTable[128], 0)  // 45^128 = 256
        XCTAssertEqual(Set(XiaomiAuthentication.expTable).count, 256)
        for value in 0..<256 {
            XCTAssertEqual(Int(XiaomiAuthentication.expTable[Int(XiaomiAuthentication.logTable[value])]), value)
        }
        // The first SAFER+ bias vector (B2) starts 46 97 B1 BA. [Bluetooth core spec]
        XCTAssertEqual(Array(XiaomiAuthentication.biases[0].prefix(4)), [0x46, 0x97, 0xB1, 0xBA])
        XCTAssertEqual(XiaomiAuthentication.plaintext,
                       bytes("11 22 33 33 22 11 11 22 33 33 22 11 11 22 33 33"))
    }

    func testRandomChallenge() {
        let one = XiaomiDeviceSession.randomChallenge()
        XCTAssertEqual(one.count, 16)
        XCTAssertNotEqual(one, XiaomiDeviceSession.randomChallenge())
    }

    // MARK: Payloads

    func testPayloads() {
        XCTAssertEqual(XiaomiRequest.setNoiseMode(XiaomiNoiseMode.off), [0x02, 0x04, 0x00])                    // [G C K]
        XCTAssertEqual(XiaomiRequest.setNoiseMode(XiaomiNoiseMode.noiseCancelling), [0x02, 0x04, 0x01])        // [G C K]
        XCTAssertEqual(XiaomiRequest.setNoiseMode(XiaomiNoiseMode.transparency), [0x02, 0x04, 0x02])           // [G C K]
        XCTAssertEqual(XiaomiRequest.setInEarDetection(true), [0x02, 0x06, 0x00])                             // [G K]
        XCTAssertEqual(XiaomiRequest.setInEarDetection(false), [0x02, 0x06, 0x01])                            // [G K]
        XCTAssertEqual(XiaomiRequest.setNoiseLevel(mode: 0x01, level: 0x02), [0x04, 0x00, 0x0B, 0x01, 0x02])  // [G K]
        XCTAssertEqual(XiaomiRequest.setNoiseLevel(mode: 0x02, level: 0x01), [0x04, 0x00, 0x0B, 0x02, 0x01])  // [G K]
        XCTAssertEqual(XiaomiRequest.setEqualizerPreset(0x06), [0x03, 0x00, 0x07, 0x06])                      // [G C K]
        XCTAssertEqual(XiaomiRequest.setSwitch(XiaomiConfigID.autoAnswer, true), [0x03, 0x00, 0x03, 0x01])    // [G K]
        XCTAssertEqual(XiaomiRequest.setSwitch(XiaomiConfigID.dualConnection, false), [0x03, 0x00, 0x04, 0x00]) // [G K]
        XCTAssertEqual(XiaomiRequest.setSwitch(XiaomiConfigID.adaptiveNoiseCancelling, true),
                       [0x03, 0x00, 0x25, 0x01])                                                               // [G]
        XCTAssertEqual(XiaomiRequest.getConfig([0x0007, 0x0029, 0x001E]), bytes("00 07 00 29 00 1E"))           // [K]
        XCTAssertEqual(XiaomiRequest.authConfirm, [0x01, 0x00])
        XCTAssertEqual(XiaomiRequest.authConfirmResponse, [0x01])
    }

    // MARK: Decoders

    func testDeviceInfoFromThe8ProCapture() {
        let attributes = XiaomiReply.attributes(XiaomiCaptures.budsPro8DeviceInfo)
        XCTAssertEqual(attributes.count, 13)
        XCTAssertEqual(String(bytes: attributes[0].value, encoding: .utf8), "vela os earbuds")
        let firmware = attributes.first { $0.type == XiaomiDeviceInfoAttribute.firmware }!
        XCTAssertEqual(XiaomiReply.firmware(firmware.value), "1.2.3.6")
        let ids = XiaomiReply.vendorProduct(attributes.first { $0.type == XiaomiDeviceInfoAttribute.vendorProduct }!.value)
        XCTAssertEqual(ids?.vendor, 0x2717)
        XCTAssertEqual(ids?.product, 0x50E3)
        let batteries = XiaomiReply.batteries(attributes.first { $0.type == XiaomiDeviceInfoAttribute.batteries }!.value)
        XCTAssertEqual(batteries?.left, HeadsetBattery(level: 100, isCharging: true))
        XCTAssertEqual(batteries?.right, HeadsetBattery(level: 100, isCharging: true))
        XCTAssertEqual(batteries?.chargingCase, HeadsetBattery(level: 50))
    }

    func testAttributesStopAtATruncatedEntry() {
        XCTAssertEqual(XiaomiReply.attributes(bytes("02 09 01 05 07 E4")), [XiaomiAttribute(type: 0x09, value: [0x01])])
        XCTAssertEqual(XiaomiReply.attributes([]), [])
        XCTAssertEqual(XiaomiReply.attributes([0x00, 0x01]), [])
    }

    func testBatteries() {
        // The status push from the capture: left 100 % charging, right 100 %, case 45 %. [K]
        let push = XiaomiReply.batteries(bytes("E4 64 2D"))
        XCTAssertEqual(push?.left, HeadsetBattery(level: 100, isCharging: true))
        XCTAssertEqual(push?.right, HeadsetBattery(level: 100))
        XCTAssertEqual(push?.chargingCase, HeadsetBattery(level: 45))
        // FF = not known: the case once the buds are out. [C K]
        let worn = XiaomiReply.batteries(bytes("61 63 FF"))
        XCTAssertEqual(worn?.left, HeadsetBattery(level: 97))
        XCTAssertEqual(worn?.right, HeadsetBattery(level: 99))
        XCTAssertNil(worn?.chargingCase)
        XCTAssertNil(XiaomiReply.batteries([0x64, 0x64]))
        XCTAssertNil(XiaomiReply.batteries(bytes("7F 64 64"))?.left, "127 % is not a level")
    }

    func testConfigs() {
        // The 8 Pro's answers: EQ preset, adaptive sound, ANC level. [K]
        XCTAssertEqual(XiaomiReply.configs(bytes("03 00 07 05  03 00 29 01  04 00 0B 01 02")), [
            XiaomiConfig(id: 0x0007, value: [0x05]),
            XiaomiConfig(id: 0x0029, value: [0x01]),
            XiaomiConfig(id: 0x000B, value: [0x01, 0x02])
        ])
        // The long form `FF <id> <len u16> <value>` is skipped. [C]
        XCTAssertEqual(XiaomiReply.configs(bytes("FF 00 34 00 02 AA BB  03 00 07 01")),
                       [XiaomiConfig(id: 0x0007, value: [0x01])])
        XCTAssertEqual(XiaomiReply.configs(bytes("05 00 07 01")), [], "truncated")
        XCTAssertEqual(XiaomiReply.configs(bytes("01 00")), [])
        XCTAssertEqual(XiaomiReply.flag([0x01]), true)
        XCTAssertEqual(XiaomiReply.flag([0x00]), false)
        XCTAssertNil(XiaomiReply.flag([0x02]))
        XCTAssertNil(XiaomiReply.flag([]))
    }

    func testFirmwareAndIDs() {
        XCTAssertEqual(XiaomiReply.firmware(bytes("12 37 12 37")), "1.2.3.7")
        XCTAssertEqual(XiaomiReply.firmware(bytes("20 22")), "2.0.2.2")
        XCTAssertNil(XiaomiReply.firmware([0x12]))
        XCTAssertNil(XiaomiReply.vendorProduct([0x27, 0x17, 0x50]))
        let play = XiaomiReply.vendorProduct(bytes("2717 509b"))
        XCTAssertEqual(play?.product, 0x509B)  // [C]
    }

    // MARK: Models

    func testModelTable() {
        let pro5 = XiaomiModelCatalog.model(bluetoothName: "Redmi Buds 5 Pro")!
        XCTAssertEqual(pro5.noiseOptions, [.noiseCancelling,
                                           HeadsetNoiseSelection(.noiseCancelling, level: .light),
                                           HeadsetNoiseSelection(.noiseCancelling, level: .medium),
                                           HeadsetNoiseSelection(.noiseCancelling, level: .deep),
                                           .transparency, .off])
        // Balanced 0, Light 1, Deep 2. [G]
        XCTAssertEqual(pro5.noiseLevelValue(.medium), 0x00)
        XCTAssertEqual(pro5.noiseLevelValue(.light), 0x01)
        XCTAssertEqual(pro5.noiseLevelValue(.deep), 0x02)
        XCTAssertNil(pro5.noiseLevelValue(.automatic))
        XCTAssertEqual(pro5.noiseLevel(forValue: 0x02), .deep)
        XCTAssertNil(pro5.noiseLevel(forValue: 0x03))
        XCTAssertEqual(pro5.transparencyStyle?.options.map { $0.value }, [0, 1, 2])
        XCTAssertEqual(pro5.transparencyStyle?.options.map { $0.id }, ["regular", "voices", "ambient"])
        XCTAssertEqual(pro5.equalizerPresets.map { $0.id }, [0, 6, 5, 1])  // [G]
        XCTAssertEqual(pro5.switches.map { $0.configID }, [0x25, 0x29, 0x03, 0x04])
        XCTAssertTrue(pro5.hasInEarDetection)
        XCTAssertEqual(pro5.configIDs, [0x07, 0x0B, 0x25, 0x29, 0x03, 0x04])

        let pro8 = XiaomiModelCatalog.model(productID: 0x50E3)!  // [K]
        XCTAssertEqual(pro8.name, "Redmi Buds 8 Pro")
        XCTAssertEqual(pro8.noiseOptions, [.noiseCancelling, .transparency, .off])
        XCTAssertNil(pro8.transparencyStyle)
        XCTAssertEqual(pro8.equalizerPresets.map { $0.id }, [0, 1, 5, 6])
        XCTAssertEqual(pro8.switches.map { $0.configID }, [0x29, 0x03, 0x04])
        XCTAssertTrue(pro8.hasInEarDetection)
        XCTAssertEqual(pro8.configIDs, [0x07, 0x29, 0x03, 0x04])

        let play = XiaomiModelCatalog.model(productID: 0x509B)!  // [C]
        XCTAssertEqual(play.name, "Redmi Buds 6 Play")
        XCTAssertEqual(play.noiseOptions, [])
        XCTAssertEqual(play.equalizerPresets.map { $0.id }, [0, 6, 5, 1, 7])
        XCTAssertFalse(play.hasInEarDetection)
        XCTAssertEqual(play.configIDs, [0x07])

        let active = XiaomiModelCatalog.model(bluetoothName: "Redmi Buds 6 Active")!
        XCTAssertEqual(active.equalizerPresets, play.equalizerPresets)
        XCTAssertEqual(active.noiseOptions, [])
    }

    func testModelLookup() {
        XCTAssertEqual(XiaomiModelCatalog.model(bluetoothName: "REDMI Buds 8 Pro")?.name, "Redmi Buds 8 Pro")
        XCTAssertEqual(XiaomiModelCatalog.model(bluetoothName: "Anna's Redmi Buds 6 Play")?.name, "Redmi Buds 6 Play")
        XCTAssertNil(XiaomiModelCatalog.model(bluetoothName: "Redmi Buds 6 Lite"))
        XCTAssertNil(XiaomiModelCatalog.model(bluetoothName: "Redmi Buds 6"))
        XCTAssertNil(XiaomiModelCatalog.model(bluetoothName: "Xiaomi Buds 5"))
        XCTAssertNil(XiaomiModelCatalog.model(productID: 0x1234))
        for model in XiaomiModelCatalog.models {
            XCTAssertEqual(XiaomiModelCatalog.model(bluetoothName: model.namePart), model)
            for id in model.productIDs { XCTAssertEqual(XiaomiModelCatalog.model(productID: id), model) }
        }
        // Setting ids are prefixed and unique.
        let ids = [XiaomiSetting.transparencyStyle, XiaomiSetting.adaptiveNoiseCancelling, XiaomiSetting.adaptiveSound,
                   XiaomiSetting.autoAnswer, XiaomiSetting.dualConnection, XiaomiSetting.inEarDetection]
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertTrue(ids.allSatisfy { $0.hasPrefix("xiaomi.") })
    }

    // MARK: Detection

    private func detect(_ name: String, _ uuids: [String] = []) -> HeadsetBrandDetector.Match? {
        HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: name, serviceUUIDs: uuids, isAudioDevice: true))
    }

    func testDetection() {
        XCTAssertEqual(detect("Buds", [XiaomiProtocol.serviceUUID.lowercased()]),
                       .init(brand: .xiaomi, evidence: .serviceUUID(XiaomiProtocol.serviceUUID)))
        for name in ["Redmi Buds 5 Pro", "REDMI Buds 8 Pro", "Redmi Buds 6 Lite", "Xiaomi Buds 5", "Anna's Redmi Buds 6"] {
            XCTAssertEqual(detect(name), .init(brand: .xiaomi, evidence: .name), name)
        }
        for name in ["Redmi Note 13", "Xiaomi 14", "Mi Smart Band", "Buds", "realme Buds Air6"] {
            XCTAssertNotEqual(detect(name)?.brand, .xiaomi, name)
        }
        XCTAssertNil(detect("Buds", [OPPOProtocol.serialPortServiceUUID]), "plain SPP is never evidence")
        XCTAssertTrue(HeadsetBrandDetector.knownServiceUUIDs.contains(XiaomiProtocol.serviceUUID))
        XCTAssertTrue(HeadsetBrand.allCases.contains(.xiaomi))
        XCTAssertEqual(HeadsetBrand.xiaomi.displayName, "Xiaomi, Redmi")
    }

    func testOtherBrandsComeFirst() {
        // Sony's service wins, as do the services of the brands before Xiaomi.
        XCTAssertEqual(detect("Redmi Buds 5 Pro", [HeadsetBrandDetector.sonyServiceUUIDs[0]])?.brand, .sony)
        XCTAssertEqual(detect("Redmi Buds 5 Pro", [NothingProtocol.serviceUUID])?.brand, .nothing)
        XCTAssertEqual(detect("Redmi Buds 5 Pro", [SamsungProtocol.serviceUUID])?.brand, .samsung)
        // The other brands' names are unchanged.
        XCTAssertEqual(detect("OnePlus Buds 4")?.brand, .oppoFamily)
        XCTAssertEqual(detect("Galaxy Buds2 Pro")?.brand, .samsung)
        // Xiaomi's service beats a name of another brand (a renamed pair).
        XCTAssertEqual(detect("Galaxy Buds2 Pro", [XiaomiProtocol.serviceUUID])?.brand, .xiaomi)
        XCTAssertEqual(XiaomiProtocol.serviceUUID, "0000FD2D-0000-1000-8000-00805F9B34FB")
    }
}
