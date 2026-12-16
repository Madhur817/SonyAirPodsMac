//
//  SoundcoreCommandTests.swift
//  HeadsetCoreTests
//
//  Soundcore framing, parser, payloads, state layouts, noise-control bytes,
//  and brand detection. Expected bytes are OpenSCQ30's test frames
//  (github.com/Oppzippy/OpenSCQ30, GPL-3.0-or-later) and the state packets
//  recorded from real devices in its tests.
//

import XCTest
@testable import HeadsetCore

final class SoundcoreFramingTests: XCTestCase {

    private func host(_ command: SoundcoreCommand, _ body: [UInt8] = []) -> [UInt8] {
        SoundcoreFrame(command: command, body: body).encoded()
    }

    // MARK: Requests (OpenSCQ30 packet tests)

    func testStateAndFirmwareRequests() {
        XCTAssertEqual(SoundcoreRequest.state().encoded(), [0x08, 0xEE, 0x00, 0x00, 0x00, 0x01, 0x01, 0x0A, 0x00, 0x02])
        XCTAssertEqual(SoundcoreRequest.firmware().encoded(), [0x08, 0xEE, 0x00, 0x00, 0x00, 0x01, 0x05, 0x0A, 0x00, 0x06])
        XCTAssertEqual(host(0x0103), [0x08, 0xEE, 0x00, 0x00, 0x00, 0x01, 0x03, 0x0A, 0x00, 0x04])
        XCTAssertEqual(host(0x0104), [0x08, 0xEE, 0x00, 0x00, 0x00, 0x01, 0x04, 0x0A, 0x00, 0x05])
    }

    func testSetSoundModes() {
        // Normal (transport, vocal, 0) and noise cancelling (outdoor, vocal, 0).
        XCTAssertEqual(SoundcoreRequest.setSoundModes([0x02, 0x00, 0x01, 0x00]).encoded(),
                       [0x08, 0xEE, 0x00, 0x00, 0x00, 0x06, 0x81, 0x0E, 0x00, 0x02, 0x00, 0x01, 0x00, 0x8E])
        XCTAssertEqual(SoundcoreRequest.setSoundModes([0x00, 0x01, 0x01, 0x00]).encoded(),
                       [0x08, 0xEE, 0x00, 0x00, 0x00, 0x06, 0x81, 0x0E, 0x00, 0x00, 0x01, 0x01, 0x00, 0x8D])
    }

    func testSetEqualizerOneChannel() {
        let presets = SoundcoreModelCatalog.commonPresets
        let signature = SoundcoreEqualizerBands.channel(preset: presets[0], bandCount: 8)
        XCTAssertEqual(SoundcoreRequest.setEqualizer(presetID: 0, channelBands: signature, channels: 1).encoded(),
                       [0x08, 0xEE, 0x00, 0x00, 0x00, 0x02, 0x81, 0x14, 0x00, 0x00, 0x00,
                        0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x4D])
        let trebleReducer = SoundcoreEqualizerBands.channel(preset: presets[21], bandCount: 8)
        XCTAssertEqual(SoundcoreRequest.setEqualizer(presetID: 0x15, channelBands: trebleReducer, channels: 1).encoded(),
                       [0x08, 0xEE, 0x00, 0x00, 0x00, 0x02, 0x81, 0x14, 0x00, 0x15, 0x00,
                        0x78, 0x78, 0x78, 0x64, 0x5A, 0x50, 0x50, 0x3C, 0xA4])
    }

