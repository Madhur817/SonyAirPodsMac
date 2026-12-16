//
//  SonyDeviceSessionTests.swift
//  SonyAirPodsMacTests
//
//  Connection logic end-to-end against a simulated headset: handshake,
//  battery detection, ANC layout learning, silent reconnect and stale-reply
//  protection.
//

import XCTest
#if canImport(SonyMDRCore)
@testable import SonyMDRCore
#else
@testable import SonyAirPodsMac
#endif

final class SonyDeviceSessionTests: XCTestCase {

    private var scheduler: ManualScheduler!
    private var headset: FakeSonyHeadset!
    private var session: SonyDeviceSession!
    private var trace: [String] = []

    override func tearDown() {
        if testRun?.hasSucceeded == false {
            print("--- session trace ---\n" + trace.joined(separator: "\n"))
        }
        session = nil
        headset = nil
        scheduler = nil
        super.tearDown()
    }

    private func connect(name: String, model: FakeSonyHeadset.Model) {
        scheduler = ManualScheduler()
        headset = FakeSonyHeadset(model: model)
        session = SonyDeviceSession(deviceName: name, transport: headset, scheduler: scheduler)
        session.log = { [unowned self] in trace.append($0) }
        headset.session = session
    }

    /// What SonyBluetoothManager does on attach.
    private func attachAndSettle() {
        session.refreshStatus()
        headset.run()
    }

    private static let earbudsV2 = FakeSonyHeadset.Model(
        version: .v2, isEarbuds: true, ancLayout: .v2(subcode: 0x17, hasWindByte: true))
    private static let overEarV1 = FakeSonyHeadset.Model(
        version: .v1, isEarbuds: false, ancLayout: .v1(windNoiseVariant: false))
    private static let overEarV2 = FakeSonyHeadset.Model(
        version: .v2, isEarbuds: false, ancLayout: .v2(subcode: 0x17, hasWindByte: false))

    // MARK: Batteries

    func testV2EarbudsShowLeftRightAndCase() {
        connect(name: "WF-1000XM5", model: Self.earbudsV2)
        attachAndSettle()

        let s = session.status
        XCTAssertEqual(s.protocolVersion, .v2)
        XCTAssertTrue(s.isHandshakeComplete)
        XCTAssertEqual(s.form, .earbuds)
        XCTAssertEqual(s.leftBattery, BatteryReading(level: 80, isCharging: false))
        XCTAssertEqual(s.rightBattery, BatteryReading(level: 70, isCharging: false))
        XCTAssertEqual(s.caseBattery, BatteryReading(level: 50, isCharging: true))
        XCTAssertNil(s.battery)
        XCTAssertEqual(session.ancLayout, .v2(subcode: 0x17, hasWindByte: true))
    }

    func testEarbudsAnsweringOnlyAlternateDualCodeStillGetLeftRight() {
        var model = Self.earbudsV2
        model.dualBatteryCode = 0x01
        connect(name: "WF-1000XM4", model: model)
        attachAndSettle()

        XCTAssertTrue(headset.commands.contains([0x22, 0x01]))
        XCTAssertEqual(session.status.leftBattery?.level, 80)
        XCTAssertEqual(session.status.rightBattery?.level, 70)
        XCTAssertEqual(session.status.caseBattery?.level, 50)
    }

    func testEarbudsWithCustomNameAreDetectedFromBatteryReplies() {
        connect(name: "My Earphones", model: Self.earbudsV2)
        XCTAssertEqual(session.status.form, .overEar, "name gives no hint")
        attachAndSettle()

        XCTAssertEqual(session.status.form, .earbuds)
        XCTAssertEqual(session.status.leftBattery?.level, 80)
        XCTAssertEqual(session.status.rightBattery?.level, 70)
        XCTAssertEqual(session.status.caseBattery?.level, 50)
        XCTAssertNil(session.status.battery)
    }

    func testEarbudOutOfRangeReportsNoReading() {
        connect(name: "WF-1000XM5", model: Self.earbudsV2)
        headset.right = BatteryReading(level: 0, isCharging: false)
        attachAndSettle()

        XCTAssertEqual(session.status.leftBattery?.level, 80)
        XCTAssertNil(session.status.rightBattery)
    }

