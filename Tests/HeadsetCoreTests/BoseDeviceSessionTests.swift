//
//  BoseDeviceSessionTests.swift
//  HeadsetCoreTests
//
//  BoseDeviceSession against FakeBoseHeadset: handshake, model lookup,
//  batteries, noise writes with read-back on each kind of model, audio
//  modes, EQ, the QC35's settings, refusals, queued intents, retries, split
//  and joined reads, unknown models and the ready moment.
//

import XCTest
@testable import HeadsetCore

final class BoseDeviceSessionTests: XCTestCase {

    private var scheduler: HeadsetManualScheduler!
    private var headset: FakeBoseHeadset!
    private var session: BoseDeviceSession!
    private var readyCount = 0
    private var silentLinks = 0
    private var logLines: [String] = []

    private let deep = HeadsetNoiseSelection(.noiseCancelling, level: .deep)
    private let light = HeadsetNoiseSelection(.noiseCancelling, level: .light)

    private func makeSession(name: String = "Bose QC35 II", config: FakeBoseHeadset.Config = .init(),
                             timing: BoseDeviceSession.Timing = .init()) {
        scheduler = HeadsetManualScheduler()
        headset = FakeBoseHeadset(config)
        session = BoseDeviceSession(deviceName: name, transport: headset, scheduler: scheduler, timing: timing)
        headset.session = session
        readyCount = 0
        silentLinks = 0
        logLines = []
        session.onReady = { [unowned self] in self.readyCount += 1 }
        session.onSilentLink = { [unowned self] in self.silentLinks += 1 }
        session.log = { [unowned self] in self.logLines.append($0) }
    }

    private func connect() {
        headset.connect()
        headset.run()
    }

    /// Fires the reply timer until the session gives up on silent requests.
    private func drainTimeouts() {
        for _ in 0..<10 {
            scheduler.fire(delay: 1.0)
            headset.run()
        }
    }

    private func extra(_ id: String) -> HeadsetSettingValue? {
        session.snapshot.extras.first { $0.id == id }?.value
    }

    // MARK: QC35

    func testQC35HandshakeAndStatus() {
        makeSession()
        connect()
        XCTAssertEqual(Array(headset.sentAddresses().prefix(2)), [BoseFunction.bmapVersion, BoseFunction.productID])
        XCTAssertEqual(Array(headset.sentAddresses().dropFirst(2)),
                       [BoseFunction.battery, BoseFunction.anr, BoseFunction.autoOff, BoseFunction.voicePrompts,
                        BoseFunction.firmware])
        XCTAssertEqual(session.bmapVersion, "1.0.4")
        XCTAssertEqual(session.productID, 0x400C)
        XCTAssertEqual(session.variant, 0x01)
        let s = session.snapshot
        XCTAssertEqual(s.brand, .bose)
        XCTAssertTrue(s.isHandshakeComplete)
        XCTAssertFalse(s.isConnecting)
        XCTAssertEqual(s.modelName, "Bose QuietComfort 35")
        XCTAssertEqual(s.form, .overEar)
        XCTAssertEqual(s.batteries, HeadsetBatteries(single: HeadsetBattery(level: 80)))
        XCTAssertEqual(s.noiseControl?.options, [.noiseCancelling, deep, light, .off])
        XCTAssertEqual(s.noiseControl?.current, deep)
        XCTAssertNil(s.equalizer)
        XCTAssertNil(s.soundStyle)
        XCTAssertEqual(s.firmwareVersion, "4.5.2")
        XCTAssertEqual(extra(BoseDeviceSession.autoOffSettingID).flatMap { value -> String? in
            if case .choice(let id, _) = value { return id }
            return nil
        }, "20")
        XCTAssertEqual(extra(BoseDeviceSession.voicePromptsSettingID), .toggle(true))
        XCTAssertEqual(readyCount, 1)
    }

    func testQC35NoiseWritesAndReadBack() {
        makeSession()
        connect()
        session.setNoiseControl(light)
        headset.run()
        XCTAssertEqual(headset.sent(BoseFunction.anr).last, BoseFrame(BoseFunction.anr, .setGet, [0x03]))
        XCTAssertEqual(headset.config.anrLevel, 0x03)
        XCTAssertEqual(session.snapshot.noiseControl?.current, light)
        session.setNoiseControl(.off)
        headset.run()
        XCTAssertEqual(headset.config.anrLevel, 0x00)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
        // Plain "Noise Cancelling" goes back to the level used last.
        session.setNoiseControl(.noiseCancelling)
        headset.run()
        XCTAssertEqual(headset.config.anrLevel, 0x03)
        XCTAssertEqual(session.snapshot.noiseControl?.current, light)
        XCTAssertNil(session.snapshot.lastError)
    }