    func testSetEqualizerTwoChannelsOfEightAndTen() {
        let trebleReducer = SoundcoreModelCatalog.commonPresets[21]
        let eight = SoundcoreEqualizerBands.channel(preset: trebleReducer, bandCount: 8)
        XCTAssertEqual(SoundcoreRequest.setEqualizer(presetID: 0x15, channelBands: eight, channels: 2).encoded(),
                       [0x08, 0xEE, 0x00, 0x00, 0x00, 0x02, 0x81, 0x1C, 0x00, 0x15, 0x00,
                        0x78, 0x78, 0x78, 0x64, 0x5A, 0x50, 0x50, 0x3C,
                        0x78, 0x78, 0x78, 0x64, 0x5A, 0x50, 0x50, 0x3C, 0xAE])
        // Life P3 (OpenSCQ30 a3933 test): 10 bands, the hidden two at 0 and −12 dB.
        let ten = SoundcoreEqualizerBands.channel(preset: trebleReducer, bandCount: 10)
        XCTAssertEqual(ten, [0x78, 0x78, 0x78, 0x64, 0x5A, 0x50, 0x50, 0x3C, 0x78, 0x00])
        let frame = SoundcoreRequest.setEqualizer(presetID: 0x15, channelBands: ten, channels: 2)
        XCTAssertEqual(frame.body, [0x15, 0x00] + ten + ten)
        XCTAssertEqual(frame.encoded().count, 32)
    }

    func testBandBytes() {
        XCTAssertEqual(SoundcoreEqualizerBands.byte(tenths: 0), 0x78)
        XCTAssertEqual(SoundcoreEqualizerBands.byte(tenths: -60), 0x3C)
        XCTAssertEqual(SoundcoreEqualizerBands.byte(tenths: -500), 0x00, "clamped to −12.0 dB")
        XCTAssertEqual(SoundcoreEqualizerBands.byte(tenths: 500), 0xFE, "clamped to +13.4 dB")
        XCTAssertEqual(SoundcoreEqualizerBands.tenths(byte: 0xB4), 60)
    }

    func testChecksumWraps() {
        XCTAssertEqual(SoundcoreFraming.checksum([]), 0)
        XCTAssertEqual(SoundcoreFraming.checksum([1, 2]), 3)
        XCTAssertEqual(SoundcoreFraming.checksum([0xFF, 0x02]), 0x01)
    }

    // MARK: Parser

    /// OpenSCQ30's inbound test frames: sound modes, battery levels, charging,
    /// a write acknowledgement.
    private let soundModesPush: [UInt8] = [0x09, 0xFF, 0x00, 0x00, 0x01, 0x06, 0x01, 0x0E, 0x00, 0x02, 0x02, 0x01, 0x00, 0x23]
    private let dualLevels: [UInt8] = [0x09, 0xFF, 0x00, 0x00, 0x01, 0x01, 0x03, 0x0C, 0x00, 0x03, 0x04, 0x20]
    private let singleCharging: [UInt8] = [0x09, 0xFF, 0x00, 0x00, 0x01, 0x01, 0x04, 0x0B, 0x00, 0x01, 0x1A]
    private let ack: [UInt8] = [0x09, 0xFF, 0x00, 0x00, 0x01, 0x06, 0x81, 0x0A, 0x00, 0x9A]

    func testParsesRecordedFrames() {
        let parser = SoundcoreStreamParser()
        XCTAssertEqual(parser.append(soundModesPush), [SoundcoreFrame(command: 0x0601, body: [0x02, 0x02, 0x01, 0x00], fromBuds: true)])
        XCTAssertEqual(parser.append(dualLevels), [SoundcoreFrame(command: 0x0103, body: [0x03, 0x04], fromBuds: true)])
        XCTAssertEqual(parser.append(singleCharging), [SoundcoreFrame(command: 0x0104, body: [0x01], fromBuds: true)])
        XCTAssertEqual(parser.append(ack), [SoundcoreFrame(command: 0x0681, body: [], fromBuds: true)])
        // The battery push of a real Life Q30.
        XCTAssertEqual(parser.append([0x09, 0xFF, 0x00, 0x00, 0x01, 0x01, 0x03, 0x0B, 0x00, 0x02, 0x1A]).first?.body, [0x02])
    }

