//
//  HuaweiDeviceSessionTests.swift
//  HeadsetCoreTests
//
//  HuaweiDeviceSession against FakeHuaweiBuds: handshake, model lookup by
//  name, batteries, noise writes with read-back, voice boost, EQ (listed,
//  write-only and captured frames), the settings, gestures (the dumped
//  writes), wearing, updates from the buds, queued intents, retries, the
//  silent link, unknown models and the ready moment.
//

import XCTest
@testable import HeadsetCore

final class HuaweiDeviceSessionTests: XCTestCase {

    private var scheduler: HeadsetManualScheduler!
    private var buds: FakeHuaweiBuds!
    private var session: HuaweiDeviceSession!
    private var readyCount = 0
    private var silentLinks = 0
    private var logLines: [String] = []

    private let light = HeadsetNoiseSelection(.noiseCancelling, level: .light)
    private let medium = HeadsetNoiseSelection(.noiseCancelling, level: .medium)
    private let deep = HeadsetNoiseSelection(.noiseCancelling, level: .deep)
    private let auto = HeadsetNoiseSelection(.noiseCancelling, level: .automatic)

    private func makeSession(name: String = "HUAWEI FreeBuds 5i", config: FakeHuaweiBuds.Config = .init(),
                             timing: HuaweiDeviceSession.Timing = .init()) {
        scheduler = HeadsetManualScheduler()
        buds = FakeHuaweiBuds(config)
        session = HuaweiDeviceSession(deviceName: name, transport: buds, scheduler: scheduler, timing: timing)
        buds.session = session
        readyCount = 0
        silentLinks = 0
        logLines = []
        session.onReady = { [unowned self] in self.readyCount += 1 }
        session.onSilentLink = { [unowned self] in self.silentLinks += 1 }
        session.log = { [unowned self] in self.logLines.append($0) }
    }

    private func connect() {
        buds.connect()
        buds.run()
    }

    /// Fires the reply timer until the session gives up on silent requests.
    private func drainTimeouts() {
        for _ in 0..<12 {
            scheduler.fire(delay: 2.0)
            buds.run()
        }
    }

    private func extra(_ id: String) -> HeadsetSettingValue? {
        session.snapshot.extras.first { $0.id == id }?.value
    }

    private func choice(_ id: String) -> (current: String, options: [String])? {
        guard case .choice(let current, let options)? = extra(id) else { return nil }
        return (current, options.map(\.id))
    }

    private func sent(_ hex: String) -> Bool { buds.receivedBytes.contains([UInt8](hex: hex)) }

    // MARK: Handshake and status

    func testFreeBuds5iHandshakeAndStatus() {
        makeSession()
        connect()
        XCTAssertEqual(buds.sentCommands, [
            HuaweiCommands.battery, HuaweiCommands.deviceInfo, HuaweiCommands.noiseControlRead,
            HuaweiCommands.equalizerRead, HuaweiCommands.lowLatency, HuaweiCommands.autoPauseRead,
            HuaweiCommands.soundQualityRead, HuaweiCommands.dualConnectRead, HuaweiCommands.doubleTapRead,
            HuaweiCommands.tripleTapRead, HuaweiCommands.longTapRead, HuaweiCommands.longTapNoiseRead,
            HuaweiCommands.swipeRead
        ])
        XCTAssertEqual(buds.receivedBytes.first, [UInt8](hex: HuaweiDumps.batteryRequest))
        let s = session.snapshot
        XCTAssertEqual(s.brand, .huawei)
        XCTAssertTrue(s.isHandshakeComplete)
        XCTAssertFalse(s.isConnecting)
        XCTAssertEqual(s.modelName, "HUAWEI FreeBuds 5i")
        XCTAssertEqual(s.form, .earbuds)
        XCTAssertEqual(s.batteries, HeadsetBatteries(left: HeadsetBattery(level: 0x10), right: HeadsetBattery(level: 0x20),
                                                     chargingCase: HeadsetBattery(level: 0x30)))
        XCTAssertEqual(s.firmwareVersion, "1.9.0.196")
        XCTAssertEqual(session.reportedModel, "BTFT0027")
        XCTAssertEqual(s.noiseControl?.options, [light, medium, deep, auto, .transparency, .off])
        XCTAssertEqual(s.noiseControl?.current, .off)
        XCTAssertEqual(s.equalizer?.presets.map(\.id), [1, 2, 3, 9])
        XCTAssertEqual(s.equalizer?.currentPreset?.name, "Default")
        XCTAssertNil(s.wear, "wearing comes only from notifications")
        XCTAssertEqual(s.extras.map(\.id), [
            HuaweiDeviceSession.soundQualitySettingID, HuaweiDeviceSession.lowLatencySettingID,
            HuaweiDeviceSession.autoPauseSettingID, HuaweiDeviceSession.doubleTapLeftID,
            HuaweiDeviceSession.doubleTapRightID, HuaweiDeviceSession.doubleTapInCallID,
            HuaweiDeviceSession.tripleTapLeftID, HuaweiDeviceSession.tripleTapRightID,
            HuaweiDeviceSession.longTapLeftID, HuaweiDeviceSession.longTapRightID,
            HuaweiDeviceSession.longTapNoiseLeftID, HuaweiDeviceSession.longTapNoiseRightID,
            HuaweiDeviceSession.swipeID, HuaweiDeviceSession.dualConnectSettingID
        ])
        XCTAssertEqual(extra(HuaweiDeviceSession.lowLatencySettingID), .toggle(false))
        XCTAssertEqual(extra(HuaweiDeviceSession.autoPauseSettingID), .toggle(false))
        XCTAssertEqual(extra(HuaweiDeviceSession.dualConnectSettingID), .toggle(true))
        XCTAssertEqual(choice(HuaweiDeviceSession.soundQualitySettingID)?.current, "0")
        XCTAssertEqual(s.extras.first { $0.id == HuaweiDeviceSession.autoPauseSettingID }?.page, .controls)
        XCTAssertEqual(s.extras.first { $0.id == HuaweiDeviceSession.lowLatencySettingID }?.page, .sound)
        XCTAssertEqual(s.extras.first { $0.id == HuaweiDeviceSession.dualConnectSettingID }?.page, .device)
        XCTAssertTrue(s.extras.filter { $0.id.contains("Tap") || $0.id.contains("swipe") }.allSatisfy { $0.page == .controls })
        XCTAssertEqual(readyCount, 1)
    }

