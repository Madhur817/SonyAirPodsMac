//
//  SamsungDeviceSessionTests.swift
//  HeadsetCoreTests
//
//  SamsungDeviceSession against FakeGalaxyBuds: handshake from a pushed or
//  requested status, model lookup, batteries, charging and wear, noise
//  control on each kind of model with acknowledgements, pushes, refusals and
//  retries, EQ, touch lock, queued intents, split and joined reads, unknown
//  models and the ready moment.
//

import XCTest
@testable import HeadsetCore

final class SamsungDeviceSessionTests: XCTestCase {

    private var scheduler: HeadsetManualScheduler!
    private var buds: FakeGalaxyBuds!
    private var session: SamsungDeviceSession!
    private var readyCount = 0
    private var silentLinks = 0
    private var logLines: [String] = []

    private let light = HeadsetNoiseSelection(.noiseCancelling, level: .light)
    private let deep = HeadsetNoiseSelection(.noiseCancelling, level: .deep)

    private func makeSession(name: String = "Galaxy Buds Pro (9C1D)", serviceUUIDs: [String] = [],
                             config: FakeGalaxyBuds.Config = .budsPro(),
                             timing: SamsungDeviceSession.Timing = .init()) {
        scheduler = HeadsetManualScheduler()
        buds = FakeGalaxyBuds(config)
        session = SamsungDeviceSession(deviceName: name, serviceUUIDs: serviceUUIDs, transport: buds,
                                       scheduler: scheduler, timing: timing)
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

    /// Fires the reply timer until the session gives up on silent writes.
    private func drainTimeouts() {
        for _ in 0..<10 {
            scheduler.fire(delay: 1.0)
            buds.run()
        }
    }

    private var touchLock: HeadsetSetting? {
        session.snapshot.extras.first { $0.id == SamsungSetting.touchLock }
    }

    // MARK: Handshake and status

    func testHandshakeAndStatusBudsPro() {
        makeSession()
        connect()
        let s = session.snapshot
        XCTAssertTrue(s.isHandshakeComplete)
        XCTAssertFalse(s.isConnecting)
        XCTAssertTrue(s.isChannelOpen)
        XCTAssertEqual(s.brand, .samsung)
        XCTAssertEqual(s.form, .earbuds)
        XCTAssertEqual(s.modelName, "Galaxy Buds Pro")
        XCTAssertEqual(session.statusRevision, 10)
        XCTAssertEqual(s.batteries.left, HeadsetBattery(level: 89))
        XCTAssertEqual(s.batteries.right, HeadsetBattery(level: 94))
        XCTAssertEqual(s.batteries.chargingCase, HeadsetBattery(level: 100))
        XCTAssertNil(s.batteries.single)
        XCTAssertEqual(s.wear, HeadsetWearState(leftInEar: true, rightInEar: false))
        XCTAssertEqual(s.noiseControl?.current, .off)
        XCTAssertEqual(s.noiseControl?.modes, [.noiseCancelling, .transparency, .off])
        XCTAssertEqual(s.noiseControl?.noiseCancellingLevels, [.light, .deep])
        XCTAssertEqual(s.equalizer?.currentPreset?.name, "Bass Boost")
        XCTAssertNil(s.equalizer?.bands)
        XCTAssertEqual(touchLock, HeadsetSetting(id: "samsung.touchLock", title: "Lock touch controls",
                                                 page: .controls, value: .toggle(false)))
        XCTAssertEqual(readyCount, 1)
    }

    func testHandshakeSendsStatusRequestThenManagerInfoOnce() {
        makeSession()
        connect()
        XCTAssertEqual(buds.sentIDs(), [SamsungMessage.extendedStatus, SamsungMessage.managerInfo])
        XCTAssertEqual(buds.sent(SamsungMessage.extendedStatus).first?.payload, [])
        XCTAssertEqual(buds.sent(SamsungMessage.managerInfo).first?.payload, [0x01, 0x01, 0x22])
        XCTAssertTrue(buds.received.allSatisfy { $0.flags == 0 })
        // Later statuses don't repeat MANAGER_INFO.
        buds.pushExtendedStatus()
        buds.run()
        drainTimeouts()
        XCTAssertEqual(buds.sent(SamsungMessage.managerInfo).count, 1)
    }

    func testHandshakeFromRequestWhenTheBudsDontPush() {
        var config = FakeGalaxyBuds.Config.buds2Pro()
        config.pushesStatusOnConnect = false
        makeSession(name: "Galaxy Buds2 Pro (D3F1)", config: config)
        connect()
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        XCTAssertEqual(session.snapshot.modelName, "Galaxy Buds2 Pro")
        XCTAssertEqual(session.snapshot.batteries.chargingCase, HeadsetBattery(level: 88))
        XCTAssertEqual(session.snapshot.wear, HeadsetWearState(leftInEar: false, rightInEar: false))
    }

    func testPushedStatusAnswersTheRequest() {
        var config = FakeGalaxyBuds.Config.budsPro()
        config.answersStatusRequest = false
        makeSession(config: config)
        connect()
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        drainTimeouts()
        XCTAssertEqual(buds.sent(SamsungMessage.extendedStatus).count, 1)  // no resend
    }

    func testSettleDelayAndNoRequestAfterAPush() {
        var timing = SamsungDeviceSession.Timing()
        timing.settleDelay = 0.3
        makeSession(timing: timing)
        connect()  // the buds push their status at once
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        scheduler.fire(delay: 0.3)
        buds.run()
        XCTAssertTrue(buds.sent(SamsungMessage.extendedStatus).isEmpty)
        XCTAssertEqual(buds.sentIDs(), [SamsungMessage.managerInfo])
    }

    func testSettleDelayThenRequest() {
        var config = FakeGalaxyBuds.Config.budsPro()
        config.pushesStatusOnConnect = false
        var timing = SamsungDeviceSession.Timing()
        timing.settleDelay = 0.3
        makeSession(config: config, timing: timing)
        connect()
        XCTAssertTrue(buds.received.isEmpty)
        scheduler.fire(delay: 0.3)
        buds.run()
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
    }

    func testSilentLinkMovesOn() {
        var config = FakeGalaxyBuds.Config.budsPro()
        config.pushesStatusOnConnect = false
        config.answersStatusRequest = false
        var timing = SamsungDeviceSession.Timing()
        timing.silentLinkTimeout = 8
        makeSession(config: config, timing: timing)
        connect()
        XCTAssertFalse(session.snapshot.isHandshakeComplete)
        scheduler.fire(delay: 8)
        XCTAssertEqual(silentLinks, 1)
        XCTAssertEqual(session.snapshot.lastError, "The earbuds didn't answer on this connection.")
    }

    func testNoSilentLinkOnceBytesArrive() {
        var timing = SamsungDeviceSession.Timing()
        timing.silentLinkTimeout = 8
        makeSession(timing: timing)
        connect()
        scheduler.fire(delay: 8)
        XCTAssertEqual(silentLinks, 0)
    }

    func testNoStatusAtAllStillCompletesTheHandshake() {
        var config = FakeGalaxyBuds.Config.budsPro()
        config.pushesStatusOnConnect = false
        config.answersStatusRequest = false
        makeSession(config: config)
        session.setEqualizerPreset(id: 2)  // queued until the handshake; opens the channel
        buds.run()
        drainTimeouts()
        XCTAssertEqual(buds.sent(SamsungMessage.extendedStatus).count, 2)  // one retry
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        XCTAssertEqual(buds.sent(SamsungMessage.equalizer).first?.payload, [0x02])
        scheduler.fire(delay: 2.0)
        XCTAssertEqual(readyCount, 1)
    }

    func testUnknownModelGetsTheHeadOnly() {
        makeSession(name: "Galaxy Buds3 Pro (1A2B)", config: .buds2Pro())
        connect()
        let s = session.snapshot
        XCTAssertTrue(s.isHandshakeComplete)
        XCTAssertNil(session.model)
        XCTAssertNil(s.modelName)
        XCTAssertNil(s.noiseControl)
        XCTAssertNil(s.equalizer)
        XCTAssertTrue(s.extras.isEmpty)
        XCTAssertEqual(s.batteries.left, HeadsetBattery(level: 100))
        XCTAssertEqual(s.batteries.chargingCase, HeadsetBattery(level: 88))
        XCTAssertEqual(s.wear, HeadsetWearState(leftInEar: false, rightInEar: false))
        XCTAssertEqual(readyCount, 1)
        // Nothing to write.
        session.setNoiseControl(.noiseCancelling)
        session.setEqualizerPreset(id: 1)
        session.set(settingID: SamsungSetting.touchLock, value: .toggle(true))
        buds.run()
        XCTAssertEqual(buds.sentIDs(), [SamsungMessage.extendedStatus, SamsungMessage.managerInfo])
    }

    func testUnknownDeviceIDBeatsAKnownName() {
        makeSession(name: "Galaxy Buds Pro (X)",
                    serviceUUIDs: [SamsungProtocol.deviceIDServicePrefix + "0154"])  // Buds3 Pro
        XCTAssertNil(session.model)
        XCTAssertNil(session.snapshot.noiseControl)
        XCTAssertNil(session.snapshot.equalizer)
    }

    func testDeviceIDNamesRenamedBuds() {
        makeSession(name: "Kitchen buds", serviceUUIDs: [SamsungProtocol.deviceIDServicePrefix + "0146"],
                    config: .buds2Pro())
        XCTAssertEqual(session.snapshot.modelName, "Galaxy Buds2 Pro")
        XCTAssertEqual(session.snapshot.displayName, "Kitchen buds")
        connect()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
    }

    func testDriverIdentity() {
        makeSession()
        XCTAssertEqual(session.brand, .samsung)
        XCTAssertEqual(session.transportKind, .rfcomm(serviceUUIDs: [SamsungProtocol.serviceUUID,
                                                                    SamsungProtocol.serialPortServiceUUID]))
        // Known before the handshake, from the name.
        XCTAssertEqual(session.snapshot.modelName, "Galaxy Buds Pro")
        XCTAssertNil(session.snapshot.noiseControl?.current)
    }

    // MARK: Batteries, charging, wear

    func testStatusPushWithCharging() {
        makeSession(name: "Galaxy Buds2 (77AB)", config: .buds2())  // revision 10: charging reported
        connect()
        buds.pushStatus(left: 40, right: 41, chargingCase: 70, placement: 0x31, charging: 0x11)
        buds.run()
        let b = session.snapshot.batteries
        XCTAssertEqual(b.left, HeadsetBattery(level: 40, isCharging: true))
        XCTAssertEqual(b.right, HeadsetBattery(level: 41))
        XCTAssertEqual(b.chargingCase, HeadsetBattery(level: 70, isCharging: true))
        XCTAssertEqual(session.snapshot.wear, HeadsetWearState(leftInEar: false, rightInEar: true))
    }

    func testChargingIgnoredBeforeItsRevision() {
        var config = FakeGalaxyBuds.Config.buds2()
        config.status[0] = 9  // Buds2 report charging from revision 10
        makeSession(name: "Galaxy Buds2 (77AB)", config: config)
        connect()
        buds.pushStatus(left: 40, right: 41, chargingCase: 70, placement: 0x11, charging: 0x15)
        buds.run()
        XCTAssertEqual(session.snapshot.batteries.left?.isCharging, false)
        XCTAssertEqual(session.snapshot.batteries.chargingCase?.isCharging, false)
    }

    func testChargingIgnoredOnModelsWithoutIt() {
        makeSession()  // Buds Pro
        connect()
        buds.pushStatus(left: 40, right: 41, chargingCase: 70, placement: 0x11, charging: 0x15)
        buds.run()
        XCTAssertEqual(session.snapshot.batteries.left, HeadsetBattery(level: 40))
        XCTAssertEqual(session.snapshot.batteries.chargingCase, HeadsetBattery(level: 70))
    }

    func testChargingFromTheFEStatusPushOnly() {
        makeSession(name: "Galaxy Buds FE (0A0B)", config: .budsFE())
        connect()
        XCTAssertEqual(session.snapshot.batteries.left, HeadsetBattery(level: 58))
        XCTAssertNil(session.snapshot.batteries.chargingCase)  // 0: not known
        buds.pushStatus(left: 58, right: 89, chargingCase: 30, placement: 0x33, charging: 0x01)
        buds.run()
        XCTAssertEqual(session.snapshot.batteries.chargingCase, HeadsetBattery(level: 30, isCharging: true))
    }

    func testDisconnectedBudHasNoBatteryAndCaseIsKept() {
        makeSession()
        connect()
        buds.pushStatus(left: 0, right: 80, chargingCase: 0, placement: 0x01)
        buds.run()
        let s = session.snapshot
        XCTAssertNil(s.batteries.left)
        XCTAssertEqual(s.batteries.right, HeadsetBattery(level: 80))
        XCTAssertEqual(s.batteries.chargingCase, HeadsetBattery(level: 100))  // last known
        XCTAssertEqual(s.wear, HeadsetWearState(leftInEar: nil, rightInEar: true))
        buds.pushStatus(left: 0, right: 0, chargingCase: 0, placement: 0x00)
        buds.run()
        XCTAssertNil(session.snapshot.wear)
    }

    // MARK: Noise control

    func testNoiseControlWriteAndAcknowledgement() {
        makeSession(name: "Galaxy Buds2 Pro (D3F1)", config: .buds2Pro())
        connect()
        session.setNoiseControl(.noiseCancelling)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)  // optimistic
        buds.run()
        XCTAssertEqual(buds.sent(SamsungMessage.noiseControls).map { $0.payload }, [[0x01]])
        XCTAssertEqual(buds.config.status[12], 0x01)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
        session.setNoiseControl(.transparency)
        buds.run()
        XCTAssertEqual(buds.sent(SamsungMessage.noiseControls).last?.payload, [0x02])
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        session.setNoiseControl(.off)
        buds.run()
        XCTAssertEqual(buds.sent(SamsungMessage.noiseControls).last?.payload, [0x00])
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
        XCTAssertNil(session.snapshot.lastError)
    }

