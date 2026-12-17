//
//  XiaomiDeviceSessionTests.swift
//  HeadsetCoreTests
//
//  XiaomiDeviceSession against FakeXiaomiBuds: the handshake, model lookup,
//  status, pushes, writes and their read-back, queued intents and the HUD's
//  ready moment.
//

import XCTest
@testable import HeadsetCore

final class XiaomiDeviceSessionTests: XCTestCase {

    private var buds: FakeXiaomiBuds!
    private var scheduler: HeadsetManualScheduler!
    private var session: XiaomiDeviceSession!
    private var readyCount = 0
    private var logLines: [String] = []

    private func make(_ config: FakeXiaomiBuds.Config = .init(),
                      timing: XiaomiDeviceSession.Timing = .init(),
                      challenge: [UInt8] = XiaomiCaptures.phoneChallenge) {
        buds = FakeXiaomiBuds(config)
        scheduler = HeadsetManualScheduler()
        session = XiaomiDeviceSession(deviceName: config.deviceName, transport: buds, scheduler: scheduler,
                                      timing: timing, makeChallenge: { challenge })
        buds.session = session
        readyCount = 0
        logLines = []
        session.onReady = { [unowned self] in self.readyCount += 1 }
        session.log = { [unowned self] in self.logLines.append($0) }
    }

    private func connect(_ config: FakeXiaomiBuds.Config = .init(), timing: XiaomiDeviceSession.Timing = .init()) {
        make(config, timing: timing)
        buds.connect()
        buds.run()
    }

    private var snapshot: HeadsetSnapshot { session.snapshot }

    private func extra(_ id: String) -> HeadsetSettingValue? {
        snapshot.extras.first { $0.id == id }?.value
    }

    private func config(_ change: (inout FakeXiaomiBuds.Config) -> Void) -> FakeXiaomiBuds.Config {
        var config = FakeXiaomiBuds.Config()
        change(&config)
        return config
    }

    // MARK: Handshake

    func testHandshakeAndStatusBudsPro5() {
        connect()
        XCTAssertEqual(buds.requestOpcodes(), [0x50, 0x51, 0x02, 0x09, 0xF3])
        XCTAssertEqual(buds.requests.map { $0.sequence }, [0, 1, 2, 3, 4])
        XCTAssertEqual(buds.sent(0x50).first?.payload, [0x01] + XiaomiCaptures.phoneChallenge)
        XCTAssertEqual(buds.sent(0x51).first?.payload, [0x01, 0x00])
        XCTAssertEqual(buds.sent(0x02).first?.payload, [0xFF, 0xFF, 0xFF, 0xFF])
        XCTAssertEqual(buds.sent(0xF3).first?.payload, XiaomiRequest.getConfig([0x07, 0x0B, 0x25, 0x29, 0x03, 0x04]))
        // Our half of the buds' handshake, answered with the recorded response.
        XCTAssertEqual(buds.sessionAnsweredChallenge, true)
        XCTAssertEqual(buds.responses.map { $0.opcode }, [0x50, 0x51])
        XCTAssertEqual(buds.responses.last?.payload, [0x01])
        XCTAssertFalse(logLines.contains { $0.contains("differs") })

        XCTAssertTrue(snapshot.isHandshakeComplete)
        XCTAssertFalse(snapshot.isConnecting)
        XCTAssertEqual(snapshot.brand, .xiaomi)
        XCTAssertEqual(snapshot.modelName, "Redmi Buds 5 Pro")
        XCTAssertEqual(snapshot.form, .earbuds)
        XCTAssertEqual(snapshot.batteries.left, HeadsetBattery(level: 90))
        XCTAssertEqual(snapshot.batteries.right, HeadsetBattery(level: 85, isCharging: true))
        XCTAssertEqual(snapshot.batteries.chargingCase, HeadsetBattery(level: 64))
        XCTAssertNil(snapshot.batteries.single)
        XCTAssertEqual(snapshot.firmwareVersion, "1.2.3.6")
        XCTAssertEqual(snapshot.noiseControl?.current, .off)
        XCTAssertEqual(snapshot.noiseControl?.modes, [.noiseCancelling, .transparency, .off])
        XCTAssertEqual(snapshot.noiseControl?.noiseCancellingLevels, [.light, .medium, .deep])
        XCTAssertEqual(snapshot.equalizer?.currentID, 5)
        XCTAssertEqual(snapshot.equalizer?.currentPreset?.name, "Enhance Bass")
        XCTAssertNil(snapshot.wear, "wearing status needs a capture")
        XCTAssertEqual(snapshot.extras.map { $0.id }, [XiaomiSetting.adaptiveNoiseCancelling, XiaomiSetting.adaptiveSound,
                                                       XiaomiSetting.autoAnswer, XiaomiSetting.dualConnection,
                                                       XiaomiSetting.inEarDetection])
        XCTAssertEqual(extra(XiaomiSetting.adaptiveNoiseCancelling), .toggle(true))
        XCTAssertEqual(extra(XiaomiSetting.adaptiveSound), .toggle(false))
        XCTAssertEqual(extra(XiaomiSetting.autoAnswer), .toggle(true))
        XCTAssertEqual(extra(XiaomiSetting.dualConnection), .toggle(false))
        XCTAssertEqual(extra(XiaomiSetting.inEarDetection), .toggle(true))
        XCTAssertEqual(snapshot.extras.first { $0.id == XiaomiSetting.autoAnswer }?.page, .voice)
        XCTAssertEqual(snapshot.extras.first { $0.id == XiaomiSetting.inEarDetection }?.page, .controls)
        XCTAssertEqual(readyCount, 1)
    }