    func testGesturesFromTheDumps() {
        makeSession()
        connect()
        // test_gestures.py: left Play/Pause, right Next, in call Off; the buds list 1, 7, 2, 0, -1.
        XCTAssertEqual(choice(HuaweiDeviceSession.doubleTapLeftID)?.current, "1")
        XCTAssertEqual(choice(HuaweiDeviceSession.doubleTapRightID)?.current, "2")
        XCTAssertEqual(choice(HuaweiDeviceSession.doubleTapLeftID)?.options, ["1", "7", "2", "0", "-1"])
        XCTAssertEqual(choice(HuaweiDeviceSession.doubleTapInCallID)?.current, "-1")
        XCTAssertEqual(choice(HuaweiDeviceSession.doubleTapInCallID)?.options, ["0", "-1"])
        XCTAssertEqual(choice(HuaweiDeviceSession.longTapLeftID)?.current, "10")
        XCTAssertEqual(choice(HuaweiDeviceSession.longTapLeftID)?.options, ["10", "-1"])
        XCTAssertEqual(choice(HuaweiDeviceSession.longTapNoiseLeftID)?.current, "2")
        XCTAssertEqual(choice(HuaweiDeviceSession.longTapNoiseRightID)?.options, ["1", "2", "3", "4"])
        XCTAssertEqual(choice(HuaweiDeviceSession.swipeID)?.current, "0")
        XCTAssertEqual(choice(HuaweiDeviceSession.swipeID)?.options, ["0", "-1"])
        XCTAssertNil(extra(HuaweiDeviceSession.longTapInCallID), "the 5i's long tap has no in-call action")

        buds.clearLog()
        session.set(settingID: HuaweiDeviceSession.doubleTapLeftID, value: .choice(id: "2", options: []))
        buds.run()
        XCTAssertEqual(buds.receivedBytes, [[UInt8](hex: HuaweiDumps.doubleTapWriteLeftNext)])
        XCTAssertEqual(choice(HuaweiDeviceSession.doubleTapLeftID)?.current, "2")

        buds.clearLog()
        session.set(settingID: HuaweiDeviceSession.doubleTapInCallID, value: .choice(id: "0", options: []))
        buds.run()
        XCTAssertEqual(buds.receivedBytes, [[UInt8](hex: HuaweiDumps.doubleTapWriteInCallAnswer)])
        XCTAssertEqual(choice(HuaweiDeviceSession.doubleTapInCallID)?.current, "0")

        buds.clearLog()
        session.set(settingID: HuaweiDeviceSession.longTapNoiseRightID, value: .choice(id: "4", options: []))
        session.set(settingID: HuaweiDeviceSession.longTapLeftID, value: .choice(id: "-1", options: []))
        session.set(settingID: HuaweiDeviceSession.swipeID, value: .choice(id: "-1", options: []))
        buds.run()
        // The split long-tap writes go out without waiting (action_long_tap_split.py).
        XCTAssertEqual(buds.receivedBytes, [[UInt8](hex: HuaweiDumps.longTapNoiseWriteRightOffAware),
                                            [UInt8](hex: HuaweiDumps.longTapWriteLeftOff),
                                            [UInt8](hex: HuaweiDumps.swipeWriteOff)])
        XCTAssertEqual(choice(HuaweiDeviceSession.longTapNoiseRightID)?.current, "4")
        XCTAssertEqual(choice(HuaweiDeviceSession.longTapLeftID)?.current, "-1")
        XCTAssertEqual(choice(HuaweiDeviceSession.swipeID)?.current, "-1")
        XCTAssertTrue(scheduler.activeDelays.filter { $0 == 2.0 }.isEmpty, "nothing left waiting")
    }