    func testNoiseLevelsBudsPro() {
        makeSession()
        connect()
        XCTAssertEqual(buds.config.status[24], 0x01)  // high
        session.setNoiseControl(light)
        buds.run()
        XCTAssertEqual(buds.received.suffix(2).map { $0.id }, [SamsungMessage.noiseControls,
                                                                SamsungMessage.noiseReductionLevel])
        XCTAssertEqual(buds.received.suffix(2).map { $0.payload }, [[0x01], [0x00]])
        XCTAssertEqual(session.snapshot.noiseControl?.current, light)
        session.setNoiseControl(deep)
        buds.run()
        XCTAssertEqual(buds.received.last?.payload, [0x01])
        XCTAssertEqual(session.snapshot.noiseControl?.current, deep)
        // Plain noise cancelling sends only the mode and keeps the level.
        session.setNoiseControl(.off)
        buds.run()
        let before = buds.received.count
        session.setNoiseControl(.noiseCancelling)
        XCTAssertEqual(session.snapshot.noiseControl?.current, deep)
        buds.run()
        XCTAssertEqual(buds.received.dropFirst(before).map { $0.id }, [SamsungMessage.noiseControls])
        XCTAssertEqual(session.snapshot.noiseControl?.current, deep)
    }

    func testOneWriteInFlight() {
        makeSession()
        connect()
        let before = buds.received.count
        session.setNoiseControl(light)
        // Only the mode has gone out; the level waits for its answer.
        XCTAssertEqual(buds.received.count, before + 1)
        buds.run()
        XCTAssertEqual(buds.received.count, before + 2)
    }