    func testEncodeDecodeRoundTrip() {
        let frame = SoundcoreFrame(command: 0x0101, body: Array(0...200).map { UInt8($0) }, fromBuds: true)
        XCTAssertEqual(SoundcoreStreamParser().append(frame.encoded()), [frame])
        let fromHost = SoundcoreFrame(command: 0x0681, body: [1, 2, 3])
        XCTAssertEqual(SoundcoreStreamParser(readingFromBuds: false).append(fromHost.encoded()), [fromHost])
        XCTAssertTrue(SoundcoreStreamParser().append(fromHost.encoded()).isEmpty, "host frames aren't read as the buds'")
    }

    func testParserWaitsForSplitReads() {
        let parser = SoundcoreStreamParser()
        var frames: [SoundcoreFrame] = []
        for byte in SoundcoreRecorded.spaceA40Frame { frames += parser.append([byte]) }
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first?.body.count, 143)
        // Split inside the header and inside the length.
        let p2 = SoundcoreStreamParser()
        XCTAssertTrue(p2.append(Array(dualLevels[0..<3])).isEmpty)
        XCTAssertTrue(p2.append(Array(dualLevels[3..<8])).isEmpty)
        XCTAssertEqual(p2.append(Array(dualLevels[8...])).count, 1)
    }

    func testParserSplitsJoinedFrames() {
        let parser = SoundcoreStreamParser()
        let frames = parser.append(soundModesPush + dualLevels + ack)
        XCTAssertEqual(frames.map { $0.command }, [0x0601, 0x0103, 0x0681])
    }

    func testParserSkipsGarbageAndResyncs() {
        let parser = SoundcoreStreamParser()
        var problems: [SoundcoreStreamParser.Problem] = []
        parser.onProblem = { problems.append($0) }
        let frames = parser.append([0x00, 0x3C, 0x3E, 0x09, 0xFF] + dualLevels)
        XCTAssertEqual(frames.map { $0.command }, [0x0103])
        XCTAssertEqual(problems, [.skippedBytes(5)])
    }

    func testParserDropsBadChecksumAndKeepsTheNextFrame() {
        let parser = SoundcoreStreamParser()
        var problems: [SoundcoreStreamParser.Problem] = []
        parser.onProblem = { problems.append($0) }
        var corrupt = dualLevels
        corrupt[9] = 0x05
        let frames = parser.append(corrupt + ack)
        XCTAssertEqual(frames.map { $0.command }, [0x0681])
        XCTAssertTrue(problems.contains(.badChecksum))
    }

    func testParserDropsImpossibleLengths() {
        let parser = SoundcoreStreamParser()
        var problems: [SoundcoreStreamParser.Problem] = []
        parser.onProblem = { problems.append($0) }
        // Length 3 (shorter than the frame's own overhead), then 0xFFFF.
        let short: [UInt8] = [0x09, 0xFF, 0x00, 0x00, 0x01, 0x01, 0x03, 0x03, 0x00]
        let huge: [UInt8] = [0x09, 0xFF, 0x00, 0x00, 0x01, 0x01, 0x03, 0xFF, 0xFF]
        XCTAssertEqual(parser.append(short + huge + ack).map { $0.command }, [0x0681])
        XCTAssertTrue(problems.contains(.badLength(3)))
        XCTAssertTrue(problems.contains(.badLength(0xFFFF)))
    }

    func testNoEscapingAndHeaderBytesInsideABody() {
        // Bytes other protocols escape (3C, 3D, 3E, AA) and a full header go
        // through as they are: the length decides where the frame ends.
        let body = [0x3C, 0x3D, 0x3E, 0xAA] + SoundcoreProtocol.budsDirection
        let frame = SoundcoreFrame(command: 0x0101, body: body, fromBuds: true)
        XCTAssertEqual(frame.encoded().count, 10 + body.count)
        XCTAssertEqual(SoundcoreStreamParser().append(frame.encoded() + ack).map { $0.body }, [body, []])
    }

    func testParserKeepsAPartialHeaderAtTheEnd() {
        let parser = SoundcoreStreamParser()
        XCTAssertTrue(parser.append([0x55, 0x09, 0xFF]).isEmpty)
        XCTAssertEqual(parser.append(Array(ack[2...])).map { $0.command }, [0x0681])
    }

    func testResetDropsBufferedBytes() {
        let parser = SoundcoreStreamParser()
        _ = parser.append(Array(ack[0..<6]))
        parser.reset()
        XCTAssertTrue(parser.append(Array(ack[6...])).isEmpty)
    }

    // MARK: Replies

    func testFirmwareAndSerialReply() {
        let one = Array("02.30".utf8) + Array("30286DC893444798".utf8)
        XCTAssertEqual(SoundcoreReply.firmwareAndSerial(one)?.firmware, "02.30")
        XCTAssertEqual(SoundcoreReply.firmwareAndSerial(one)?.serial, "30286DC893444798")
        let two = Array("04.19".utf8) + Array("05.33".utf8) + Array("3936a47758470366".utf8)
        XCTAssertEqual(SoundcoreReply.firmwareAndSerial(two)?.firmware, "04.19 / 05.33")
        let same = Array("04.19".utf8) + Array("04.19".utf8) + Array("3936a47758470366".utf8)
        XCTAssertEqual(SoundcoreReply.firmwareAndSerial(same)?.firmware, "04.19")
        XCTAssertNil(SoundcoreReply.firmwareAndSerial(Array(one.dropLast())))
        XCTAssertNil(SoundcoreReply.serialNumber([UInt8](repeating: 0xFF, count: 16)))
        XCTAssertEqual(SoundcoreReply.modelNumber(fromSerial: "3936a47758470366"), "3936")
        XCTAssertNil(SoundcoreReply.modelNumber(fromSerial: "ABCD47758470366"))
    }

    func testBatteryAndChargingPushes() {
        XCTAssertEqual(SoundcoreReply.batteryLevels([3, 4, 1]), [3, 4, 1])
        XCTAssertEqual(SoundcoreReply.charging([1, 0]), [true, false])
        XCTAssertEqual(SoundcoreState.battery(3, scale: 5, charging: true), HeadsetBattery(level: 60, isCharging: true))
        XCTAssertEqual(SoundcoreState.battery(10, scale: 10, charging: false), HeadsetBattery(level: 100))
        XCTAssertNil(SoundcoreState.battery(6, scale: 5, charging: false), "beyond the scale = unknown")
    }

    // MARK: Transport

    func testServiceCandidates() {
        let vendor = "0cf12d31-fac3-4553-bd80-d6832e7b3936"
        let spp = "00001101-0000-1000-8000-00805f9b34fb"
        XCTAssertEqual(SoundcoreProtocol.serviceCandidates(listed: [spp, vendor]), [vendor.uppercased()])
        XCTAssertEqual(SoundcoreProtocol.serviceCandidates(listed: [spp]), [SoundcoreProtocol.serialPortServiceUUID])
        XCTAssertEqual(SoundcoreProtocol.serviceCandidates(listed: []), [], "the vendor UUID can't be guessed")
        XCTAssertEqual(SoundcoreProtocol.modelSuffix(ofServiceUUID: vendor), "B3936")
        XCTAssertNil(SoundcoreProtocol.modelSuffix(ofServiceUUID: spp))
        XCTAssertFalse(SoundcoreProtocol.isVendorServiceUUID("0CF12D31-FAC3-4553-BD80-D6832E7"), "prefix alone")
    }
}