    func testGestureCodesNotOfferedAreRefused() {
        makeSession()
        connect()
        buds.clearLog()
        session.set(settingID: HuaweiDeviceSession.swipeID, value: .choice(id: "5", options: []))
        session.set(settingID: HuaweiDeviceSession.longTapLeftID, value: .choice(id: "18", options: []))
        session.set(settingID: "huawei.unknown", value: .choice(id: "1", options: []))
        session.set(settingID: HuaweiDeviceSession.doubleTapLinkedID, value: .choice(id: "1", options: []))
        buds.run()
        XCTAssertEqual(buds.receivedBytes, [])
    }

    func testUnknownCurrentCodeIsShownAsOther() {
        var config = FakeHuaweiBuds.Config()
        config.gestures[HuaweiCommands.tripleTapRead] = [HuaweiParameter(1, [0x05]), HuaweiParameter(2, [0x07]),
                                                         HuaweiParameter(3, [0x05, 0x07, 0xFF, 0x63])]
        makeSession(config: config)
        connect()
        let left = session.snapshot.extras.first { $0.id == HuaweiDeviceSession.tripleTapLeftID }
        guard case .choice(let id, let options)? = left?.value else { return XCTFail("no triple tap") }
        XCTAssertEqual(id, "5")
        XCTAssertEqual(options.map(\.id), ["7", "-1", "5"], "only named codes are offered; the current one as Other")
        XCTAssertEqual(options.last?.title, "Other (5)")
    }

    // MARK: Noise control

    func testNoiseWritesWithReadBack() {
        makeSession()
        connect()

        buds.clearLog()
        session.setNoiseControl(deep)
        XCTAssertEqual(session.snapshot.noiseControl?.current, deep)
        buds.run()
        // From Off: the mode first, then the level, then a read.
        XCTAssertEqual(buds.received, [HuaweiRequest.setNoiseMode(.cancellation),
                                       HuaweiRequest.setNoiseLevel(mode: .cancellation, level: 2),
                                       HuaweiRequest.noiseControl()])
        XCTAssertEqual(buds.config.noise, [0x02, 0x01])
        XCTAssertEqual(session.snapshot.noiseControl?.current, deep)

        buds.clearLog()
        session.setNoiseControl(light)
        buds.run()
        XCTAssertEqual(buds.received, [HuaweiRequest.setNoiseLevel(mode: .cancellation, level: 1),
                                       HuaweiRequest.noiseControl()])
        XCTAssertEqual(session.snapshot.noiseControl?.current, light)

        buds.clearLog()
        session.setNoiseControl(.transparency)
        buds.run()
        XCTAssertEqual(buds.received.first?.value(1), [0x02, 0xFF])
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)