    func testQC35MaskLimitsTheOptions() {
        var config = FakeBoseHeadset.Config()
        config.anrMask = 0x03  // off and high only
        makeSession(config: config)
        connect()
        XCTAssertEqual(session.snapshot.noiseControl?.options, [.noiseCancelling, deep, .off])
        let sent = headset.received.count
        session.setNoiseControl(light)
        headset.run()
        XCTAssertEqual(headset.received.count, sent, "a level the mask leaves out is not sent")
    }

    func testRefusedNoiseWriteIsReadBack() {
        var config = FakeBoseHeadset.Config()
        config.anrMask = 0x0F  // the fake accepts wind, the session never offers it
        makeSession(config: config)
        connect()
        // The headset's button chose wind (02): not an option, shown as unknown.
        headset.pushANR(BoseANRLevel.wind)
        headset.run()
        XCTAssertNil(session.snapshot.noiseControl?.current)
        // A write the headset refuses: the session reads the level back.
        headset.config.anrMask = 0x01
        session.setNoiseControl(deep)
        headset.run()
        XCTAssertEqual(session.snapshot.lastError, "The headphones refused the change.")
        XCTAssertEqual(headset.sent(BoseFunction.anr).last?.op, .get)
        XCTAssertNil(session.snapshot.noiseControl?.current)
    }

    func testANRPushFromTheHeadset() {
        makeSession()
        connect()
        headset.pushANR(BoseANRLevel.off)
        headset.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
    }

    func testQC35Settings() {
        makeSession()
        connect()
        session.set(settingID: BoseDeviceSession.autoOffSettingID, value: .choice(id: "60", options: []))
        headset.run()
        XCTAssertEqual(headset.sent(BoseFunction.autoOff).last, BoseFrame(BoseFunction.autoOff, .setGet, [60]))
        XCTAssertEqual(headset.config.autoOff, 60)
        if case .choice(let id, let options)? = extra(BoseDeviceSession.autoOffSettingID) {
            XCTAssertEqual(id, "60")
            XCTAssertEqual(options.map(\.title), ["Never", "5 minutes", "20 minutes", "40 minutes", "1 hour", "3 hours"])
        } else {
            XCTFail("no auto-off choice")
        }
        session.set(settingID: BoseDeviceSession.voicePromptsSettingID, value: .toggle(false))
        headset.run()
        // The language bits are kept; only bit 5 changes.
        XCTAssertEqual(headset.config.voicePromptFlags, 0x01)
        XCTAssertEqual(extra(BoseDeviceSession.voicePromptsSettingID), .toggle(false))
    }

    // MARK: NC 700

    func testNC700EnablesNotificationsAndWritesTheScale() {
        makeSession(name: "Bose NC 700 HP", config: FakeBoseHeadset.nc700())
        connect()
        XCTAssertEqual(Array(headset.sentAddresses().prefix(3)),
                       [BoseFunction.bmapVersion, BoseFunction.productID, BoseFunction.notifications])
        XCTAssertEqual(headset.sent(BoseFunction.notifications).first, BoseRequest.enableNotifications())
        XCTAssertTrue(headset.notificationsEnabled)
        let s = session.snapshot
        XCTAssertEqual(s.modelName, "Bose Noise Cancelling Headphones 700")
        XCTAssertNil(s.noiseControl, "no named modes: the scale is a slider")
        XCTAssertNil(s.extras.first { $0.id.hasPrefix("bose.eq") }, "the 700's EQ write isn't confirmed")
        XCTAssertFalse(headset.sentAddresses().contains(BoseFunction.equalizer))
        XCTAssertEqual(extra(BoseDeviceSession.noiseCancellingSettingID), .level(10, range: 0...10))
        XCTAssertEqual(s.batteries.single, HeadsetBattery(level: 90))
        XCTAssertEqual(readyCount, 1)

        // Shown as the Bose app shows it: 10 cancels most. 7 is step 3
        // (bosectl's conformance case: `01 05 02 02 03 01`).
        session.set(settingID: BoseDeviceSession.noiseCancellingSettingID, value: .level(7, range: 0...10))
        headset.run()
        XCTAssertEqual(headset.sent(BoseFunction.cnc).last, BoseFrame(BoseFunction.cnc, .setGet, [0x03, 0x01]))
        XCTAssertEqual(headset.config.cnc?.step, 3)
        XCTAssertEqual(extra(BoseDeviceSession.noiseCancellingSettingID), .level(7, range: 0...10))
        XCTAssertNil(session.snapshot.lastError)
    }

