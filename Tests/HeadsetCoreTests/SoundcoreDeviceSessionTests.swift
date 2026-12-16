//
//  SoundcoreDeviceSessionTests.swift
//  HeadsetCoreTests
//
//  SoundcoreDeviceSession against FakeSoundcoreBuds: the state handshake and
//  model identification, pushes, noise-control and EQ writes with read-back,
//  enforced two-step writes, queued intents, retries, unknown models and the
//  ready moment.
//

import XCTest
@testable import HeadsetCore

final class SoundcoreDeviceSessionTests: XCTestCase {

    private var scheduler: HeadsetManualScheduler!
    private var buds: FakeSoundcoreBuds!
    private var session: SoundcoreDeviceSession!
    private var readyCount = 0
    private var logLines: [String] = []

    private func makeSession(name: String = "Soundcore Space A40", serviceUUIDs: [String] = [],
                             config: FakeSoundcoreBuds.Config = .init(),
                             timing: SoundcoreDeviceSession.Timing = .init()) {
        scheduler = HeadsetManualScheduler()
        buds = FakeSoundcoreBuds(config)
        session = SoundcoreDeviceSession(deviceName: name, serviceUUIDs: serviceUUIDs, transport: buds,
                                         scheduler: scheduler, timing: timing)
        buds.session = session
        readyCount = 0
        logLines = []
        session.onReady = { [unowned self] in self.readyCount += 1 }
        session.log = { [unowned self] in self.logLines.append($0) }
    }

    private func connect() {
        buds.connect()
        buds.run()
    }

    private static func q30Config() -> FakeSoundcoreBuds.Config {
        var config = FakeSoundcoreBuds.Config()
        config.state = SoundcoreRecorded.lifeQ30
        config.noiseOffset = 35
        config.noiseLength = 4
        config.equalizerOffset = 2
        return config
    }

    private static func q45Config() -> FakeSoundcoreBuds.Config {
        var config = FakeSoundcoreBuds.Config()
        config.state = SoundcoreRecorded.spaceQ45
        config.noiseOffset = 49
        config.enforced = true
        return config
    }

    private static func p3Config() -> FakeSoundcoreBuds.Config {
        var config = FakeSoundcoreBuds.Config()
        config.state = SoundcoreRecorded.lifeP3
        config.noiseOffset = 116
        config.noiseLength = 4
        config.equalizerOffset = 32
        return config
    }

    private static func liberty4NCConfig() -> FakeSoundcoreBuds.Config {
        var config = FakeSoundcoreBuds.Config()
        config.state = SoundcoreRecorded.liberty4NC
        config.noiseOffset = 126
        config.noiseLength = 7
        config.enforced = true
        return config
    }

    // MARK: Handshake and status

    func testHandshakeReadsTheStateAndNamesTheModel() {
        makeSession()
        XCTAssertEqual(session.transportKind, .rfcomm(serviceUUIDs: []))
        connect()
        XCTAssertEqual(buds.sentCommands(), [SoundcoreCommands.state], "the state read is the whole handshake")
        let s = session.snapshot
        XCTAssertEqual(s.brand, .soundcore)
        XCTAssertTrue(s.isHandshakeComplete)
        XCTAssertFalse(s.isConnecting)
        XCTAssertEqual(session.modelID, "A3936")
        XCTAssertEqual(session.serialNumber, "3936a47758470366")
        XCTAssertEqual(s.modelName, "Soundcore Space A40")
        XCTAssertEqual(s.form, .earbuds)
        XCTAssertEqual(s.batteries.left, HeadsetBattery(level: 100, isCharging: true))
        XCTAssertEqual(s.batteries.right, HeadsetBattery(level: 100, isCharging: true))
        XCTAssertEqual(s.batteries.chargingCase, HeadsetBattery(level: 40))
        XCTAssertNil(s.batteries.single)
        XCTAssertEqual(s.noiseControl?.current, .off)
        XCTAssertEqual(s.noiseControl?.modes, [.off, .transparency, .noiseCancelling])
        XCTAssertEqual(s.noiseControl?.noiseCancellingLevels, [.light, .medium, .deep, .automatic])
        XCTAssertNil(s.equalizer, "the A40's EQ write carries HearID: phase 2")
        XCTAssertNil(s.wear, "the protocol has no wear report")
        XCTAssertEqual(s.firmwareVersion, "04.19")
        XCTAssertEqual(readyCount, 1)
    }