    func testPushFromTheBuds() {
        makeSession(name: "Galaxy Buds2 Pro (D3F1)", config: .buds2Pro())
        connect()
        buds.push(SamsungMessage.noiseControlsUpdate, [0x02])
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        buds.push(SamsungMessage.noiseControlsUpdate, [0x03])  // adaptive: not this model's
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
    }

    func testPushAfterWriteConfirmsIt() {
        var config = FakeGalaxyBuds.Config.buds2Pro()
        config.pushesAfterWrites = true
        makeSession(name: "Galaxy Buds2 Pro (D3F1)", config: config)
        connect()
        session.setNoiseControl(.noiseCancelling)
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
        drainTimeouts()
        XCTAssertEqual(buds.sent(SamsungMessage.noiseControls).count, 1)
    }

    func testRefusalRevertsAndExplains() {
        var config = FakeGalaxyBuds.Config.buds2Pro()
        config.acceptedModes = [0, 1]
        makeSession(name: "Galaxy Buds2 Pro (D3F1)", config: config)
        connect()
        session.setNoiseControl(.transparency)
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
        XCTAssertEqual(session.snapshot.lastError, "The earbuds refused the noise-control change.")
        session.setNoiseControl(.noiseCancelling)
        buds.run()
        XCTAssertNil(session.snapshot.lastError)
    }