    func testNameShowsTheControlsBeforeTheHandshake() {
        make()
        XCTAssertEqual(snapshot.modelName, "Redmi Buds 5 Pro")
        XCTAssertNotNil(snapshot.noiseControl)
        XCTAssertNil(snapshot.noiseControl?.current)
        XCTAssertEqual(snapshot.equalizer?.presets.count, 4)
        XCTAssertEqual(snapshot.extras, [], "extras appear once reported")
    }

    func testHandshakeCompletesWhenTheBudsDontChallengeBack() {
        connect(config { $0.challengesBack = false })
        XCTAssertEqual(buds.requestOpcodes(), [0x50, 0x51])
        XCTAssertFalse(snapshot.isHandshakeComplete)
        XCTAssertEqual(scheduler.activeDelays, [1.5])
        scheduler.fire(delay: 1.5)
        buds.run()
        XCTAssertTrue(snapshot.isHandshakeComplete)
        XCTAssertEqual(buds.requestOpcodes(), [0x50, 0x51, 0x02, 0x09, 0xF3])
        XCTAssertNil(buds.sessionAnsweredChallenge)
    }

    func testBudsConfirmingTwiceCompletesOnce() {
        connect()
        let before = buds.requests.count
        buds.inject(buds.command(XiaomiFrameType.budsRequest, 0x51, [0x01, 0x00]))
        buds.run()
        XCTAssertEqual(buds.requests.count, before, "no second status read")
        XCTAssertEqual(buds.responses.last?.opcode, 0x51)
    }

    func testNoAnswerToTheChallenge() {
        connect(config { $0.answersAuth = false })
        scheduler.fire(delay: 1.0)
        scheduler.fire(delay: 1.0)
        XCTAssertEqual(buds.sent(0x50).count, 2, "one retry")
        XCTAssertEqual(buds.sent(0x50).map { $0.sequence }, [0, 0], "a retry keeps its sequence")
        XCTAssertFalse(snapshot.isHandshakeComplete)
        XCTAssertFalse(snapshot.isConnecting)
        XCTAssertNotNil(snapshot.lastError)
        XCTAssertEqual(buds.requestOpcodes(), [0x50, 0x50])
        XCTAssertEqual(readyCount, 0)
    }