    func testNC700WithoutNotificationsLeavesWritesUnanswered() {
        // What the 700 does when `09 02` is missing: the write goes through
        // the retries and is dropped. The session must not get stuck.
        var config = FakeBoseHeadset.nc700()
        config.silent = [BoseFunction.notifications]
        makeSession(config: config)
        connect()
        drainTimeouts()
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        session.set(settingID: BoseDeviceSession.noiseCancellingSettingID, value: .level(0, range: 0...10))
        headset.run()
        drainTimeouts()
        XCTAssertEqual(headset.sent(BoseFunction.cnc).filter { $0.op == .setGet }.count, 3)
        XCTAssertEqual(headset.config.cnc?.step, 10, "applied even though unanswered")
        XCTAssertTrue(logLines.contains { $0.contains("no reply to 01 05; dropped") })
    }

    // MARK: Audio modes (QC45 and newer)

    func testQC45ModesAndEqualizer() {
        makeSession(name: "Bose QC45", config: FakeBoseHeadset.qc45())
        connect()
        XCTAssertEqual(Array(headset.sentAddresses().dropFirst(2)),
                       [BoseFunction.battery, BoseFunction.modesGetAll, BoseFunction.equalizer, BoseFunction.firmware])
        let s = session.snapshot
        XCTAssertEqual(s.modelName, "Bose QuietComfort 45")
        XCTAssertEqual(s.batteries.single, HeadsetBattery(level: 20))
        XCTAssertEqual(s.noiseControl?.options, [.noiseCancelling, .transparency])
        XCTAssertEqual(s.noiseControl?.current, .noiseCancelling)
        XCTAssertEqual(s.soundStyle?.options.map(\.title), ["Quiet", "Aware"], "empty slots are left out")
        XCTAssertEqual(s.soundStyle?.currentID, "0")
        XCTAssertEqual(s.extras.map(\.title), ["Bass", "Mid", "Treble"])
        XCTAssertEqual(extra("bose.eq.mid"), .level(0, range: -10...10))
        XCTAssertEqual(readyCount, 1)
    }

    func testSwitchingModesAnsweredWithResult() {
        makeSession(config: FakeBoseHeadset.qc45())
        connect()
        session.setNoiseControl(.transparency)
        headset.run()
        XCTAssertEqual(headset.sent(BoseFunction.currentMode).first, BoseFrame(BoseFunction.currentMode, .start, [0x01, 0x00]))
        XCTAssertEqual(headset.sent(BoseFunction.currentMode).last?.op, .get, "read back after the switch")
        XCTAssertEqual(headset.config.currentMode, 1)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        XCTAssertEqual(session.snapshot.soundStyle?.currentID, "1")
    }

    func testSwitchingModesAnsweredWithProcessing() {
        var config = FakeBoseHeadset.qc45()
        config.productID = [0x40, 0x75, 0x00]  // QuietComfort Headphones (BoseBar)
        config.switchAnswersProcessing = true
        makeSession(config: config)
        connect()
        session.setNoiseControl(.transparency)
        headset.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        session.setNoiseControl(.noiseCancelling)
        headset.run()
        XCTAssertEqual(headset.config.currentMode, 0)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
        XCTAssertNil(session.snapshot.lastError)
    }

    func testUserModesAndTheButton() {
        makeSession(name: "Bose QC Ultra Earbuds", config: FakeBoseHeadset.ultraEarbuds2())
        connect()
        let s = session.snapshot
        XCTAssertEqual(s.form, .earbuds)
        XCTAssertEqual(s.soundStyle?.options.map(\.title), ["Quiet", "Aware", "Immersion", "Commute"])
        XCTAssertEqual(s.soundStyle?.options.map(\.id), ["0", "1", "2", "4"])
        // A user's mode: the pills show none, the picker shows it.
        session.setSoundStyle(id: "4")
        headset.run()
        XCTAssertEqual(headset.config.currentMode, 4)
        XCTAssertNil(session.snapshot.noiseControl?.current)
        XCTAssertEqual(session.snapshot.soundStyle?.currentID, "4")
        // The headset's button goes back to Aware.
        headset.pushMode(1)
        headset.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        XCTAssertEqual(session.snapshot.soundStyle?.currentID, "1")
    }