final class SoundcoreModelTests: XCTestCase {

    // MARK: Recorded state packets

    func testLifeQ30Issue141() throws {
        let (model, variant, state) = try XCTUnwrap(SoundcoreModelCatalog.identify(stateBody: SoundcoreRecorded.lifeQ30))
        XCTAssertEqual(model, SoundcoreModelCatalog.lifeQ30)
        XCTAssertEqual(variant.modelID, "A3028")
        XCTAssertEqual(state.serial, "30286DC893444798")
        XCTAssertEqual(state.firmware, "04.33")
        XCTAssertEqual(state.single, HeadsetBattery(level: 100))
        XCTAssertNil(state.left)
        XCTAssertEqual(state.noiseGroup, [0, 0, 0, 0])
        XCTAssertEqual(model.noise?.selection(for: [0, 0, 0, 0]), .noiseCancelling)
        XCTAssertEqual(state.equalizerPresetID, 14)
    }

    func testLifeQ30Transparency() throws {
        let (_, _, state) = try XCTUnwrap(SoundcoreModelCatalog.identify(stateBody: SoundcoreRecorded.lifeQ30Transparency))
        XCTAssertEqual(state.serial, "3028B3BC24850E88")
        XCTAssertEqual(state.noiseGroup, [1, 1, 0, 0])
        XCTAssertEqual(SoundcoreModelCatalog.lifeQ30.noise?.selection(for: [1, 1, 0, 0]), .transparency)
    }