    func testAnAnswerWeDontRecognizeIsLoggedButAccepted() {
        make(challenge: [UInt8](repeating: 0x42, count: 16))
        buds.connect()
        buds.run()
        XCTAssertTrue(logLines.contains { $0.contains("differs") })
        XCTAssertTrue(snapshot.isHandshakeComplete)
    }

    func testSettleDelay() {
        var timing = XiaomiDeviceSession.Timing()
        timing.settleDelay = 0.3
        connect(timing: timing)
        XCTAssertEqual(buds.requestOpcodes(), [])
        XCTAssertTrue(snapshot.isConnecting)
        scheduler.fire(delay: 0.3)
        buds.run()
        XCTAssertTrue(snapshot.isHandshakeComplete)
    }

    func testLiveTiming() {
        let live = XiaomiDeviceSession.Timing.live
        XCTAssertEqual(live.settleDelay, 0.3)
        XCTAssertEqual(live.refreshInterval, 300)
        XCTAssertEqual(live.replyTimeout, 1.0)
        XCTAssertEqual(live.maxRetries, 2)
    }

    func testDriverIdentity() {
        make()
        XCTAssertEqual(session.brand, .xiaomi)
        XCTAssertEqual(session.transportKind, .rfcomm(serviceUUIDs: [XiaomiProtocol.serviceUUID]))
    }

    // MARK: Models

    func testBudsPro8ByProductID() {
        connect(config {
            $0.deviceName = "My buds"
            $0.productID = 0x50E3
        })
        XCTAssertEqual(snapshot.modelName, "Redmi Buds 8 Pro")
        XCTAssertEqual(buds.requestOpcodes(), [0x50, 0x51, 0x02, 0x09, 0xF3])
        XCTAssertEqual(buds.sent(0xF3).first?.payload, XiaomiRequest.getConfig([0x07, 0x29, 0x03, 0x04]))
        XCTAssertEqual(snapshot.noiseControl?.options, [.noiseCancelling, .transparency, .off])
        XCTAssertEqual(snapshot.noiseControl?.current, .off)
        XCTAssertEqual(snapshot.equalizer?.presets.map { $0.id }, [0, 1, 5, 6])
        XCTAssertEqual(snapshot.extras.map { $0.id }, [XiaomiSetting.adaptiveSound, XiaomiSetting.autoAnswer,
                                                       XiaomiSetting.dualConnection, XiaomiSetting.inEarDetection])
    }

    func testProductIDBeatsTheName() {
        connect(config { $0.productID = 0x509B })
        XCTAssertEqual(snapshot.modelName, "Redmi Buds 6 Play")
        XCTAssertNil(snapshot.noiseControl)
        XCTAssertEqual(snapshot.equalizer?.presets.map { $0.id }, [0, 6, 5, 1, 7])
        XCTAssertEqual(snapshot.equalizer?.currentID, 5)
        XCTAssertEqual(snapshot.extras, [], "the 5 Pro's switches went with the name")
        XCTAssertEqual(readyCount, 1)
    }

    func testUnknownModelGetsBatteryOnly() {
        connect(config {
            $0.deviceName = "Xiaomi Buds 5"
            $0.productID = 0x1234
        })
        XCTAssertNil(snapshot.modelName)
        XCTAssertNil(snapshot.noiseControl)
        XCTAssertNil(snapshot.equalizer)
        XCTAssertEqual(snapshot.extras, [])
        XCTAssertEqual(snapshot.batteries.left?.level, 90)
        XCTAssertEqual(snapshot.firmwareVersion, "1.2.3.6")
        XCTAssertEqual(buds.requestOpcodes(), [0x50, 0x51, 0x02])
        XCTAssertEqual(readyCount, 1)
        session.setEqualizerPreset(id: 1)
        session.setNoiseControl(.transparency)
        session.set(settingID: XiaomiSetting.adaptiveSound, value: .toggle(true))
        buds.run()
        XCTAssertEqual(buds.requestOpcodes(), [0x50, 0x51, 0x02], "nothing is guessed")
    }