    func testHeadphonesWithSingleBatteryAndEqualizer() {
        makeSession(name: "Soundcore Life Q30", config: Self.q30Config())
        connect()
        let s = session.snapshot
        XCTAssertEqual(s.modelName, "Soundcore Life Q30")
        XCTAssertEqual(s.form, .overEar)
        XCTAssertEqual(s.batteries.single, HeadsetBattery(level: 100))
        XCTAssertNil(s.batteries.left)
        XCTAssertEqual(s.batteries.lowestBud?.level, 100)
        XCTAssertEqual(s.noiseControl?.current, .noiseCancelling)
        XCTAssertEqual(s.equalizer?.presets.count, 22)
        XCTAssertEqual(s.equalizer?.currentPreset?.name, "Piano")
        XCTAssertEqual(s.firmwareVersion, "04.33")
    }

    func testSerialCorrectsTheNameHint() {
        // Named like a Life Q30, but the state is a Space A40's.
        makeSession(name: "Soundcore Life Q30")
        XCTAssertEqual(session.snapshot.modelName, "Soundcore Life Q30", "the name hint shows controls early")
        XCTAssertNotNil(session.snapshot.equalizer)
        connect()
        XCTAssertEqual(session.modelID, "A3936")
        XCTAssertEqual(session.snapshot.modelName, "Soundcore Space A40")
        XCTAssertNil(session.snapshot.equalizer)
        XCTAssertEqual(session.snapshot.noiseControl?.options.count, 7)
    }

    func testServiceSuffixHintsBeforeTheState() {
        makeSession(name: "My buds", serviceUUIDs: ["0CF12D31-FAC3-4553-BD80-D6832E7B3947"], config: Self.liberty4NCConfig())
        XCTAssertEqual(session.transportKind, .rfcomm(serviceUUIDs: ["0CF12D31-FAC3-4553-BD80-D6832E7B3947"]))
        XCTAssertEqual(session.snapshot.modelName, "Soundcore Liberty 4 NC")
        XCTAssertEqual(session.snapshot.noiseControl?.options.count, 4)
        XCTAssertNil(session.snapshot.noiseControl?.current, "not reported yet")
        connect()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
        XCTAssertEqual(session.snapshot.batteries.chargingCase, HeadsetBattery(level: 40))
    }

    func testUnknownModelAsksForFirmwareAndHidesControls() {
        var config = FakeSoundcoreBuds.Config()
        var state = SoundcoreRecorded.spaceA40
        state.replaceSubrange(16..<20, with: Array("3953".utf8))  // a Liberty 4: not in the table
        config.state = state
        config.firmwareReply = Array("03.10".utf8) + Array("03.10".utf8) + Array("3953ABCDEF012345".utf8)
        makeSession(name: "Soundcore Liberty 4", config: config)
        connect()
        XCTAssertEqual(buds.sentCommands(), [SoundcoreCommands.state, SoundcoreCommands.firmware])
        XCTAssertEqual(session.modelID, "A3953")
        XCTAssertNil(session.model)
        let s = session.snapshot
        XCTAssertTrue(s.isHandshakeComplete)
        XCTAssertTrue(s.batteries.isEmpty, "offsets and scale unknown")
        XCTAssertNil(s.noiseControl)
        XCTAssertNil(s.equalizer)
        XCTAssertEqual(s.firmwareVersion, "03.10")
        XCTAssertEqual(readyCount, 0, "nothing to announce yet")
        scheduler.fire(delay: 2.0)
        XCTAssertEqual(readyCount, 1, "ready after the timeout")
        session.setNoiseControl(.transparency)
        XCTAssertTrue(buds.sent(SoundcoreCommands.setSoundModes).isEmpty, "never guess the bytes")
        // Pushes from an unknown model are ignored too.
        buds.push(SoundcoreCommands.batteryLevel, [3, 3])
        buds.run()
        XCTAssertTrue(session.snapshot.batteries.isEmpty)
    }