    func testV1OverEarHeadsetBatteryAndNoiseCancelling() {
        connect(name: "WH-1000XM4", model: Self.overEarV1)
        headset.soundMode = .ambientSound
        attachAndSettle()

        XCTAssertEqual(session.status.protocolVersion, .v1)
        XCTAssertEqual(session.status.form, .overEar)
        XCTAssertEqual(session.status.battery, BatteryReading(level: 60, isCharging: false))
        XCTAssertNil(session.status.leftBattery)
        XCTAssertEqual(session.status.soundMode, .ambientSound)

        session.setSoundMode(.noiseCancelling)
        headset.run()

        XCTAssertEqual(headset.soundMode, .noiseCancelling)
        XCTAssertEqual(headset.ancSets.last, [0x68, 0x02, 0x11, 0x00, 0x01, 0x01, 0x00, 0x00])
        XCTAssertTrue(headset.rejectedANCSets.isEmpty)
        XCTAssertEqual(session.status.soundMode, .noiseCancelling)
    }

    // MARK: Models without noise cancelling (WF-C510)

    private static let wfC510 = FakeSonyHeadset.Model(
        version: .v2, isEarbuds: true, ancLayout: .v2AmbientOnly(subcode: 0x22),
        dualBatteryCode: 0x01, answersFeatureQueries: false)

    func testWFC510UsesAmbientOnlySubcommand() {
        connect(name: "WF-C510", model: Self.wfC510)
        headset.soundMode = .off
        attachAndSettle()
        XCTAssertEqual(session.status.soundMode, .off)

        session.setAmbientLevel(12)
        session.setSoundMode(.ambientSound)
        headset.run()
        XCTAssertEqual(headset.soundMode, .ambientSound)
        XCTAssertEqual(headset.ambientLevel, 12)
        XCTAssertEqual(headset.ancSets.last, [0x68, 0x22, 0x01, 0x01, 0x00, 12])
        XCTAssertEqual(headset.rejectedANCSets, [])
        XCTAssertEqual(session.status.soundMode, .ambientSound)
        XCTAssertEqual(session.status.ambientLevel, 12)

        session.setSoundMode(.off)
        headset.run()
        XCTAssertEqual(headset.soundMode, .off)
        XCTAssertEqual(headset.ancSets.last?[3], 0x00)
    }

    func testAmbientOnlyModelIsDetectedWithoutKnownName() {
        connect(name: "My Earbuds", model: Self.wfC510)
        XCTAssertEqual(session.status.soundControl, .noiseCancellingAndAmbient)
        attachAndSettle()
        XCTAssertEqual(session.status.soundControl, .ambientOnly)
        XCTAssertNotEqual(session.status.soundMode, .noiseCancelling)
    }

    func testAmbientOnOffSubcommand() {
        var model = Self.wfC510
        model.ancLayout = .v2AmbientOnly(subcode: 0x21)
        connect(name: "WF-C510", model: model)
        headset.soundMode = .off
        attachAndSettle()

        session.setSoundMode(.ambientSound)
        headset.run()
        XCTAssertEqual(headset.soundMode, .ambientSound)
        XCTAssertEqual(headset.ancSets.last, [0x68, 0x21, 0x01, 0x01, 0x00, 0x01])
    }

    func testWFC510ModeChangeBeforeFirstReplyUsesAmbientOnlyDefault() {
        var model = Self.wfC510
        model.answersANCQuery = false
        connect(name: "WF-C510", model: model)
        headset.soundMode = .off
        session.setSoundMode(.ambientSound)
        headset.run()
        scheduler.fireAll() // layout timeout
        headset.run()
        XCTAssertEqual(headset.soundMode, .ambientSound)
        XCTAssertEqual(headset.ancSets.last?[1], 0x22)
    }

    func testWFC510ShowsAllThreeBatteries() {
        connect(name: "WF-C510", model: Self.wfC510)
        attachAndSettle()

        XCTAssertEqual(session.status.form, .earbuds)
        XCTAssertEqual(session.status.leftBattery?.level, 80)
        XCTAssertEqual(session.status.rightBattery?.level, 70)
        XCTAssertEqual(session.status.caseBattery?.level, 50)
    }