    // MARK: Pushes

    func testBatteryPushIsAcknowledged() {
        connect()
        buds.pushBatteries([0x64, 0xE4, 0xFF])
        buds.run()
        XCTAssertEqual(snapshot.batteries.left, HeadsetBattery(level: 100))
        XCTAssertEqual(snapshot.batteries.right, HeadsetBattery(level: 100, isCharging: true))
        XCTAssertNil(snapshot.batteries.chargingCase, "FF: the case isn't known once the buds are out")
        let ack = buds.responses.last!
        XCTAssertEqual(ack.opcode, 0x0E)
        XCTAssertEqual(ack.payload, [])
        XCTAssertEqual(ack.sequence, 0x02, "the push's own sequence (the buds sent 50 and 51 before)")
    }

    func testNoisePushes() {
        connect()
        buds.pushNoiseMode(0x01)
        buds.run()
        XCTAssertEqual(snapshot.noiseControl?.current, .noiseCancelling, "no level reported yet")
        buds.pushNoiseLevel(mode: 0x01, level: 0x02)
        buds.run()
        XCTAssertEqual(snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .deep))
        XCTAssertEqual(buds.responses.suffix(2).map { $0.opcode }, [0x0E, 0xF4])
        buds.pushNoiseMode(0x02)
        buds.run()
        XCTAssertEqual(snapshot.noiseControl?.current, .transparency)
        // Back to noise cancelling: the level the buds last reported.
        buds.pushNoiseMode(0x01)
        buds.run()
        XCTAssertEqual(snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .deep))
        buds.pushNoiseMode(0x03)
        buds.run()
        XCTAssertEqual(snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .deep),
                       "an unknown mode is ignored")
    }

    func testUnhandledNotificationIsAcknowledged() {
        connect()
        buds.inject(buds.command(XiaomiFrameType.budsNotify, 0x07, [0x02, 0x02, 0x00]))
        buds.run()
        XCTAssertEqual(buds.responses.last, XiaomiFrame(type: 0x04, opcode: 0x07, sequence: 0x02))
        // An unknown request is not answered (we don't know what it wants).
        let count = buds.responses.count
        buds.inject(buds.command(XiaomiFrameType.budsRequest, 0x42, [0x01]))
        buds.run()
        XCTAssertEqual(buds.responses.count, count)
    }

    func testStrayAndShortFramesAreHarmless() {
        connect()
        buds.inject(XiaomiFrame(type: 0x04, opcode: 0x02, sequence: 0x77, payload: [0x04, 0x07, 0x01]).encoded())
        buds.inject(buds.command(XiaomiFrameType.budsNotify, 0x0E, [0x05, 0x00, 0x10]))
        buds.inject(buds.command(XiaomiFrameType.budsNotify, 0xF4, [0x04, 0x00, 0x0B]))
        buds.inject(buds.command(XiaomiFrameType.budsRequest, 0x50, [0x01, 0x02]))
        buds.inject([0x00, 0xFE, 0xDC, 0xBA])
        buds.run()
        XCTAssertEqual(snapshot.batteries.left?.level, 90)
        XCTAssertEqual(snapshot.noiseControl?.current, .off)
    }

    // MARK: Noise control

    func testNoiseModeWriteAndReadBack() {
        connect()
        let before = buds.requests.count
        session.setNoiseControl(.transparency)
        XCTAssertEqual(snapshot.noiseControl?.current, .transparency, "shown at once")
        buds.run()
        let sent = Array(buds.requests.dropFirst(before))
        XCTAssertEqual(sent.map { $0.opcode }, [0x08, 0x09])
        XCTAssertEqual(sent.first?.payload, [0x02, 0x04, 0x02])
        XCTAssertEqual(buds.config.noiseMode, 0x02)
        XCTAssertEqual(snapshot.noiseControl?.current, .transparency)
        XCTAssertNil(snapshot.lastError)
    }

    func testNoiseLevelWrite() {
        connect()
        let before = buds.requests.count
        session.setNoiseControl(HeadsetNoiseSelection(.noiseCancelling, level: .light))
        buds.run()
        let sent = Array(buds.requests.dropFirst(before))
        XCTAssertEqual(sent.map { $0.opcode }, [0x08, 0xF2, 0xF3, 0x09])
        XCTAssertEqual(sent[0].payload, [0x02, 0x04, 0x01], "the mode first: it resets the level")
        XCTAssertEqual(sent[1].payload, [0x04, 0x00, 0x0B, 0x01, 0x01])
        XCTAssertEqual(sent[2].payload, [0x00, 0x0B])
        XCTAssertEqual(buds.config.levels[0x01], 0x01)
        XCTAssertEqual(snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .light))
    }

    func testPlainNoiseCancellingShowsTheLastLevel() {
        connect()
        buds.pushNoiseLevel(mode: 0x01, level: 0x00)
        buds.run()
        buds.pushNoiseMode(0x00)
        buds.run()
        let before = buds.requests.count
        session.setNoiseControl(.noiseCancelling)
        XCTAssertEqual(snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .medium))
        buds.run()
        XCTAssertEqual(buds.requests.dropFirst(before).map { $0.opcode }, [0x08, 0x09], "mode only")
        XCTAssertEqual(snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .medium))
    }

    func testRefusalRevertsAndExplains() {
        connect(config { $0.refusesNoiseModes = true })
        session.setNoiseControl(.transparency)
        buds.run()
        XCTAssertEqual(snapshot.noiseControl?.current, .off)
        XCTAssertNotNil(snapshot.lastError)
    }

    func testIgnoredWriteIsCorrectedByTheReadBack() {
        connect(config { $0.ignoresWrites = true })
        session.setNoiseControl(.transparency)
        buds.run()
        XCTAssertEqual(snapshot.noiseControl?.current, .off)
    }

    func testStaleReportDuringAWriteIsHeldThenReadBack() {
        connect(config { $0.silentOpcodes = [0x08] })
        session.setNoiseControl(.noiseCancelling)
        buds.inject(buds.command(XiaomiFrameType.budsNotify, 0x0E, [0x02, 0x04, 0x00]))
        buds.run()
        XCTAssertEqual(snapshot.noiseControl?.current, .noiseCancelling, "the push predates the change")
        scheduler.fire(delay: 1.0)
        scheduler.fire(delay: 1.0)
        scheduler.fire(delay: 1.0)
        buds.run()
        XCTAssertEqual(buds.sent(0x08).count, 3, "sent, then two retries")
        XCTAssertEqual(buds.requestOpcodes().last, 0x09, "then read back")
        XCTAssertEqual(snapshot.noiseControl?.current, .off, "the buds never switched")
    }

    func testOneRequestInFlight() {
        connect(config { $0.silentOpcodes = [0x08] })
        let before = buds.requests.count
        session.setNoiseControl(.transparency)
        session.setEqualizerPreset(id: 1)
        XCTAssertEqual(buds.requests.count, before + 1)
        scheduler.fire(delay: 1.0)
        scheduler.fire(delay: 1.0)
        scheduler.fire(delay: 1.0)
        buds.run()
        XCTAssertEqual(buds.requests.dropFirst(before).map { $0.opcode }, [0x08, 0x08, 0x08, 0xF2, 0x09, 0xF3])
    }

    func testOptionNotOfferedIsIgnored() {
        connect(config { $0.productID = 0x50E3 })
        let before = buds.requests.count
        session.setNoiseControl(HeadsetNoiseSelection(.noiseCancelling, level: .deep))
        session.setNoiseControl(.adaptive)
        buds.run()
        XCTAssertEqual(buds.requests.count, before)
    }

    // MARK: EQ and extras

    func testEqualizerPreset() {
        connect()
        let before = buds.requests.count
        session.setEqualizerPreset(id: 6)
        XCTAssertEqual(snapshot.equalizer?.currentID, 6)
        buds.run()
        let sent = Array(buds.requests.dropFirst(before))
        XCTAssertEqual(sent.map { $0.opcode }, [0xF2, 0xF3])
        XCTAssertEqual(sent[0].payload, [0x03, 0x00, 0x07, 0x06])
        XCTAssertEqual(sent[1].payload, [0x00, 0x07])
        XCTAssertEqual(buds.config.configs[0x0007], [0x06])
        XCTAssertEqual(snapshot.equalizer?.currentID, 6)
    }

    func testCustomPresetShowsAsCustom() {
        connect(config { $0.configs[0x0007] = [0x0A] })
        XCTAssertEqual(snapshot.equalizer?.currentID, 10)
        XCTAssertNil(snapshot.equalizer?.currentPreset)
    }

    func testSwitches() {
        connect()
        session.set(settingID: XiaomiSetting.adaptiveSound, value: .toggle(true))
        XCTAssertEqual(extra(XiaomiSetting.adaptiveSound), .toggle(true))
        buds.run()
        XCTAssertEqual(buds.sent(0xF2).last?.payload, [0x03, 0x00, 0x29, 0x01])
        XCTAssertEqual(buds.sent(0xF3).last?.payload, [0x00, 0x29])
        XCTAssertEqual(extra(XiaomiSetting.adaptiveSound), .toggle(true))
        session.set(settingID: XiaomiSetting.dualConnection, value: .toggle(true))
        session.set(settingID: XiaomiSetting.autoAnswer, value: .toggle(false))
        session.set(settingID: XiaomiSetting.adaptiveNoiseCancelling, value: .toggle(false))
        buds.run()
        XCTAssertEqual(buds.config.configs[0x0004], [0x01])
        XCTAssertEqual(buds.config.configs[0x0003], [0x00])
        XCTAssertEqual(buds.config.configs[0x0025], [0x00])
        XCTAssertEqual(extra(XiaomiSetting.dualConnection), .toggle(true))
        XCTAssertEqual(extra(XiaomiSetting.autoAnswer), .toggle(false))
    }

    func testRefusedSettingIsReadBack() {
        connect(config { $0.refusedConfigIDs = [0x0029] })
        session.set(settingID: XiaomiSetting.adaptiveSound, value: .toggle(true))
        buds.run()
        XCTAssertNotNil(snapshot.lastError)
        XCTAssertEqual(extra(XiaomiSetting.adaptiveSound), .toggle(false))
    }

    func testInEarDetection() {
        connect()
        session.set(settingID: XiaomiSetting.inEarDetection, value: .toggle(false))
        buds.run()
        XCTAssertEqual(buds.sent(0x08).last?.payload, [0x02, 0x06, 0x01])
        XCTAssertEqual(buds.requestOpcodes().last, 0x09)
        XCTAssertEqual(buds.config.inEarDetection, 0x01)
        XCTAssertEqual(extra(XiaomiSetting.inEarDetection), .toggle(false))
        XCTAssertEqual(snapshot.noiseControl?.current, .off, "a non-noise write leaves the mode alone")
    }

    func testTransparencyStyle() {
        connect()
        XCTAssertNil(extra(XiaomiSetting.transparencyStyle), "not reported while noise cancelling is off")
        buds.pushNoiseLevel(mode: 0x02, level: 0x01)
        buds.run()
        guard case .choice(let id, let options)? = extra(XiaomiSetting.transparencyStyle) else {
            return XCTFail("no transparency style")
        }
        XCTAssertEqual(id, "voices")
        XCTAssertEqual(options.map { $0.id }, ["regular", "voices", "ambient"])
        XCTAssertEqual(snapshot.noiseControl?.current, .transparency)
        XCTAssertEqual(snapshot.extras.first?.page, .sound)
        session.set(settingID: XiaomiSetting.transparencyStyle, value: .choice(id: "ambient", options: options))
        buds.run()
        XCTAssertEqual(buds.sent(0xF2).last?.payload, [0x04, 0x00, 0x0B, 0x02, 0x02])
        XCTAssertEqual(buds.config.levels[0x02], 0x02)
        guard case .choice(let after, _)? = extra(XiaomiSetting.transparencyStyle) else { return XCTFail() }
        XCTAssertEqual(after, "ambient")
        XCTAssertEqual(snapshot.noiseControl?.current, .transparency)
        let count = buds.requests.count
        session.set(settingID: XiaomiSetting.transparencyStyle, value: .choice(id: "loud", options: options))
        buds.run()
        XCTAssertEqual(buds.requests.count, count, "an unknown option isn't sent")
    }

    func testSettingNotOfferedIsIgnored() {
        connect(config { $0.productID = 0x50E3 })
        let before = buds.requests.count
        session.set(settingID: XiaomiSetting.adaptiveNoiseCancelling, value: .toggle(true))
        session.set(settingID: XiaomiSetting.transparencyStyle, value: .choice(id: "regular", options: []))
        session.set(settingID: XiaomiSetting.adaptiveSound, value: .level(1, range: 0...1))
        session.set(settingID: "sony.dsee", value: .toggle(true))
        buds.run()
        XCTAssertEqual(buds.requests.count, before)
    }

    // MARK: Channel

    func testIntentsQueueWhileClosedAndGoOutAfterTheHandshake() {
        make()
        session.setNoiseControl(.transparency)
        session.setEqualizerPreset(id: 1)
        session.setEqualizerPreset(id: 6)
        session.set(settingID: XiaomiSetting.adaptiveSound, value: .toggle(true))
        session.refreshStatus()
        XCTAssertEqual(session.queuedIntents.map { $0.coalescingKey },
                       ["noise", "equalizer", "setting." + XiaomiSetting.adaptiveSound, "refresh"])
        XCTAssertEqual(buds.openCalls, 1)
        XCTAssertTrue(snapshot.isConnecting)
        buds.run()
        XCTAssertEqual(session.queuedIntents, [])
        XCTAssertEqual(buds.config.noiseMode, 0x02)
        XCTAssertEqual(buds.config.configs[0x0007], [0x06])
        XCTAssertEqual(buds.config.configs[0x0029], [0x01])
        XCTAssertEqual(snapshot.noiseControl?.current, .transparency)
        XCTAssertEqual(snapshot.equalizer?.currentID, 6)
        XCTAssertEqual(buds.sent(0x02).count, 1, "the refresh is the handshake's own status read")
    }

    func testCloseRequeuesAnUnansweredNoiseChange() {
        connect(config { $0.silentOpcodes = [0x08] })
        session.setNoiseControl(.transparency)
        buds.close()
        XCTAssertEqual(session.queuedIntents, [.setNoiseControl(.transparency)])
        XCTAssertFalse(snapshot.isChannelOpen)
        XCTAssertFalse(snapshot.isHandshakeComplete)
        buds.config.silentOpcodes = []
        buds.connect()
        buds.run()
        XCTAssertEqual(buds.config.noiseMode, 0x02)
        XCTAssertEqual(buds.sent(0x50).count, 2, "a new handshake")
    }

    func testFailedOpenDropsQueuedIntents() {
        make()
        buds.opensSucceed = false
        session.setEqualizerPreset(id: 1)
        buds.run()
        XCTAssertEqual(session.queuedIntents, [])
        XCTAssertEqual(snapshot.lastError, "refused")
        XCTAssertFalse(snapshot.isConnecting)
    }

    func testOpenWatchdog() {
        make()
        session.ensureChannelOpen()
        session.ensureChannelOpen()
        XCTAssertEqual(buds.openCalls, 1)
        scheduler.fire(delay: 60)
        XCTAssertFalse(snapshot.isConnecting)
        XCTAssertNotNil(snapshot.lastError)
    }

    func testReadyOncePerConnection() {
        connect()
        XCTAssertEqual(readyCount, 1)
        buds.pushBatteries([0x50, 0x50, 0x50])
        buds.run()
        scheduler.fireAll()
        XCTAssertEqual(readyCount, 1)
    }

    func testReadyWaitsForTheNoiseModeThenTimesOut() {
        // Config 0x0B carries the mode too, so both reads stay silent.
        connect(config { $0.silentOpcodes = [0x09, 0xF3] })
        XCTAssertTrue(snapshot.isHandshakeComplete)
        XCTAssertEqual(readyCount, 0)
        scheduler.fire(delay: 2.0)
        XCTAssertEqual(readyCount, 1)
    }

    func testRefreshReadsTheBatteries() {
        var timing = XiaomiDeviceSession.Timing()
        timing.refreshInterval = 300
        connect(timing: timing)
        buds.config.batteries = [0x20, 0x21, 0x22]
        scheduler.fire(delay: 300)
        buds.run()
        XCTAssertEqual(buds.sent(0x02).count, 2)
        XCTAssertEqual(snapshot.batteries.left?.level, 32)
        XCTAssertTrue(scheduler.activeDelays.contains(300), "and again later")
    }

    func testSplitReads() {
        connect(config { $0.chunkSize = 3 })
        XCTAssertTrue(snapshot.isHandshakeComplete)
        XCTAssertEqual(buds.sessionAnsweredChallenge, true)
        XCTAssertEqual(snapshot.equalizer?.currentID, 5)
    }

    func testJoinedFrames() {
        connect()
        let joined = buds.command(XiaomiFrameType.budsNotify, 0x0E, [0x04, 0x00, 0x11, 0x12, 0x13])
            + buds.command(XiaomiFrameType.budsNotify, 0x0E, [0x02, 0x04, 0x02])
        buds.inject(joined)
        buds.run()
        XCTAssertEqual(snapshot.batteries.left?.level, 17)
        XCTAssertEqual(snapshot.noiseControl?.current, .transparency)
        XCTAssertEqual(buds.responses.suffix(2).map { $0.sequence }, [0x02, 0x03])
    }

    func testSnapshotChangesAreReported() {
        make()
        var changes = 0
        session.onSnapshotChange = { _ in changes += 1 }
        buds.connect()
        buds.run()
        XCTAssertGreaterThan(changes, 0)
    }

    // MARK: Scenes

    func testSceneRoundTrip() {
        connect()
        buds.pushNoiseLevel(mode: 0x02, level: 0x01)
        buds.run()
        session.set(settingID: XiaomiSetting.adaptiveSound, value: .toggle(true))
        session.setEqualizerPreset(id: 6)
        session.setNoiseControl(HeadsetNoiseSelection(.noiseCancelling, level: .deep))
        buds.run()
        let scene = snapshot.capturedScene(id: UUID(), name: "Commute")
        XCTAssertEqual(scene.noiseControl, HeadsetNoiseSelection(.noiseCancelling, level: .deep))
        XCTAssertEqual(scene.equalizerPresetID, 6)
        XCTAssertEqual(scene.extras[XiaomiSetting.adaptiveSound], .flag(true))
        XCTAssertEqual(scene.extras[XiaomiSetting.transparencyStyle], .text("voices"))
        XCTAssertNil(scene.extras[XiaomiSetting.inEarDetection], "a control, not a sound setting")
        XCTAssertTrue(snapshot.isActive(scene))

        // On a fresh pair, applying it sends each part.
        connect()
        XCTAssertFalse(snapshot.isActive(scene))
        scene.apply(to: session)
        buds.run()
        XCTAssertEqual(buds.config.noiseMode, 0x01)
        XCTAssertEqual(buds.config.levels[0x01], 0x02)
        XCTAssertEqual(buds.config.configs[0x0007], [0x06])
        XCTAssertEqual(buds.config.configs[0x0029], [0x01])
        XCTAssertEqual(snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .deep))
    }
}