    func testSpaceQ45() throws {
        let (model, variant, state) = try XCTUnwrap(SoundcoreModelCatalog.identify(stateBody: SoundcoreRecorded.spaceQ45))
        XCTAssertEqual(model, SoundcoreModelCatalog.spaceQ45)
        XCTAssertEqual(variant.name, "Soundcore Space Q45")
        XCTAssertEqual(state.firmware, "02.34")
        XCTAssertEqual(state.single, HeadsetBattery(level: 60), "level only; 3 of 5")
        XCTAssertEqual(state.noiseGroup, [0x00, 0x50, 0x00, 0x01, 0x00, 0x05])
        XCTAssertEqual(model.noise?.selection(for: state.noiseGroup!), HeadsetNoiseSelection(.noiseCancelling, level: .automatic))
        XCTAssertNil(state.equalizerPresetID, "EQ not offered")
    }

    func testSpaceA40Recorded() throws {
        let (model, _, state) = try XCTUnwrap(SoundcoreModelCatalog.identify(stateBody: SoundcoreRecorded.spaceA40))
        XCTAssertEqual(model, SoundcoreModelCatalog.spaceA40)
        XCTAssertEqual(state.firmware, "04.19")
        XCTAssertEqual(state.left, HeadsetBattery(level: 100, isCharging: true))
        XCTAssertEqual(state.right, HeadsetBattery(level: 100, isCharging: true))
        XCTAssertEqual(state.chargingCase, HeadsetBattery(level: 40))
        XCTAssertEqual(state.noiseGroup, [0x02, 0x32, 0x00, 0x01, 0x00, 0x00])
        XCTAssertEqual(model.noise?.selection(for: state.noiseGroup!), .off)

        let issue157 = SoundcoreRecorded.body(SoundcoreRecorded.spaceA40Issue157Frame)
        let (_, _, other) = try XCTUnwrap(SoundcoreModelCatalog.identify(stateBody: issue157))
        XCTAssertEqual(other.firmware, "05.33")
        XCTAssertEqual(other.noiseGroup, [0x01, 0x30, 0x00, 0x00, 0x00, 0x00])
        XCTAssertNil(other.chargingCase, "0x55 is beyond the 0–10 scale: unknown")
    }

    func testLiberty4NC() throws {
        let (model, _, state) = try XCTUnwrap(SoundcoreModelCatalog.identify(stateBody: SoundcoreRecorded.liberty4NC))
        XCTAssertEqual(model, SoundcoreModelCatalog.liberty4NC)
        XCTAssertEqual(state.serial, "3947B662FDCCEEE8")
        XCTAssertEqual(state.firmware, "05.88")
        XCTAssertEqual(state.left, HeadsetBattery(level: 40))
        XCTAssertEqual(state.right, HeadsetBattery(level: 80))
        XCTAssertEqual(state.chargingCase, HeadsetBattery(level: 40))
        XCTAssertEqual(state.noiseGroup, [0x00, 0x50, 0x01, 0x00, 0x01, 0x01, 0x03])
        XCTAssertEqual(model.noise?.selection(for: state.noiseGroup!), .noiseCancelling, "manual")
    }