    func testWFC510OffersOnlyAmbientAndOff() {
        connect(name: "WF-C510", model: Self.wfC510)
        headset.soundMode = .off
        attachAndSettle()

        XCTAssertEqual(session.status.soundControl, .ambientOnly)
        XCTAssertEqual(session.status.soundControl.supportedModes, [.ambientSound, .off])

        // The hotkey toggles Ambient <-> Off and never asks for NC.
        XCTAssertEqual(session.cycleSoundMode(), .ambientSound)
        headset.run()
        XCTAssertEqual(headset.soundMode, .ambientSound)
        XCTAssertEqual(session.cycleSoundMode(), .off)
        headset.run()
        XCTAssertEqual(headset.soundMode, .off)
        XCTAssertEqual(session.cycleSoundMode(), .ambientSound)
        headset.run()

        session.setSoundMode(.noiseCancelling) // ignored
        headset.run()
        XCTAssertEqual(headset.soundMode, .ambientSound)
        XCTAssertEqual(headset.ancSets.count, 3, "the NC request must not be sent")
        XCTAssertTrue(headset.ancSets.allSatisfy { $0[1] == 0x22 },
                      "sent a noise-cancelling command: \(headset.ancSets)")
    }

    func testFeaturesMissingFromFunctionListAreHiddenAtOnce() {
        connect(name: "WF-C510", model: Self.wfC510)
        attachAndSettle()
        XCTAssertEqual(session.status.supportsDSEE, false)
        XCTAssertEqual(session.status.supportsSpeakToChat, false)
        XCTAssertEqual(session.status.supportsEqualizer, false)
        XCTAssertFalse(headset.commands.contains { $0.first == MDRPayload.upscalingGet },
                       "asked for a feature the headset doesn't list")
    }

    func testUnansweredFeaturesAreMarkedUnsupportedWithoutFunctionList() {
        var model = Self.wfC510
        model.answersFunctionList = false
        connect(name: "WF-C510", model: model)
        attachAndSettle()
        scheduler.fireAll() // discovery timeout: probe instead
        headset.run()
        XCTAssertEqual(session.status.leftBattery?.level, 80)
        XCTAssertNil(session.status.supportsDSEE)

        scheduler.fireAll() // feature probe timeout
        XCTAssertEqual(session.status.supportsDSEE, false)
        XCTAssertEqual(session.status.supportsSpeakToChat, false)
        XCTAssertEqual(session.status.supportsEqualizer, false)
    }

    func testAnsweredFeaturesStaySupported() {
        connect(name: "WF-1000XM5", model: Self.earbudsV2)
        attachAndSettle()
        scheduler.fireAll()
        XCTAssertEqual(session.status.supportsDSEE, true)
        XCTAssertEqual(session.status.supportsSpeakToChat, true)
        XCTAssertEqual(session.status.supportsEqualizer, true)
    }

    // MARK: Noise cancelling

    func testEveryModeReachesV2HeadsetWithWindLayout() {
        connect(name: "WF-1000XM5", model: Self.earbudsV2)
        attachAndSettle()

        for mode in [SoundMode.ambientSound, .off, .noiseCancelling] {
            session.setSoundMode(mode)
            headset.run()
            XCTAssertEqual(headset.soundMode, mode)
            XCTAssertEqual(session.status.soundMode, mode)
        }
        XCTAssertTrue(headset.rejectedANCSets.isEmpty, "sent wrong layout: \(headset.rejectedANCSets)")
    }

    func testModeChangeBeforeFirstConnectionUsesLearnedLayout() {
        // Hotkey pressed before the channel ever opened: the layout is not
        // known yet and must not be guessed.
        connect(name: "WH-1000XM5", model: Self.overEarV2)
        session.setSoundMode(.ambientSound)
        headset.run()

        XCTAssertEqual(headset.soundMode, .ambientSound)
        XCTAssertEqual(session.status.soundMode, .ambientSound)
        XCTAssertTrue(headset.rejectedANCSets.isEmpty, "sent wrong layout: \(headset.rejectedANCSets)")
        XCTAssertEqual(headset.ancSets.count, 1)
    }