    func testAcknowledgementWithTheOldValueReverts() {
        var config = FakeGalaxyBuds.Config.buds2Pro()
        config.ignoresNoiseWrites = true
        makeSession(name: "Galaxy Buds2 Pro (D3F1)", config: config)
        connect()
        session.setNoiseControl(.noiseCancelling)
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
    }

    func testUnansweredWriteIsResentThenReverted() {
        var config = FakeGalaxyBuds.Config.buds2Pro()
        config.silentIDs = [SamsungMessage.noiseControls]
        makeSession(name: "Galaxy Buds2 Pro (D3F1)", config: config)
        connect()
        session.setNoiseControl(.noiseCancelling)
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
        drainTimeouts()
        XCTAssertEqual(buds.sent(SamsungMessage.noiseControls).count, 3)  // two resends
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
    }

    func testStaleStatusDuringAWriteIsHeld() {
        var config = FakeGalaxyBuds.Config.buds2Pro()
        config.silentIDs = [SamsungMessage.noiseControls]
        makeSession(name: "Galaxy Buds2 Pro (D3F1)", config: config)
        connect()
        session.setNoiseControl(.noiseCancelling)
        buds.pushExtendedStatus()  // still says Off
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
        buds.push(SamsungMessage.acknowledgement, [SamsungMessage.noiseControls, 0x01])
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
    }