    func testFirmwareReplyNamingATableModelRereadsTheState() {
        var config = FakeSoundcoreBuds.Config()
        var state = SoundcoreRecorded.spaceA40
        state.replaceSubrange(16..<32, with: [UInt8](repeating: 0xFF, count: 16))  // serial absent
        config.state = state
        config.firmwareReply = Array("04.19".utf8) + Array("04.19".utf8) + Array("3936a47758470366".utf8)
        makeSession(name: "", config: config)
        connect()
        XCTAssertEqual(session.modelID, "A3936")
        XCTAssertEqual(buds.sentCommands(), [SoundcoreCommands.state, SoundcoreCommands.firmware, SoundcoreCommands.state])
        XCTAssertEqual(session.snapshot.modelName, "Soundcore Space A40")
    }

    func testOneRequestInFlightAndRetries() {
        var config = FakeSoundcoreBuds.Config()
        config.silentCommands = [SoundcoreCommands.state]
        makeSession(config: config)
        connect()
        XCTAssertEqual(buds.sentCommands(), [SoundcoreCommands.state])
        scheduler.fire(delay: 1.0)
        scheduler.fire(delay: 1.0)
        XCTAssertEqual(buds.sentCommands(), [SoundcoreCommands.state, SoundcoreCommands.state, SoundcoreCommands.state])
        XCTAssertFalse(session.snapshot.isHandshakeComplete)
        scheduler.fire(delay: 1.0)
        XCTAssertTrue(logLines.contains("no reply to 0101; dropped"))
        XCTAssertTrue(session.snapshot.isHandshakeComplete, "the handshake ends without the state")
        XCTAssertEqual(session.snapshot.modelName, "Soundcore Space A40", "the name hint stays")
    }

    // MARK: Pushes

    func testBatteryAndChargingPushes() {
        makeSession()
        connect()
        buds.push(SoundcoreCommands.batteryLevel, [3, 2, 1])  // a Space A40 sends a third byte
        buds.push(SoundcoreCommands.batteryCharging, [0, 1])
        buds.run()
        XCTAssertEqual(session.snapshot.batteries.left, HeadsetBattery(level: 60))
        XCTAssertEqual(session.snapshot.batteries.right, HeadsetBattery(level: 40, isCharging: true))
        XCTAssertEqual(session.snapshot.batteries.chargingCase, HeadsetBattery(level: 40), "only the state has the case")
        buds.push(SoundcoreCommands.batteryLevel, [9, 9])
        buds.run()
        XCTAssertEqual(session.snapshot.batteries.left?.level, 60, "beyond the scale: ignored")
    }

    func testSingleBatteryPushes() {
        makeSession(name: "Soundcore Space Q45", config: Self.q45Config())
        connect()
        XCTAssertEqual(session.snapshot.batteries.single, HeadsetBattery(level: 60))
        buds.push(SoundcoreCommands.batteryCharging, [1])
        buds.push(SoundcoreCommands.batteryLevel, [4])
        buds.run()
        XCTAssertEqual(session.snapshot.batteries.single, HeadsetBattery(level: 80, isCharging: true))
        session.refreshStatus()
        buds.run()
        XCTAssertEqual(session.snapshot.batteries.single, HeadsetBattery(level: 60, isCharging: true),
                       "the state has no charging byte: the push's value stays")
    }