        buds.clearLog()
        session.setNoiseControl(.off)
        buds.run()
        XCTAssertEqual(buds.received.first?.value(1), [0x00, 0xFF])
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)

        // Plain "Noise Cancelling" switches the mode and keeps the buds' level.
        buds.clearLog()
        session.setNoiseControl(.noiseCancelling)
        buds.run()
        XCTAssertEqual(buds.received, [HuaweiRequest.setNoiseMode(.cancellation), HuaweiRequest.noiseControl()])
        XCTAssertEqual(session.snapshot.noiseControl?.current, light)
    }

    func testNoiseLevelsTheModelLacksAreRefused() {
        makeSession(name: "HUAWEI FreeBuds Pro 2")
        connect()
        XCTAssertEqual(session.snapshot.noiseControl?.options, [light, medium, deep, .transparency, .off])
        buds.clearLog()
        session.setNoiseControl(auto)
        session.setNoiseControl(.adaptive)
        buds.run()
        XCTAssertEqual(buds.received, [])
    }

    func testPlainNoiseControlOnThe4i() {
        makeSession(name: "HUAWEI FreeBuds 4i", config: {
            var c = FakeHuaweiBuds.Config()
            c.noise = [0x00, 0x01]
            return c
        }())
        connect()
        XCTAssertEqual(session.snapshot.noiseControl?.options, [.noiseCancelling, .transparency, .off])
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
        buds.clearLog()
        session.setNoiseControl(deep)
        buds.run()
        XCTAssertEqual(buds.received, [], "the 4i has no levels")
        session.setNoiseControl(.transparency)
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
    }

    func testUnknownLevelShowsNoiseCancellingWithoutALevel() {
        var config = FakeHuaweiBuds.Config()
        config.noise = [0x03, 0x01]  // dynamic, which the Pro 2 doesn't list
        makeSession(name: "HUAWEI FreeBuds Pro 2", config: config)
        connect()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
    }

    func testButtonChangeIsAnUpdate() {
        makeSession()
        connect()
        buds.push(HuaweiCommands.noiseControlRead, [HuaweiParameter(1, [0x00, 0x02])])
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
    }

    func testVoiceBoost() {
        var config = FakeHuaweiBuds.Config()
        config.noise = [HuaweiAwarenessLevel.normal, 0x02]
        makeSession(name: "HUAWEI FreeBuds Pro", config: config)
        connect()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        XCTAssertEqual(extra(HuaweiDeviceSession.voiceBoostSettingID), .toggle(false))
        XCTAssertEqual(session.snapshot.extras.first?.page, .sound)

        buds.clearLog()
        session.set(settingID: HuaweiDeviceSession.voiceBoostSettingID, value: .toggle(true))
        buds.run()
        XCTAssertEqual(buds.received, [HuaweiRequest.setNoiseLevel(mode: .awareness, level: 1),
                                       HuaweiRequest.noiseControl()])
        XCTAssertEqual(extra(HuaweiDeviceSession.voiceBoostSettingID), .toggle(true))

        // Hidden outside Awareness.
        session.setNoiseControl(.off)
        buds.run()
        XCTAssertNil(extra(HuaweiDeviceSession.voiceBoostSettingID))
        buds.clearLog()
        session.set(settingID: HuaweiDeviceSession.voiceBoostSettingID, value: .toggle(true))
        buds.run()
        XCTAssertEqual(buds.received, [])
    }

    func testSceneOrderTransparencyThenVoiceBoost() {
        var config = FakeHuaweiBuds.Config()
        config.noise = [0x00, 0x00]
        makeSession(name: "HUAWEI FreeBuds Pro 3", config: config)
        connect()
        buds.clearLog()
        session.setNoiseControl(.transparency)
        session.set(settingID: HuaweiDeviceSession.voiceBoostSettingID, value: .toggle(true))
        buds.run()
        XCTAssertEqual(buds.received.filter { $0.command == HuaweiCommands.noiseControlWrite }.map { $0.value(1) },
                       [[0x02, 0xFF], [0x02, 0x01]])
        XCTAssertEqual(extra(HuaweiDeviceSession.voiceBoostSettingID), .toggle(true))
    }

    // MARK: EQ

    func testEqualizerPreset() {
        makeSession()
        connect()
        buds.clearLog()
        session.setEqualizerPreset(id: 9)
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 9)
        buds.run()
        XCTAssertEqual(buds.received, [HuaweiRequest.setEqualizerPreset(9), HuaweiRequest.equalizer()])
        XCTAssertEqual(session.snapshot.equalizer?.currentPreset?.name, "Vocals")

        buds.clearLog()
        session.setEqualizerPreset(id: 5)  // not a 5i preset
        buds.run()
        XCTAssertEqual(buds.received, [])
    }

    func testCustomPresetShowsAsUnlisted() {
        var config = FakeHuaweiBuds.Config()
        config.equalizerCurrent = 101
        makeSession(config: config)
        connect()
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 101)
        XCTAssertNil(session.snapshot.equalizer?.currentPreset)
    }

    func testFreeBuds7SymphonyIsTheCapturedFrame() {
        var config = FakeHuaweiBuds.Config()
        config.equalizerCurrent = 5
        makeSession(name: "HUAWEI FreeBuds 7", config: config)
        connect()
        XCTAssertEqual(session.snapshot.equalizer?.presets.map(\.name),
                       ["Default", "Vocals", "Bass Boost", "Symphony", "Movie", "Podcast", "Game", "Sport"])
        buds.clearLog()
        session.setEqualizerPreset(id: 0xC9)
        buds.run()
        XCTAssertEqual(buds.receivedBytes.first, [UInt8](hex: HuaweiDumps.freeBuds7Symphony))
        XCTAssertEqual(buds.sentCommands, [HuaweiCommands.equalizerWrite, HuaweiCommands.equalizerRead])
        XCTAssertEqual(session.snapshot.equalizer?.currentPreset?.name, "Symphony")
    }

    func testPresetsFromTheBudsList() {
        var config = FakeHuaweiBuds.Config()
        config.equalizerAvailable = [1, 2, 9, 12]
        config.equalizerCurrent = 2
        makeSession(name: "HUAWEI FreeLace Pro 2", config: config)
        connect()
        XCTAssertEqual(session.snapshot.equalizer?.presets.map(\.name), ["Default", "Bass Boost", "Vocals", "Preset 12"])
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 2)
    }

    func testStudioWriteOnlyEqualizerAndOneBattery() {
        var config = FakeHuaweiBuds.Config()
        config.battery = HuaweiFrame.decode([UInt8](hex: HuaweiDumps.batteryReplyLegacy))!.parameters
        config.battery[1] = HuaweiParameter(3, [0x01])
        makeSession(name: "HUAWEI FreeBuds Studio", config: config)
        XCTAssertEqual(session.snapshot.equalizer?.presets.map(\.id), [1, 2, 3], "offered before connecting")
        XCTAssertNil(session.snapshot.equalizer?.currentID)
        connect()
        XCTAssertEqual(session.snapshot.form, .overEar)
        XCTAssertEqual(session.snapshot.batteries, HeadsetBatteries(single: HeadsetBattery(level: 0x40, isCharging: true)))
        XCTAssertFalse(buds.sentCommands.contains(HuaweiCommands.equalizerRead))
        buds.clearLog()
        session.setEqualizerPreset(id: 2)
        buds.run()
        XCTAssertEqual(buds.received, [HuaweiRequest.setEqualizerPreset(2)])
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 2)
        XCTAssertTrue(scheduler.activeDelays.filter { $0 == 2.0 }.isEmpty, "a write-only preset isn't waited for")
    }

    // MARK: Settings

    func testSettingWritesAreTheDumpedFrames() {
        makeSession()
        connect()

        buds.clearLog()
        session.set(settingID: HuaweiDeviceSession.autoPauseSettingID, value: .toggle(true))
        buds.run()
        XCTAssertEqual(buds.receivedBytes, [[UInt8](hex: HuaweiDumps.autoPauseWriteOn)])
        XCTAssertEqual(extra(HuaweiDeviceSession.autoPauseSettingID), .toggle(true))

        buds.clearLog()
        session.set(settingID: HuaweiDeviceSession.soundQualitySettingID,
                    value: .choice(id: "1", options: []))
        buds.run()
        XCTAssertEqual(buds.receivedBytes, [[UInt8](hex: HuaweiDumps.soundQualityWriteQuality),
                                            [UInt8](hex: HuaweiDumps.soundQualityRead)])
        XCTAssertEqual(choice(HuaweiDeviceSession.soundQualitySettingID)?.current, "1")

        buds.clearLog()
        session.set(settingID: HuaweiDeviceSession.lowLatencySettingID, value: .toggle(true))
        buds.run()
        XCTAssertEqual(buds.receivedBytes, [[UInt8](hex: HuaweiDumps.lowLatencyWriteOn)])
        XCTAssertEqual(extra(HuaweiDeviceSession.lowLatencySettingID), .toggle(true))
        // Read back a second later (low_latency.py).
        scheduler.fire(delay: 1.0)
        buds.run()
        XCTAssertEqual(buds.receivedBytes.last, [UInt8](hex: HuaweiDumps.lowLatencyRead))
        XCTAssertEqual(extra(HuaweiDeviceSession.lowLatencySettingID), .toggle(true))

        buds.clearLog()
        session.set(settingID: HuaweiDeviceSession.dualConnectSettingID, value: .toggle(false))
        buds.run()
        XCTAssertEqual(buds.received, [HuaweiRequest.setDualConnect(false), HuaweiRequest.dualConnect()])
        XCTAssertEqual(extra(HuaweiDeviceSession.dualConnectSettingID), .toggle(false))
    }

    func testLowLatencyReadBackShowsWhatTheBudsKept() {
        makeSession()
        connect()
        session.set(settingID: HuaweiDeviceSession.lowLatencySettingID, value: .toggle(true))
        buds.run()
        buds.config.lowLatency = 0  // the buds turned it back off
        scheduler.fire(delay: 1.0)
        buds.run()
        XCTAssertEqual(extra(HuaweiDeviceSession.lowLatencySettingID), .toggle(false))
    }

    // MARK: Per-model sets

    func testFreeBuds7LinkedDoubleTapWithoutWaiting() {
        var config = FakeHuaweiBuds.Config()
        config.silent = [HuaweiCommands.doubleTapWrite, HuaweiCommands.tripleTapWrite]
        makeSession(name: "HUAWEI FreeBuds 7", config: config)
        connect()
        XCTAssertNotNil(extra(HuaweiDeviceSession.doubleTapLinkedID))
        XCTAssertNil(extra(HuaweiDeviceSession.doubleTapLeftID))
        XCTAssertNil(extra(HuaweiDeviceSession.doubleTapRightID))
        XCTAssertEqual(session.snapshot.extras.first { $0.id == HuaweiDeviceSession.doubleTapLinkedID }?.title,
                       "Double Tap")
        buds.clearLog()
        session.set(settingID: HuaweiDeviceSession.doubleTapLinkedID, value: .choice(id: "7", options: []))
        session.set(settingID: HuaweiDeviceSession.autoPauseSettingID, value: .toggle(true))
        buds.run()
        XCTAssertEqual(buds.received.first, HuaweiFrame(HuaweiCommands.doubleTapWrite,
                                                        [HuaweiParameter(1, [0x07]), HuaweiParameter(2, [0x07])]))
        XCTAssertEqual(buds.sentCommands, [HuaweiCommands.doubleTapWrite, HuaweiCommands.autoPauseWrite],
                       "the next request doesn't wait for the unanswered write")
        XCTAssertEqual(choice(HuaweiDeviceSession.doubleTapLinkedID)?.current, "7")
    }

    func testFreeBuds3OwnDoubleTapTable() {
        var config = FakeHuaweiBuds.Config()
        // test_buds3.py: left 0 (assistant), right 3 (switch noise control), options 0, 1, 3, 4, -1.
        config.gestures[HuaweiCommands.doubleTapRead] = [HuaweiParameter(1, [0x00]), HuaweiParameter(2, [0x03]),
                                                         HuaweiParameter(3, [0x00, 0x01, 0x03, 0x04, 0xFF])]
        makeSession(name: "FreeBuds 3", config: config)
        connect()
        XCTAssertEqual(buds.sentCommands, [HuaweiCommands.battery, HuaweiCommands.deviceInfo, HuaweiCommands.doubleTapRead])
        XCTAssertNil(session.snapshot.noiseControl)
        XCTAssertEqual(choice(HuaweiDeviceSession.doubleTapRightID)?.current, "3")
        XCTAssertEqual(choice(HuaweiDeviceSession.doubleTapRightID)?.options, ["0", "1", "3", "4", "-1"])
        buds.clearLog()
        session.set(settingID: HuaweiDeviceSession.doubleTapRightID, value: .choice(id: "4", options: []))
        buds.run()
        // test_buds3.py: change_rq(011F, [(2, 4)]).
        XCTAssertEqual(buds.received, [HuaweiFrame(HuaweiCommands.doubleTapWrite, [HuaweiParameter(2, [0x04])])])
    }

    func testSE2LongTapInCallOnly() {
        var config = FakeHuaweiBuds.Config()
        config.gestures[HuaweiCommands.longTapRead] = [HuaweiParameter(1, [0x0A]), HuaweiParameter(2, [0x0A]),
                                                       HuaweiParameter(4, [0xFF])]
        makeSession(name: "HUAWEI FreeBuds SE 2", config: config)
        connect()
        XCTAssertFalse(buds.sentCommands.contains(HuaweiCommands.longTapNoiseRead))
        XCTAssertNil(extra(HuaweiDeviceSession.longTapLeftID))
        XCTAssertNil(extra(HuaweiDeviceSession.longTapRightID))
        XCTAssertEqual(choice(HuaweiDeviceSession.longTapInCallID)?.current, "-1")
        buds.clearLog()
        session.set(settingID: HuaweiDeviceSession.longTapInCallID, value: .choice(id: "0", options: []))
        buds.run()
        XCTAssertEqual(buds.received, [HuaweiFrame(HuaweiCommands.longTapWrite, [HuaweiParameter(4, [0x00])])])
    }

    func testFreeLaceProLegacyGesturesAndNoiseChange() {
        var config = FakeHuaweiBuds.Config()
        config.gestures[HuaweiCommands.doubleTapRead] = [HuaweiParameter(1, [0x0C])]
        config.gestures[HuaweiCommands.longTapRead] = [HuaweiParameter(1, [0x05])]
        makeSession(name: "HUAWEI FreeLace Pro", config: config)
        connect()
        XCTAssertEqual(choice(HuaweiDeviceSession.powerButtonID)?.current, "12")
        XCTAssertEqual(choice(HuaweiDeviceSession.longTapBothID)?.options, ["3", "5", "6", "-1"])
        XCTAssertNil(extra(HuaweiDeviceSession.doubleTapLeftID))

        buds.clearLog()
        session.set(settingID: HuaweiDeviceSession.longTapBothID, value: .choice(id: "3", options: []))
        session.set(settingID: HuaweiDeviceSession.powerButtonID, value: .choice(id: "-1", options: []))
        buds.run()
        XCTAssertEqual(buds.received, [
            HuaweiFrame(HuaweiCommands.longTapWrite, [HuaweiParameter(1, [0x03]), HuaweiParameter(2, [0x03])]),
            HuaweiFrame(HuaweiCommands.doubleTapWrite, [HuaweiParameter(1, [0xFF]), HuaweiParameter(2, [0xFF])])
        ])

        // anc.py legacy change: 2B 03 with type 1 = 0…2 means "read the mode again".
        buds.clearLog()
        buds.config.noise = [0x00, 0x02]
        buds.push(HuaweiCommands.stateNotify, [HuaweiParameter(1, [0x02])])
        buds.run()
        XCTAssertEqual(buds.sentCommands, [HuaweiCommands.noiseControlRead])
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
    }

    func testFreeLaceProWaitsLongerBeforeTheHandshake() {
        makeSession(name: "HUAWEI FreeLace Pro", timing: .live)
        buds.connect()
        buds.run()
        XCTAssertEqual(buds.sentCommands, [])
        XCTAssertTrue(scheduler.activeDelays.contains(2))
        scheduler.fire(delay: 2)
        buds.run()
        XCTAssertEqual(buds.sentCommands.first, HuaweiCommands.battery)

        makeSession(timing: .live)
        buds.connect()
        XCTAssertTrue(scheduler.activeDelays.contains(0.35))
    }

    func testFreeClipOnThePro3ListWithoutNoiseControl() {
        var config = FakeHuaweiBuds.Config()
        config.noise = nil
        makeSession(name: "HUAWEI FreeClip", config: config)
        connect()
        XCTAssertEqual(readyCount, 0, "waits for the noise-control read")
        drainTimeouts()  // the read is dropped; the ready timeout fires
        XCTAssertNil(session.snapshot.noiseControl, "shown only once the buds report it")
        XCTAssertEqual(readyCount, 1)
        XCTAssertNotNil(session.snapshot.equalizer)
    }

    // MARK: Unknown models

    func testUnknownModelGetsBatteryAndFirmwareOnly() {
        makeSession(name: "HUAWEI FreeBuds 9")
        connect()
        XCTAssertEqual(buds.sentCommands, [HuaweiCommands.battery, HuaweiCommands.deviceInfo])
        let s = session.snapshot
        XCTAssertNil(s.modelName)
        XCTAssertEqual(s.batteries.left, HeadsetBattery(level: 0x10))
        XCTAssertEqual(s.firmwareVersion, "1.9.0.196")
        XCTAssertNil(s.noiseControl)
        XCTAssertNil(s.equalizer)
        XCTAssertEqual(s.extras, [])
        XCTAssertEqual(readyCount, 1)

        // Updates for features it doesn't have are ignored.
        buds.push(HuaweiCommands.noiseControlRead, [HuaweiParameter(1, [0x00, 0x01])])
        buds.push(HuaweiCommands.wearNotify, [HuaweiParameter(1, [1]), HuaweiParameter(2, [1])])
        buds.run()
        XCTAssertNil(session.snapshot.noiseControl)
        XCTAssertNil(session.snapshot.wear)
        buds.clearLog()
        session.setNoiseControl(.off)
        session.setEqualizerPreset(id: 1)
        session.set(settingID: HuaweiDeviceSession.swipeID, value: .choice(id: "-1", options: []))
        session.refreshStatus()
        buds.run()
        XCTAssertEqual(buds.sentCommands, [HuaweiCommands.battery])
    }

    // MARK: Updates from the buds

    func testWearingNotifications() {
        makeSession()
        connect()
        buds.push(HuaweiCommands.wearNotify, [HuaweiParameter(1, [1]), HuaweiParameter(2, [1])])
        buds.run()
        XCTAssertEqual(session.snapshot.wear, HeadsetWearState(leftInEar: true, rightInEar: true))
        buds.push(HuaweiCommands.wearNotify, [HuaweiParameter(1, [0]), HuaweiParameter(2, [0])])
        buds.run()
        XCTAssertEqual(session.snapshot.wear, HeadsetWearState(leftInEar: false, rightInEar: false))
        buds.push(HuaweiCommands.wearNotify, [HuaweiParameter(1, [1]), HuaweiParameter(2, [0])])
        buds.run()
        XCTAssertEqual(session.snapshot.wear, HeadsetWearState(leftInEar: nil, rightInEar: nil),
                       "which flag is which earbud isn't known")
        buds.push(HuaweiCommands.stateNotify, [HuaweiParameter(8, [1])])
        buds.run()
        XCTAssertEqual(session.snapshot.wear, HeadsetWearState(leftInEar: true, rightInEar: true))
        buds.push(HuaweiCommands.stateNotify, [HuaweiParameter(9, [0])])
        buds.run()
        XCTAssertEqual(session.snapshot.wear, HeadsetWearState(leftInEar: nil, rightInEar: nil))
    }

    func testNoWearingOnModelsWithoutTheHandler() {
        makeSession(name: "HUAWEI FreeBuds SE")
        connect()
        buds.push(HuaweiCommands.wearNotify, [HuaweiParameter(1, [1]), HuaweiParameter(2, [1])])
        buds.run()
        XCTAssertNil(session.snapshot.wear)
    }

    func testBatteryNotificationAndLogsAndChunks() {
        var config = FakeHuaweiBuds.Config()
        config.chunkSize = 3
        makeSession(config: config)
        connect()
        XCTAssertEqual(session.snapshot.batteries.left, HeadsetBattery(level: 0x10))
        buds.push(HuaweiCommands.logs, [HuaweiParameter(1, Array("log line".utf8))])
        buds.push(HuaweiCommands.batteryNotify, [HuaweiParameter(1, [0x50]), HuaweiParameter(2, [0x50, 0x46, 0x64])])
        buds.run()
        XCTAssertEqual(session.snapshot.batteries.right, HeadsetBattery(level: 0x46))
        XCTAssertEqual(session.snapshot.batteries.chargingCase, HeadsetBattery(level: 100))
        XCTAssertFalse(logLines.contains { $0.hasPrefix("framing") })
    }

    func testPeriodicBatteryRead() {
        makeSession(timing: { var t = HuaweiDeviceSession.Timing(); t.refreshInterval = 60; return t }())
        connect()
        buds.clearLog()
        scheduler.fire(delay: 60)
        buds.run()
        XCTAssertEqual(buds.sentCommands, [HuaweiCommands.battery])
        XCTAssertTrue(scheduler.activeDelays.contains(60))
    }

    // MARK: Queue, retries, silent link

    func testIntentsQueueWhileClosedAndCoalesce() {
        makeSession()
        session.setNoiseControl(.transparency)
        session.setNoiseControl(deep)
        session.setEqualizerPreset(id: 3)
        XCTAssertEqual(session.queuedIntents, [.setNoiseControl(deep), .setEqualizerPreset(3)])
        XCTAssertEqual(buds.openCalls, 1)
        buds.run()
        XCTAssertTrue(session.queuedIntents.isEmpty)
        let commands = buds.sentCommands
        XCTAssertEqual(Array(commands.prefix(5)), [HuaweiCommands.battery, HuaweiCommands.noiseControlWrite,
                                                   HuaweiCommands.noiseControlWrite, HuaweiCommands.noiseControlRead,
                                                   HuaweiCommands.equalizerWrite])
        XCTAssertEqual(session.snapshot.noiseControl?.current, deep)
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 3)
    }

    func testFailedOpenDropsIntents() {
        makeSession()
        buds.opensSucceed = false
        session.setNoiseControl(.off)
        buds.run()
        XCTAssertTrue(session.queuedIntents.isEmpty)
        XCTAssertEqual(session.snapshot.lastError, "refused")
        XCTAssertFalse(session.snapshot.isConnecting)
    }

    func testUnansweredReadIsRetriedThenDropped() {
        var config = FakeHuaweiBuds.Config()
        config.silent = [HuaweiCommands.equalizerRead]
        makeSession(config: config)
        connect()
        XCTAssertEqual(buds.sentCommands.last, HuaweiCommands.equalizerRead)
        scheduler.fire(delay: 2.0)
        buds.run()
        XCTAssertEqual(buds.sentCommands.filter { $0 == HuaweiCommands.equalizerRead }.count, 2)
        scheduler.fire(delay: 2.0)
        buds.run()
        XCTAssertTrue(logLines.contains { $0.contains("no reply to 2B 4A; dropped") })
        XCTAssertEqual(buds.sentCommands.last, HuaweiCommands.swipeRead, "the rest still runs")
        XCTAssertNil(session.snapshot.equalizer)
    }

    func testSilentLink() {
        var config = FakeHuaweiBuds.Config()
        config.silent = [HuaweiCommands.battery]
        makeSession(config: config)
        connect()
        drainTimeouts()
        XCTAssertEqual(silentLinks, 1)
        XCTAssertFalse(session.snapshot.isHandshakeComplete)
        XCTAssertEqual(buds.sentCommands, [HuaweiCommands.battery, HuaweiCommands.battery])
    }

    func testCloseAndReconnect() {
        makeSession()
        connect()
        buds.close()
        XCTAssertFalse(session.snapshot.isChannelOpen)
        XCTAssertFalse(session.snapshot.isHandshakeComplete)
        session.setNoiseControl(.transparency)
        XCTAssertEqual(session.queuedIntents, [.setNoiseControl(.transparency)])
        buds.run()
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        XCTAssertEqual(readyCount, 1, "announced once per connection")
    }

    func testReadyWaitsForNoiseControl() {
        var config = FakeHuaweiBuds.Config()
        config.silent = [HuaweiCommands.noiseControlRead]
        makeSession(config: config)
        connect()
        XCTAssertEqual(readyCount, 0)
        scheduler.fire(delay: 2.0)  // the read's retry and the ready timeout share the delay
        buds.run()
        XCTAssertEqual(readyCount, 1)
    }

    func testTransportKindIsSPP() {
        makeSession()
        XCTAssertEqual(session.transportKind, .rfcomm(serviceUUIDs: ["00001101-0000-1000-8000-00805F9B34FB"]))
    }
}