    func testOptionNotOfferedIsIgnored() {
        makeSession(name: "Galaxy Buds2 Pro (D3F1)", config: .buds2Pro())
        connect()
        let before = buds.received.count
        session.setNoiseControl(.adaptive)
        session.setNoiseControl(light)
        buds.run()
        XCTAssertEqual(buds.received.count, before)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
    }

    func testBuds4ProAdaptive() {
        makeSession(name: "Galaxy Buds4 Pro (55AA)", config: .buds4Pro())
        connect()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
        XCTAssertEqual(session.snapshot.noiseControl?.modes, [.noiseCancelling, .transparency, .adaptive, .off])
        session.setNoiseControl(.adaptive)
        buds.run()
        XCTAssertEqual(buds.sent(SamsungMessage.noiseControls).last?.payload, [0x03])
        XCTAssertEqual(session.snapshot.noiseControl?.current, .adaptive)
        XCTAssertNil(session.snapshot.noiseControl?.noiseCancellingLevels.first)
    }

    func testBudsPlusAmbientToggle() {
        makeSession(name: "Galaxy Buds+ (A1B2)", config: .budsPlus())
        connect()
        let s = session.snapshot
        XCTAssertEqual(s.modelName, "Galaxy Buds+")
        XCTAssertEqual(s.noiseControl?.modes, [.transparency, .off])
        XCTAssertEqual(s.noiseControl?.current, .off)
        XCTAssertNil(s.batteries.chargingCase)  // the capture's 101
        XCTAssertEqual(s.equalizer?.currentPreset?.name, "Dynamic")
        XCTAssertEqual(touchLock?.value, .toggle(false))
        session.setNoiseControl(.transparency)
        buds.run()
        XCTAssertEqual(buds.sent(SamsungMessage.setAmbientMode).map { $0.payload }, [[0x01]])
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        XCTAssertEqual(buds.config.status[8], 0x01)
        // The buds turn it off themselves.
        buds.push(SamsungMessage.ambientModeUpdated, [0x00])
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
        session.setNoiseControl(.noiseCancelling)  // not offered
        buds.run()
        XCTAssertTrue(buds.sent(SamsungMessage.noiseControls).isEmpty)
    }

    func testBudsLiveNoiseReductionToggle() {
        makeSession(name: "Galaxy Buds Live (1F2E)", config: .budsLive())
        connect()
        XCTAssertEqual(session.snapshot.noiseControl?.modes, [.noiseCancelling, .off])
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
        session.setNoiseControl(.off)
        buds.run()
        XCTAssertEqual(buds.sent(SamsungMessage.setNoiseReduction).map { $0.payload }, [[0x00]])
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
        buds.push(SamsungMessage.noiseReductionModeUpdate, [0x01])
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
        // Pushes of other models' kinds are ignored.
        buds.push(SamsungMessage.noiseControlsUpdate, [0x02])
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
    }

    // MARK: EQ