    func testStaleStatusReplyNeverRevertsUserChange() {
        connect(name: "WF-1000XM5", model: Self.earbudsV2)
        attachAndSettle()
        XCTAssertEqual(session.status.soundMode, .noiseCancelling)

        var seen: [SoundMode] = []
        session.onStatusChange = { seen.append($0.soundMode) }

        // Popover opens (status refresh), user immediately taps Off. The ANC
        // reply to the refresh still says Noise Cancelling.
        session.refreshStatus()
        session.setSoundMode(.off)
        headset.run()

        XCTAssertEqual(headset.soundMode, .off)
        XCTAssertEqual(session.status.soundMode, .off)
        XCTAssertFalse(seen.contains(.noiseCancelling), "UI flickered back: \(seen)")
    }

    func testDeviceSideChangeIsShownWhenNothingIsPending() {
        connect(name: "WF-1000XM5", model: Self.earbudsV2)
        attachAndSettle()

        headset.soundMode = .ambientSound // e.g. user pressed the button on the bud
        session.refreshStatus()
        headset.run()

        XCTAssertEqual(session.status.soundMode, .ambientSound)
    }

    func testFallsBackToDefaultLayoutWhenHeadsetNeverReportsANC() {
        var model = Self.overEarV2
        model.ancLayout = .v2(subcode: 0x15, hasWindByte: false)
        model.answersANCQuery = false
        connect(name: "WH-CH720N", model: model)
        session.setSoundMode(.ambientSound)
        headset.run()
        XCTAssertTrue(headset.ancSets.isEmpty, "waiting for layout")

        scheduler.fireAll() // layout timeout
        headset.run()

        XCTAssertEqual(headset.soundMode, .ambientSound)
        XCTAssertTrue(headset.rejectedANCSets.isEmpty)
    }

    // MARK: Silent reconnect

    func testHotkeyAfterIdleCloseReopensAndApplies() {
        connect(name: "WF-1000XM5", model: Self.earbudsV2)
        attachAndSettle()

        headset.closeChannel()
        XCTAssertFalse(session.status.isChannelOpen)
        XCTAssertFalse(session.status.isHandshakeComplete)

        XCTAssertEqual(session.cycleSoundMode(), .ambientSound)
        headset.run()

        XCTAssertEqual(headset.openCount, 2)
        XCTAssertEqual(headset.soundMode, .ambientSound)
        XCTAssertEqual(session.status.soundMode, .ambientSound)
        XCTAssertTrue(session.status.isHandshakeComplete)
    }

    func testRapidChangesWhileClosedCoalesceToLatest() {
        connect(name: "WF-1000XM5", model: Self.earbudsV2)
        attachAndSettle()
        headset.closeChannel()
        let setsBefore = headset.ancSets.count

        session.setSoundMode(.ambientSound)
        session.setSoundMode(.off)
        session.setSoundMode(.noiseCancelling)
        session.setSoundMode(.ambientSound)
        headset.run()

        XCTAssertEqual(headset.ancSets.count - setsBefore, 1)
        XCTAssertEqual(headset.soundMode, .ambientSound)
    }

    func testMissingInitReplyFallsBackToSDPHint() {
        var model = Self.earbudsV2
        model.answersInit = false
        connect(name: "WF-1000XM5", model: model)
        session.versionHint = .v2
        attachAndSettle()
        XCTAssertFalse(session.status.isHandshakeComplete)

        scheduler.fireAll() // handshake timeout
        headset.run()

        XCTAssertEqual(session.status.protocolVersion, .v2)
        XCTAssertTrue(session.status.isHandshakeComplete)
        XCTAssertEqual(session.status.leftBattery?.level, 80)
    }

    func testOpenFailureClearsQueuedIntentsAndReportsError() {
        connect(name: "WF-1000XM5", model: Self.earbudsV2)
        session.setSoundMode(.off)
        session.transportDidFailToOpen("nope")
        XCTAssertEqual(session.status.lastError, "nope")
        XCTAssertFalse(session.status.isConnecting)

        // A later successful connection doesn't replay the stale change.
        session.refreshStatus()
        headset.run()
        XCTAssertTrue(headset.ancSets.isEmpty)
    }
}