    func testLifeP3() throws {
        let (model, variant, state) = try XCTUnwrap(SoundcoreModelCatalog.identify(stateBody: SoundcoreRecorded.lifeP3))
        XCTAssertEqual(model, SoundcoreModelCatalog.lifeP3)
        XCTAssertEqual(variant.name, "Soundcore Life P3")
        XCTAssertEqual(state.firmware, "02.61")
        XCTAssertEqual(state.left, HeadsetBattery(level: 80))
        XCTAssertEqual(state.noiseGroup, [0, 0, 0, 10])
        XCTAssertEqual(state.equalizerPresetID, 0)
        XCTAssertEqual(state.chargingCase, HeadsetBattery(level: 0))
        // Without the optional tail there is no case battery.
        let short = Array(SoundcoreRecorded.lifeP3.prefix(120))
        XCTAssertNil(SoundcoreState(body: short, model: model)?.chargingCase)
        XCTAssertNotNil(SoundcoreState(body: short, model: model))
    }

    func testShortOrUnknownStatesMatchNothing() {
        XCTAssertNil(SoundcoreModelCatalog.identify(stateBody: Array(SoundcoreRecorded.spaceA40.prefix(100))))
        // A Liberty 4 (A3953) shares the A40's serial offset but not its number.
        var liberty4 = SoundcoreRecorded.spaceA40
        liberty4.replaceSubrange(16..<20, with: Array("3953".utf8))
        XCTAssertNil(SoundcoreModelCatalog.identify(stateBody: liberty4))
        XCTAssertNil(SoundcoreModelCatalog.identify(stateBody: []))
    }

    func testSerialBeatsThePreferredModel() throws {
        let (model, _, _) = try XCTUnwrap(SoundcoreModelCatalog.identify(stateBody: SoundcoreRecorded.liberty4NC,
                                                                         preferred: SoundcoreModelCatalog.spaceA40))
        XCTAssertEqual(model, SoundcoreModelCatalog.liberty4NC)
    }

    func testHints() {
        let hinted = SoundcoreModelCatalog.hint(name: "Kitchen", serviceUUIDs: ["0CF12D31-FAC3-4553-BD80-D6832E7B3947"])
        XCTAssertEqual(hinted?.1.modelID, "A3947")
        XCTAssertEqual(SoundcoreModelCatalog.hint(name: "soundcore life p3", serviceUUIDs: [])?.1.modelID, "A3939")
        XCTAssertNil(SoundcoreModelCatalog.hint(name: "Soundcore Liberty 4", serviceUUIDs: []), "not in the table")
        XCTAssertNil(SoundcoreModelCatalog.hint(name: "", serviceUUIDs: ["0CF12D31-FAC3-4553-BD80-D6832E7D1101"]))
    }

    // MARK: Noise-control bytes

    func testBasicLayout() {
        let noise = SoundcoreModelCatalog.lifeQ30.noise!
        XCTAssertEqual(noise.options, [.off, .transparency, .noiseCancelling])
        XCTAssertEqual(noise.writes(from: [0, 2, 1, 0], to: .off), [[2, 2, 1, 0]], "only byte 0 changes")
        XCTAssertEqual(noise.writes(from: [2, 2, 1, 0], to: .noiseCancelling), [[0, 2, 1, 0]])
        XCTAssertEqual(noise.writes(from: [2, 2, 1, 0], to: HeadsetNoiseSelection(.noiseCancelling, level: .deep)), [],
                       "not offered")
        XCTAssertEqual(noise.writes(from: [2, 2, 1], to: .off), [], "wrong group length")
        XCTAssertNil(noise.selection(for: [3, 0, 0, 0]))
    }