    func testRefusedModeSwitch() {
        makeSession(config: FakeBoseHeadset.qc45())
        connect()
        session.setSoundStyle(id: "9")
        headset.run()
        XCTAssertEqual(session.snapshot.lastError, "The headphones refused the mode change.")
        XCTAssertEqual(session.snapshot.soundStyle?.currentID, "0", "read back: still Quiet")
    }

    func testEarbudBatteryCells() {
        makeSession(config: FakeBoseHeadset.ultraEarbuds2())
        connect()
        let b = session.snapshot.batteries
        XCTAssertEqual(b.right, HeadsetBattery(level: 60))
        XCTAssertEqual(b.left, HeadsetBattery(level: 70))
        XCTAssertEqual(b.chargingCase, HeadsetBattery(level: 80))
        XCTAssertNil(b.single, "cell 04 (both buds) is not a fourth battery")
        XCTAssertNil(session.snapshot.extras.first { $0.id.hasPrefix("bose.eq") })
    }

    func testEarbudsWithUnnamedCellsShowNoGuess() {
        var config = FakeBoseHeadset.qc45()
        config.productID = [0x40, 0x64, 0x01]  // QC Earbuds II: cells not named by any source
        config.battery = [0x40, 0xFF, 0xFF, 0x01, 0x41, 0xFF, 0xFF, 0x02, 0x42, 0xFF, 0xFF, 0x04]
        makeSession(config: config)
        connect()
        XCTAssertTrue(session.snapshot.batteries.isEmpty)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
    }

    func testEqualizerWrite() {
        makeSession(config: FakeBoseHeadset.qc45())
        connect()
        session.set(settingID: "bose.eq.treble", value: .level(-6, range: -10...10))
        headset.run()
        XCTAssertEqual(headset.sent(BoseFunction.equalizer).last,
                       BoseFrame(BoseFunction.equalizer, .setGet, [0xFA, 0x02]))
        XCTAssertEqual(headset.config.equalizer?[2].2, -6)
        XCTAssertEqual(extra("bose.eq.treble"), .level(-6, range: -10...10))
        // Out of range is clamped to the band's range before sending.
        session.set(settingID: "bose.eq.bass", value: .level(40, range: -10...10))
        headset.run()
        XCTAssertEqual(headset.config.equalizer?[0].2, 10)
        // A preset id means nothing to Bose.
        let sent = headset.received.count
        session.setEqualizerPreset(id: 1)
        headset.run()
        XCTAssertEqual(headset.received.count, sent)
    }

    // MARK: Unknown models

    func testUnknownModelGetsBatteryAndFirmwareOnly() {
        var config = FakeBoseHeadset.qc45()
        config.productID = [0x40, 0x72, 0x01]  // QC Ultra Earbuds (1st gen): a candidate
        makeSession(name: "Bose QC Ultra Earbuds", config: config)
        connect()
        let s = session.snapshot
        XCTAssertTrue(s.isHandshakeComplete)
        XCTAssertNil(s.modelName)
        XCTAssertNil(s.noiseControl)
        XCTAssertNil(s.soundStyle)
        XCTAssertTrue(s.extras.isEmpty)
        XCTAssertEqual(s.batteries.single, HeadsetBattery(level: 20))
        XCTAssertEqual(s.firmwareVersion, "4.5.2")
        XCTAssertEqual(Array(headset.sentAddresses().dropFirst(2)), [BoseFunction.battery, BoseFunction.firmware])
        XCTAssertEqual(readyCount, 1)
        // A noise choice is not sent: no values are known.
        session.setNoiseControl(.noiseCancelling)
        headset.run()
        XCTAssertTrue(headset.sent(BoseFunction.currentMode).isEmpty)
        XCTAssertTrue(headset.sent(BoseFunction.anr).isEmpty)
        XCTAssertTrue(logLines.contains { $0.contains("4072 is not in the model table") })
    }