    func testSoundModePushFromTheBuds() {
        makeSession()
        connect()
        buds.pushSoundModes([0x01, 0x32, 0x00, 0x01, 0x00, 0x00])
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        buds.pushSoundModes([0x00, 0x22, 0x00, 0x00, 0x00, 0x00])
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .medium))
        // Another length is not this model's group.
        buds.push(SoundcoreCommands.soundModes, [0x02, 0x00, 0x00, 0x00])
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .medium))
    }

    func testGarbageAndSplitFramesFromTheBuds() {
        makeSession()
        connect()
        let push = SoundcoreFrame(command: SoundcoreCommands.batteryLevel, body: [2, 2], fromBuds: true).encoded()
        session.receive([0x00, 0x13] + Array(push.prefix(4)))
        session.receive(Array(push.dropFirst(4)))
        XCTAssertEqual(session.snapshot.batteries.left?.level, 40)
        XCTAssertTrue(logLines.contains { $0.hasPrefix("framing: skippedBytes(2)") })
    }

    // MARK: Noise control

    func testNoiseControlWriteAndReadBack() {
        makeSession()
        connect()
        session.setNoiseControl(HeadsetNoiseSelection(.noiseCancelling, level: .deep))
        XCTAssertEqual(session.snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .deep), "optimistic")
        buds.run()
        XCTAssertEqual(buds.sent(SoundcoreCommands.setSoundModes).map { $0.body }, [[0x00, 0x32, 0x00, 0x00, 0x00, 0x00]])
        XCTAssertEqual(buds.sentCommands().suffix(2), [SoundcoreCommands.setSoundModes, SoundcoreCommands.state], "read back")
        XCTAssertEqual(buds.noiseGroup, [0x00, 0x32, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(session.snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .deep))

        session.setNoiseControl(HeadsetNoiseSelection(.noiseCancelling, level: .automatic))
        buds.run()
        XCTAssertEqual(buds.sent(SoundcoreCommands.setSoundModes).last?.body, [0x00, 0x32, 0x00, 0x01, 0x00, 0x00])
        XCTAssertEqual(session.snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .automatic))
    }

    func testBasicModelChangesOnlyTheModeByte() {
        makeSession(name: "Soundcore Life Q30", config: Self.q30Config())
        connect()
        session.setNoiseControl(.transparency)
        buds.run()
        XCTAssertEqual(buds.sent(SoundcoreCommands.setSoundModes).map { $0.body }, [[0x01, 0x00, 0x00, 0x00]])
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        session.setNoiseControl(HeadsetNoiseSelection(.noiseCancelling, level: .deep))
        XCTAssertEqual(buds.sent(SoundcoreCommands.setSoundModes).count, 1, "not offered: ignored")
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
    }

    func testEnforcedModelSwitchesModeThenSubMode() {
        makeSession(name: "Soundcore Space Q45", config: Self.q45Config())
        connect()
        XCTAssertEqual(session.snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .automatic))
        session.setNoiseControl(.transparency)
        buds.run()
        session.setNoiseControl(.noiseCancelling)
        buds.run()
        XCTAssertEqual(buds.sent(SoundcoreCommands.setSoundModes).map { $0.body }, [
            [0x01, 0x50, 0x00, 0x01, 0x00, 0x05],
            [0x00, 0x50, 0x00, 0x01, 0x00, 0x05],
            [0x00, 0x50, 0x00, 0x00, 0x00, 0x05],
        ])
        XCTAssertEqual(buds.noiseGroup, [0x00, 0x50, 0x00, 0x00, 0x00, 0x05], "the buds took the manual mode")
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
        XCTAssertEqual(buds.sent(SoundcoreCommands.state).count, 3, "one read-back per change, not per step")
    }

    func testLiberty4NCAdaptiveAndBack() {
        makeSession(name: "Soundcore Liberty 4 NC", config: Self.liberty4NCConfig())
        connect()
        session.setNoiseControl(HeadsetNoiseSelection(.noiseCancelling, level: .automatic))
        buds.run()
        XCTAssertEqual(buds.sent(SoundcoreCommands.setSoundModes).last?.body, [0x00, 0x50, 0x01, 0x01, 0x01, 0x01, 0x03])
        XCTAssertEqual(session.snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .automatic))
        session.setNoiseControl(.off)
        buds.run()
        XCTAssertEqual(buds.sent(SoundcoreCommands.setSoundModes).last?.body, [0x02, 0x50, 0x01, 0x01, 0x01, 0x01, 0x03])
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
    }

    func testReportDuringAnUnansweredWriteIsIgnored() {
        var config = FakeSoundcoreBuds.Config()
        config.silentCommands = [SoundcoreCommands.setSoundModes]
        makeSession(config: config)
        connect()
        session.setNoiseControl(.transparency)
        buds.pushSoundModes([0x02, 0x32, 0x00, 0x01, 0x00, 0x00])  // sent before our write arrived
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        XCTAssertTrue(logLines.contains("sound modes from push ignored: a change is on its way"))
        // No answer: resent twice, dropped, then the state is read back.
        scheduler.fire(delay: 1.0)
        scheduler.fire(delay: 1.0)
        scheduler.fire(delay: 1.0)
        buds.run()
        XCTAssertEqual(buds.sent(SoundcoreCommands.setSoundModes).count, 3)
        XCTAssertEqual(buds.sentCommands().last, SoundcoreCommands.state)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off, "the buds' report wins in the end")
    }

    // MARK: Equalizer

    func testEqualizerPresetWriteMatchesOpenSCQ30() {
        makeSession(name: "Soundcore Life P3", config: Self.p3Config())
        connect()
        XCTAssertEqual(session.snapshot.equalizer?.currentPreset?.name, "Soundcore Signature")
        session.setEqualizerPreset(id: 21)
        buds.run()
        let ten: [UInt8] = [0x78, 0x78, 0x78, 0x64, 0x5A, 0x50, 0x50, 0x3C, 0x78, 0x00]
        XCTAssertEqual(buds.sent(SoundcoreCommands.setEqualizer).map { $0.body }, [[0x15, 0x00] + ten + ten])
        XCTAssertEqual(buds.sentCommands().last, SoundcoreCommands.state, "read back")
        XCTAssertEqual(session.snapshot.equalizer?.currentPreset?.name, "Treble Reducer")
    }

    func testEqualizerOneChannelAndCustomCurve() {
        var config = Self.q30Config()
        config.state.replaceSubrange(2..<4, with: [0xFE, 0xFE])
        makeSession(name: "Soundcore Life Q30", config: config)
        connect()
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 0xFE)
        XCTAssertNil(session.snapshot.equalizer?.currentPreset, "custom")
        session.setEqualizerPreset(id: 2)
        buds.run()
        XCTAssertEqual(buds.sent(SoundcoreCommands.setEqualizer).last?.body,
                       [0x02, 0x00, 0xA0, 0x96, 0x82, 0x78, 0x78, 0x78, 0x78, 0x78])
        XCTAssertEqual(session.snapshot.equalizer?.currentPreset?.name, "Bass Booster")
        session.setEqualizerPreset(id: 0xFE)
        XCTAssertEqual(buds.sent(SoundcoreCommands.setEqualizer).count, 1, "not a preset: ignored")
    }

    func testNoEqualizerWriteWithoutAPlainWrite() {
        makeSession()
        connect()
        session.setEqualizerPreset(id: 1)
        buds.run()
        XCTAssertTrue(buds.sent(SoundcoreCommands.setEqualizer).isEmpty)
        XCTAssertTrue(logLines.contains("EQ preset 1: this model's equalizer is not known; not sent"))
    }

    // MARK: Queued intents and the channel

    func testIntentsQueueWhileClosedAndOpenTheChannel() {
        makeSession()
        session.setNoiseControl(.transparency)
        session.setNoiseControl(HeadsetNoiseSelection(.noiseCancelling, level: .light))
        XCTAssertEqual(buds.openCalls, 1, "one open for both")
        XCTAssertTrue(session.snapshot.isConnecting)
        XCTAssertEqual(session.queuedIntents, [.setNoiseControl(HeadsetNoiseSelection(.noiseCancelling, level: .light))],
                       "newest wins")
        buds.run()
        XCTAssertEqual(buds.sentCommands().prefix(2), [SoundcoreCommands.state, SoundcoreCommands.setSoundModes],
                       "sent after the state names the model")
        XCTAssertEqual(buds.sent(SoundcoreCommands.setSoundModes).first?.body, [0x00, 0x12, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(session.snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .light))
        XCTAssertTrue(session.queuedIntents.isEmpty)
    }

    func testUnansweredWriteIsResentAfterReconnect() {
        var config = FakeSoundcoreBuds.Config()
        config.silentCommands = [SoundcoreCommands.setSoundModes]
        makeSession(config: config)
        connect()
        session.setNoiseControl(.transparency)
        buds.close()
        XCTAssertEqual(session.queuedIntents, [.setNoiseControl(.transparency)])
        buds.config.silentCommands = []
        connect()
        XCTAssertEqual(buds.noiseGroup?.first, 0x01)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
    }

    func testOpenFailureClearsConnectingAndQueue() {
        makeSession()
        buds.opensSucceed = false
        session.refreshStatus()
        buds.run()
        XCTAssertFalse(session.snapshot.isConnecting)
        XCTAssertEqual(session.snapshot.lastError, "refused")
        XCTAssertTrue(session.queuedIntents.isEmpty)
    }

    func testOpenWatchdog() {
        makeSession()
        session.ensureChannelOpen()
        session.ensureChannelOpen()
        XCTAssertEqual(buds.openCalls, 1)
        scheduler.fire(delay: 60)
        XCTAssertFalse(session.snapshot.isConnecting)
        XCTAssertNotNil(session.snapshot.lastError)
    }

    func testReadyOncePerSessionAndRefresh() {
        var timing = SoundcoreDeviceSession.Timing()
        timing.refreshInterval = 300
        makeSession(timing: timing)
        connect()
        XCTAssertEqual(readyCount, 1)
        buds.close()
        XCTAssertFalse(session.snapshot.isChannelOpen)
        XCTAssertFalse(session.snapshot.isHandshakeComplete)
        connect()
        XCTAssertEqual(readyCount, 1, "a silent reopen doesn't announce again")
        let before = buds.sent(SoundcoreCommands.state).count
        scheduler.fire(delay: 300)
        buds.run()
        XCTAssertEqual(buds.sent(SoundcoreCommands.state).count, before + 1)
        XCTAssertTrue(scheduler.activeDelays.contains(300), "rescheduled")
    }

    func testRefreshStatusReadsTheStateOnce() {
        makeSession()
        connect()
        session.refreshStatus()
        session.refreshStatus()
        buds.run()
        XCTAssertEqual(buds.sent(SoundcoreCommands.state).count, 2, "one at a time is enough")
    }

    func testSettleDelay() {
        var timing = SoundcoreDeviceSession.Timing()
        timing.settleDelay = 0.3
        makeSession(timing: timing)
        buds.connect()
        XCTAssertTrue(buds.received.isEmpty)
        scheduler.fire(delay: 0.3)
        buds.run()
        XCTAssertEqual(buds.sentCommands().first, SoundcoreCommands.state)
        XCTAssertEqual(SoundcoreDeviceSession.Timing.live.refreshInterval, 300)
    }

    func testSnapshotChangeCallback() {
        makeSession()
        var changes = 0
        session.onSnapshotChange = { _ in changes += 1 }
        connect()
        XCTAssertGreaterThan(changes, 0)
    }
}