    func testSpaceA40Levels() {
        let noise = SoundcoreModelCatalog.spaceA40.noise!
        XCTAssertEqual(noise.options.count, 7)
        XCTAssertEqual(noise.noiseCancellingLevelsForTest, [.light, .medium, .deep, .automatic])
        let normal: [UInt8] = [0x02, 0x32, 0x00, 0x01, 0x00, 0x00]
        XCTAssertEqual(noise.writes(from: normal, to: HeadsetNoiseSelection(.noiseCancelling, level: .light)),
                       [[0x00, 0x12, 0x00, 0x00, 0x00, 0x00]], "manual, weak; adaptive nibble kept")
        XCTAssertEqual(noise.writes(from: normal, to: HeadsetNoiseSelection(.noiseCancelling, level: .automatic)),
                       [[0x00, 0x32, 0x00, 0x01, 0x00, 0x00]])
        XCTAssertEqual(noise.writes(from: normal, to: .noiseCancelling), [[0x00, 0x32, 0x00, 0x00, 0x00, 0x00]],
                       "plain = manual at the current strength")
        XCTAssertEqual(noise.selection(for: [0x00, 0x22, 0x00, 0x00, 0x00, 0x00]), HeadsetNoiseSelection(.noiseCancelling, level: .medium))
        XCTAssertEqual(noise.selection(for: [0x00, 0x72, 0x00, 0x00, 0x00, 0x00]), .noiseCancelling, "unnamed strength")
        XCTAssertEqual(noise.selection(for: [0x01, 0x30, 0x00, 0x00, 0x00, 0x00]), .transparency)
    }

    func testEnforcedModelsChangeTheSubModeInASecondStep() {
        let noise = SoundcoreModelCatalog.spaceQ45.noise!
        XCTAssertEqual(noise.options, [.off, .transparency, .noiseCancelling, HeadsetNoiseSelection(.noiseCancelling, level: .automatic)])
        let adaptive: [UInt8] = [0x00, 0x50, 0x00, 0x01, 0x00, 0x05]
        let transparency: [UInt8] = [0x01, 0x50, 0x00, 0x01, 0x00, 0x05]
        XCTAssertEqual(noise.writes(from: adaptive, to: .transparency), [transparency])
        XCTAssertEqual(noise.writes(from: transparency, to: .noiseCancelling),
                       [[0x00, 0x50, 0x00, 0x01, 0x00, 0x05], [0x00, 0x50, 0x00, 0x00, 0x00, 0x05]])
        XCTAssertEqual(noise.writes(from: transparency, to: HeadsetNoiseSelection(.noiseCancelling, level: .automatic)),
                       [[0x00, 0x50, 0x00, 0x01, 0x00, 0x05]], "sub-mode already right: one step")
        XCTAssertEqual(noise.writes(from: adaptive, to: .noiseCancelling), [[0x00, 0x50, 0x00, 0x00, 0x00, 0x05]],
                       "already noise cancelling: one step")
    }

    func testLiberty4NCTransportShowsAsNoiseCancelling() {
        let noise = SoundcoreModelCatalog.liberty4NC.noise!
        XCTAssertEqual(noise.selection(for: [0x00, 0x50, 0x01, 0x02, 0x01, 0x01, 0x03]), .noiseCancelling)
        XCTAssertEqual(noise.selection(for: [0x00, 0x50, 0x01, 0x01, 0x01, 0x01, 0x03]), HeadsetNoiseSelection(.noiseCancelling, level: .automatic))
        XCTAssertEqual(noise.selection(for: [0x02, 0x50, 0x01, 0x01, 0x01, 0x01, 0x03]), .off)
    }