    func testNoProductIDStillCompletes() {
        var config = FakeBoseHeadset.Config()
        config.productID = nil
        makeSession(config: config)
        connect()
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        XCTAssertNil(session.model)
        XCTAssertEqual(session.snapshot.batteries.single, HeadsetBattery(level: 80))
    }

    // MARK: Channel behaviour

    func testSessionOpenerComesFirst() {
        // The fake answers nothing before `00 01`, like some real models.
        makeSession()
        connect()
        XCTAssertEqual(headset.received.first, BoseRequest.bmapVersion())
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
    }

    func testSilentChannelAsksForTheNextService() {
        var config = FakeBoseHeadset.Config()
        config.silent = [BoseFunction.bmapVersion]
        makeSession(config: config)
        connect()
        drainTimeouts()
        XCTAssertEqual(headset.sent(BoseFunction.bmapVersion).count, 2, "one retry")
        XCTAssertEqual(silentLinks, 1)
        XCTAssertFalse(session.snapshot.isHandshakeComplete)
    }

    func testSplitAndJoinedReads() {
        var config = FakeBoseHeadset.qc45()
        config.chunkSize = 3
        makeSession(config: config)
        connect()
        XCTAssertEqual(session.snapshot.soundStyle?.options.count, 2)
        XCTAssertEqual(session.snapshot.extras.count, 3)
        // Two updates in one read.
        headset.inject(BoseFrame(BoseFunction.currentMode, .status, [0x01]).encoded()
                       + BoseFrame(BoseFunction.battery, .status, [0x33, 0xFF, 0xFF, 0x00]).encoded())
        headset.config.chunkSize = nil
        headset.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        XCTAssertEqual(session.snapshot.batteries.single, HeadsetBattery(level: 51))
    }

    func testChatterBeforeTheHandshakeIsDropped() {
        var timing = BoseDeviceSession.Timing()
        timing.settleDelay = 0.5
        makeSession(config: FakeBoseHeadset.qc45(), timing: timing)
        headset.connect()
        XCTAssertTrue(headset.received.isEmpty)
        session.receive([0x1F, 0x03, 0x03])  // half a frame from before
        scheduler.fire(delay: 0.5)
        headset.run()
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
    }

    func testQueuedIntentsAreSentAfterTheHandshake() {
        makeSession(config: FakeBoseHeadset.qc45())
        session.setNoiseControl(.noiseCancelling)
        session.setNoiseControl(.transparency)  // replaces the first
        session.set(settingID: "bose.eq.bass", value: .level(3, range: -10...10))  // not known yet: ignored
        XCTAssertEqual(session.queuedIntents, [.setNoiseControl(.transparency)])
        XCTAssertEqual(headset.openCalls, 1)
        headset.run()
        XCTAssertEqual(headset.sent(BoseFunction.currentMode).filter { $0.op == .start },
                       [BoseFrame(BoseFunction.currentMode, .start, [0x01, 0x00])])
        XCTAssertEqual(headset.config.currentMode, 1)
        XCTAssertTrue(session.queuedIntents.isEmpty)
    }

    func testReconnectRunsTheHandshakeAgain() {
        makeSession()
        connect()
        headset.close()
        XCTAssertFalse(session.snapshot.isChannelOpen)
        XCTAssertFalse(session.snapshot.isHandshakeComplete)
        connect()
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        XCTAssertEqual(headset.sent(BoseFunction.bmapVersion).count, 2)
        XCTAssertEqual(readyCount, 1, "announced once per connection of the session")
    }

    func testBatteryRefresh() {
        var timing = BoseDeviceSession.Timing()
        timing.refreshInterval = 60
        makeSession(timing: timing)
        connect()
        headset.config.battery = [0x20]
        scheduler.fire(delay: 60)
        headset.run()
        XCTAssertEqual(session.snapshot.batteries.single, HeadsetBattery(level: 32))
    }

    func testLiveTiming() {
        XCTAssertEqual(BoseDeviceSession.Timing.live.settleDelay, 0.5)
        XCTAssertEqual(BoseDeviceSession.Timing.live.refreshInterval, 60)
    }

    func testTransportKindIsSPP() {
        makeSession()
        XCTAssertEqual(session.transportKind, .rfcomm(serviceUUIDs: [BoseProtocol.serialPortServiceUUID]))
        XCTAssertEqual(session.brand, .bose)
    }
}