    func testEqualizerPreset() {
        makeSession()
        connect()
        session.setEqualizerPreset(id: 4)
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 4)
        buds.run()
        XCTAssertEqual(buds.sent(SamsungMessage.equalizer).map { $0.payload }, [[0x04]])
        XCTAssertEqual(buds.config.status[9], 0x04)
        XCTAssertEqual(session.snapshot.equalizer?.currentPreset?.name, "Clear")
        // A custom EQ made in the vendor app shows as an unknown id.
        buds.push(SamsungMessage.acknowledgement, [SamsungMessage.equalizer, 0x06])
        buds.run()
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 6)
        XCTAssertNil(session.snapshot.equalizer?.currentPreset)
    }

    func testUnknownEqualizerPresetNotSent() {
        makeSession()
        connect()
        session.setEqualizerPreset(id: 9)
        buds.run()
        XCTAssertTrue(buds.sent(SamsungMessage.equalizer).isEmpty)
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 1)
    }

    // MARK: Touch lock

    func testTouchLock() {
        makeSession()
        connect()
        session.set(settingID: SamsungSetting.touchLock, value: .toggle(true))
        XCTAssertEqual(touchLock?.value, .toggle(true))
        buds.run()
        XCTAssertEqual(buds.sent(SamsungMessage.lockTouchpad).map { $0.payload }, [[0x01]])
        XCTAssertEqual(buds.config.status[10], 0x01)
        XCTAssertEqual(touchLock?.value, .toggle(true))
        buds.push(SamsungMessage.touchUpdated, [0x00])
        buds.run()
        XCTAssertEqual(touchLock?.value, .toggle(false))
        XCTAssertEqual(session.snapshot.extras.count, 1)
        // Wrong kinds of value and unknown settings are ignored.
        session.set(settingID: SamsungSetting.touchLock, value: .level(1, range: 0...1))
        session.set(settingID: "samsung.other", value: .toggle(true))
        buds.run()
        XCTAssertEqual(buds.sent(SamsungMessage.lockTouchpad).count, 1)
    }

    func testNoTouchLockWhereItIsAGestureField() {
        makeSession(name: "Galaxy Buds2 (77AB)", config: .buds2())
        connect()
        XCTAssertNil(touchLock)
        session.set(settingID: SamsungSetting.touchLock, value: .toggle(true))
        buds.run()
        XCTAssertTrue(buds.sent(SamsungMessage.lockTouchpad).isEmpty)
    }

    // MARK: Queued intents and reconnects

    func testIntentsQueueWhileClosedAndGoOutAfterTheHandshake() {
        makeSession()
        session.setNoiseControl(.transparency)
        session.setNoiseControl(deep)  // replaces the first
        session.setEqualizerPreset(id: 2)
        session.set(settingID: SamsungSetting.touchLock, value: .toggle(true))
        XCTAssertEqual(session.queuedIntents, [.setNoiseControl(deep), .setEqualizerPreset(2), .setTouchLock(true)])
        XCTAssertEqual(buds.openCalls, 1)
        XCTAssertTrue(session.snapshot.isConnecting)
        buds.run()
        XCTAssertEqual(buds.sentIDs(), [SamsungMessage.extendedStatus, SamsungMessage.managerInfo,
                                        SamsungMessage.noiseControls, SamsungMessage.noiseReductionLevel,
                                        SamsungMessage.equalizer, SamsungMessage.lockTouchpad])
        XCTAssertTrue(session.queuedIntents.isEmpty)
        XCTAssertEqual(session.snapshot.noiseControl?.current, deep)
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 2)
        XCTAssertEqual(touchLock?.value, .toggle(true))
    }

    func testCloseRequeuesAnUnansweredNoiseChange() {
        var config = FakeGalaxyBuds.Config.buds2Pro()
        config.silentIDs = [SamsungMessage.noiseControls]
        makeSession(name: "Galaxy Buds2 Pro (D3F1)", config: config)
        connect()
        session.setNoiseControl(.noiseCancelling)
        buds.run()
        buds.close()
        XCTAssertFalse(session.snapshot.isChannelOpen)
        XCTAssertFalse(session.snapshot.isHandshakeComplete)
        XCTAssertEqual(session.queuedIntents, [.setNoiseControl(.noiseCancelling)])
        buds.config.silentIDs = []
        session.ensureChannelOpen()
        buds.run()
        XCTAssertEqual(buds.config.status[12], 0x01)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .noiseCancelling)
    }

    func testFailedOpenDropsQueuedIntents() {
        makeSession()
        session.setEqualizerPreset(id: 3)
        session.transportDidFailToOpen("refused")
        XCTAssertTrue(session.queuedIntents.isEmpty)
        XCTAssertEqual(session.snapshot.lastError, "refused")
        XCTAssertFalse(session.snapshot.isConnecting)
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

    func testReadyOncePerConnection() {
        makeSession()
        connect()
        XCTAssertEqual(readyCount, 1)
        buds.close()
        connect()
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        XCTAssertEqual(readyCount, 1)
        XCTAssertEqual(buds.sent(SamsungMessage.managerInfo).count, 2)  // once per link
    }

    func testReadyWaitsForTheNoiseModeThenTimesOut() {
        var config = FakeGalaxyBuds.Config.buds4Pro()
        config.status[12] = 0x07  // a mode the table doesn't know
        makeSession(name: "Galaxy Buds4 Pro (55AA)", config: config)
        connect()
        XCTAssertEqual(readyCount, 0)
        scheduler.fire(delay: 2.0)
        XCTAssertEqual(readyCount, 1)
    }

    func testRefreshAsksForTheStatus() {
        var timing = SamsungDeviceSession.Timing()
        timing.refreshInterval = 300
        makeSession(timing: timing)
        connect()
        buds.config.status[2] = 50
        scheduler.fire(delay: 300)
        buds.run()
        XCTAssertEqual(buds.sent(SamsungMessage.extendedStatus).count, 2)
        XCTAssertEqual(session.snapshot.batteries.left, HeadsetBattery(level: 50))
        XCTAssertEqual(scheduler.activeDelays.filter { $0 == 300 }.count, 1)  // rescheduled
        session.refreshStatus()
        buds.run()
        XCTAssertEqual(buds.sent(SamsungMessage.extendedStatus).count, 3)
    }

    func testLiveTiming() {
        let live = SamsungDeviceSession.Timing.live
        XCTAssertEqual(live.settleDelay, 0.3)
        XCTAssertEqual(live.refreshInterval, 300)
        XCTAssertEqual(live.silentLinkTimeout, 8)
        XCTAssertEqual(live.replyTimeout, 1.0)
        XCTAssertEqual(live.maxRetries, 2)
    }

    // MARK: Byte stream

    func testSplitReads() {
        var config = FakeGalaxyBuds.Config.budsPro()
        config.chunkSize = 1
        makeSession(config: config)
        connect()
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        session.setNoiseControl(.transparency)
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
    }

    func testJoinedFramesAndGarbage() {
        var config = FakeGalaxyBuds.Config.budsPro()
        config.pushesStatusOnConnect = false
        config.answersStatusRequest = false
        makeSession(config: config)
        connect()
        let status = buds.frame(SamsungMessage.extendedStatus, buds.config.status)
        let push = buds.frame(SamsungMessage.noiseControlsUpdate, [0x02])
        buds.inject([0x00, 0x42] + status + push + [0xFD])
        buds.run()
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        XCTAssertTrue(logLines.contains { $0.contains("skippedBytes(2)") })
    }

    func testUnhandledAndShortMessagesAreHarmless() {
        makeSession()
        connect()
        buds.push(0xA1, [])  // find-my-earbuds stopped
        buds.push(SamsungMessage.extendedStatus, [0x0A, 0x02])  // too short
        buds.push(SamsungMessage.statusUpdate, [0x0A])
        buds.push(SamsungMessage.acknowledgement, [])
        buds.push(SamsungMessage.response, [SamsungMessage.equalizer, 0x00])  // success
        buds.run()
        XCTAssertEqual(session.snapshot.batteries.left, HeadsetBattery(level: 89))
        XCTAssertNil(session.snapshot.lastError)
        XCTAssertTrue(logLines.contains { $0.contains("message A1 not handled") })
    }

    func testEmptyReadIgnored() {
        var timing = SamsungDeviceSession.Timing()
        timing.silentLinkTimeout = 8
        var config = FakeGalaxyBuds.Config.budsPro()
        config.pushesStatusOnConnect = false
        config.answersStatusRequest = false
        makeSession(config: config, timing: timing)
        connect()
        session.receive([])
        scheduler.fire(delay: 8)
        XCTAssertEqual(silentLinks, 1)
    }
}