    func testEqualizerOnlyWherePlainWrite() {
        XCTAssertNotNil(SoundcoreModelCatalog.lifeQ30.equalizer)
        XCTAssertNotNil(SoundcoreModelCatalog.lifeP3.equalizer)
        XCTAssertNil(SoundcoreModelCatalog.spaceQ45.equalizer)
        XCTAssertNil(SoundcoreModelCatalog.spaceA40.equalizer)
        XCTAssertNil(SoundcoreModelCatalog.liberty4NC.equalizer)
        XCTAssertEqual(SoundcoreModelCatalog.commonPresets.map { Int($0.id) }, Array(0...21))
        XCTAssertTrue(SoundcoreModelCatalog.commonPresets.allSatisfy { $0.bands.count == 8 })
    }
}

final class SoundcoreDetectionTests: XCTestCase {

    func testVendorServiceUUIDWins() {
        let device = HeadsetDeviceInfo(name: "Kitchen speaker",
                                       serviceUUIDs: ["00001101-0000-1000-8000-00805F9B34FB",
                                                      "0cf12d31-fac3-4553-bd80-d6832e7b3936"])
        XCTAssertEqual(HeadsetBrandDetector.detect(device),
                       .init(brand: .soundcore, evidence: .serviceUUID("0CF12D31-FAC3-4553-BD80-D6832E7B3936")))
    }

    func testSonyAndOPPOServicesStillWin() {
        let sony = HeadsetDeviceInfo(name: "Soundcore Life Q30",
                                     serviceUUIDs: ["956C7B26-D49A-4BA8-B03F-B17D393CB6E2", "0CF12D31-FAC3-4553-BD80-D6832E7B3028"])
        XCTAssertEqual(HeadsetBrandDetector.detect(sony)?.brand, .sony)
        let oppo = HeadsetDeviceInfo(name: "Soundcore", serviceUUIDs: ["0000079A-D102-11E1-9B23-00025B00A5A5"])
        XCTAssertEqual(HeadsetBrandDetector.detect(oppo)?.brand, .oppoFamily)
    }

    func testSoundcoreUUIDBeatsAnotherBrandsName() {
        let device = HeadsetDeviceInfo(name: "OnePlus Buds", serviceUUIDs: ["0CF12D31-FAC3-4553-BD80-D6832E7B3947"])
        XCTAssertEqual(HeadsetBrandDetector.detect(device)?.brand, .soundcore)
    }

    func testPlainSPPIsNotEvidence() {
        let device = HeadsetDeviceInfo(name: "Headphones", serviceUUIDs: ["00001101-0000-1000-8000-00805F9B34FB"])
        XCTAssertNil(HeadsetBrandDetector.detect(device))
    }

    func testNameFallbacks() {
        for name in ["Soundcore Liberty 4 NC", "soundcore Space A40", "Anker Soundcore Life Q30",
                     "Liberty 4 NC", "Space Q45", "Life Q30", "Life P3", "Life Note 3", "Liberty Air 2 Pro"] {
            XCTAssertEqual(HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: name)),
                           .init(brand: .soundcore, evidence: .name), name)
        }
        for name in ["Life", "Lifestyle buds", "Space Bar", "Liberty", "WH-1000XM5", "MySoundcoreless"] {
            XCTAssertNotEqual(HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: name))?.brand, .soundcore, name)
        }
        XCTAssertEqual(HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: "WH-1000XM5"))?.brand, .sony)
        XCTAssertEqual(HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: "OnePlus Buds 4"))?.brand, .oppoFamily)
    }

    func testBrandDisplayName() {
        XCTAssertEqual(HeadsetBrand.soundcore.displayName, "Soundcore")
        XCTAssertTrue(HeadsetBrand.allCases.contains(.soundcore))
    }
}

private extension SoundcoreNoiseLayout {
    var noiseCancellingLevelsForTest: [HeadsetNoiseLevel] {
        HeadsetNoiseControlState(options: options, current: nil).noiseCancellingLevels
    }
}
