//
//  OPPODeviceSessionTests.swift
//  HeadsetCoreTests
//
//  OPPODeviceSession against FakeOPPOBuds: handshake, model lookup, status,
//  pushes, noise control and EQ writes with read-back, queued intents,
//  retries, the buds' own requests, and the ready moment.
//

import XCTest
@testable import HeadsetCore

final class OPPODeviceSessionTests: XCTestCase {

    private var scheduler: HeadsetManualScheduler!
    private var buds: FakeOPPOBuds!
    private var session: OPPODeviceSession!
    private var readyCount = 0
    private var logLines: [String] = []

    private func makeSession(name: String = "OnePlus Buds 4", config: FakeOPPOBuds.Config = .init(),
                             timing: OPPODeviceSession.Timing = .init()) {
        scheduler = HeadsetManualScheduler()
        buds = FakeOPPOBuds(config)
        session = OPPODeviceSession(deviceName: name, transport: buds, scheduler: scheduler, timing: timing,
                                    now: { Date(timeIntervalSince1970: 1_800_000_000) })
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

    // MARK: Handshake and status

    func testHandshakeOrderAndStatus() {
        makeSession()
        connect()
        XCTAssertEqual(Array(buds.sentCommands().prefix(4)), [0x0100, 0x0103, 0x0200, 0x0205])
        XCTAssertEqual(buds.sent(0x0205).first?.payload, [0x05, 0x01, 0x02, 0x03, 0x04, 0x08])
        let s = session.snapshot
        XCTAssertTrue(s.isHandshakeComplete)
        XCTAssertFalse(s.isConnecting)
        XCTAssertEqual(session.productID, "065414")
        XCTAssertEqual(s.modelName, "OnePlus Buds 4")
        XCTAssertEqual(s.batteries.left, HeadsetBattery(level: 90))
        XCTAssertEqual(s.batteries.right, HeadsetBattery(level: 85, isCharging: true))
        XCTAssertNil(s.batteries.chargingCase, "level 0 = not known")
        XCTAssertEqual(s.noiseControl?.current, .off, "report 0x0008 is Off on Buds 4")
        XCTAssertEqual(s.equalizer?.currentPreset?.name, "Balanced")
        XCTAssertEqual(s.firmwareVersion, "138.138.105")
        XCTAssertEqual(s.wear, HeadsetWearState(leftInEar: true, rightInEar: false))
        XCTAssertEqual(readyCount, 1)
    }

    func testOneRequestInFlightAndSequenceNumbers() {
        makeSession()
        connect()
        let seqs = buds.received.map { $0.sequence }
        XCTAssertEqual(seqs, Array(1...UInt8(seqs.count)))
        XCTAssertTrue(seqs.allSatisfy { (0x01...0xBF).contains($0) })
    }

    func testUnknownModelHidesNoiseAndEQButKeepsBattery() {
        var config = FakeOPPOBuds.Config()
        config.productIDBytes = [0xEF, 0xCD, 0xAB]
        makeSession(name: "My earbuds", config: config)
        connect()
        XCTAssertNil(session.snapshot.noiseControl)
        XCTAssertNil(session.snapshot.equalizer)
        XCTAssertEqual(session.snapshot.batteries.left?.level, 90)
        XCTAssertTrue(buds.sent(0x010C).isEmpty, "no mode read without the model's bit table")
        XCTAssertEqual(readyCount, 1, "ready once battery is known")
        session.setNoiseControl(.transparency)
        XCTAssertTrue(buds.sent(0x0404).isEmpty)
    }

    func testModelFromProductIDWhenNameIsCustom() {
        makeSession(name: "Pocket")
        XCTAssertNil(session.snapshot.noiseControl)
        connect()
        XCTAssertEqual(session.snapshot.modelName, "OnePlus Buds 4")
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
    }

    func testBitmapGatesCommands() {
        var config = FakeOPPOBuds.Config()
        // Enco Buds2 bitmap: no ANC (bit 8); EQ (bit 10) present.
        config.bitmap = [0x9B, 0x2C, 0x50, 0x80]
        config.productIDBytes = [0x12, 0x0C, 0x06]
        config.offeredEvents = [0x02, 0x01]
        makeSession(name: "OPPO Enco Buds2", config: config)
        connect()
        XCTAssertEqual(buds.sent(0x0205).first?.payload, [0x02, 0x01, 0x02])
        XCTAssertTrue(buds.sent(0x010C).isEmpty)
        XCTAssertEqual(session.snapshot.modelName, "OPPO Enco Buds2")
    }

    func testSubscribesOneByOneWithoutBit22() {
        var config = FakeOPPOBuds.Config()
        config.bitmap = [0xFF, 0xFF]
        config.offeredEvents = []
        makeSession(config: config)
        connect()
        XCTAssertTrue(buds.sent(0x0205).isEmpty)
        // Bitmap FF FF sets bit 9 (fit test), so event 04 is asked for too.
        XCTAssertEqual(buds.sent(0x0201).map { $0.payload }, [[0x01], [0x02], [0x03], [0x04]])
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
    }

    func testSilentSubscriptionIsNotResentAndHandshakeCompletes() {
        var config = FakeOPPOBuds.Config()
        config.answersSubscribe = false  // Nord Buds 3 Pro sends no 0x8205
        makeSession(config: config)
        connect()
        XCTAssertFalse(session.snapshot.isHandshakeComplete)
        scheduler.fire(delay: 1.0)
        buds.run()
        XCTAssertEqual(buds.sent(0x0205).count, 1)
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        XCTAssertNotNil(session.snapshot.batteries.left)
    }

    func testRetriesThenDropsAQuery() {
        var config = FakeOPPOBuds.Config()
        config.silentCommands = [0x0105]
        makeSession(config: config)
        connect()
        for _ in 0..<3 {
            scheduler.fire(delay: 1.0)
            buds.run()
        }
        XCTAssertEqual(buds.sent(0x0105).count, 3, "first try + 2 retries")
        XCTAssertEqual(Set(buds.sent(0x0105).map { $0.sequence }).count, 1, "a retry keeps its Seq")
        XCTAssertNil(session.snapshot.firmwareVersion)
        XCTAssertNotNil(session.snapshot.equalizer?.currentID, "the queue moves on")
    }

    func testHandshakeWithoutBitmapStillWorks() {
        var config = FakeOPPOBuds.Config()
        config.bitmap = nil
        makeSession(config: config)
        connect()
        for _ in 0..<3 { scheduler.fire(delay: 1.0); buds.run() }
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
    }

    func testSeqlessRepliesAreMatchedOnCommand() {
        var config = FakeOPPOBuds.Config()
        config.seqless = true  // realme Buds T110
        config.productIDBytes = [0x12, 0x28, 0x06]
        makeSession(name: "realme Buds T110", config: config)
        connect()
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        XCTAssertEqual(session.snapshot.modelName, "realme Buds T110")
        XCTAssertEqual(session.snapshot.batteries.left?.level, 90)
        XCTAssertNil(session.snapshot.noiseControl)
    }

    // MARK: realme Buds T110: low latency and the diagnostics

    /// T110: seqless replies, a bitmap with EQ (bit 10) and feature switches (bit 7).
    private func t110Config() -> FakeOPPOBuds.Config {
        var config = FakeOPPOBuds.Config()
        config.seqless = true
        config.productIDBytes = [0x12, 0x28, 0x06]
        config.bitmap = [0x93, 0x04]
        config.offeredEvents = [0x01, 0x02, 0x05]
        config.equalizerID = 0x02
        return config
    }

    private var lowLatency: Bool? {
        guard let setting = session.snapshot.extras.first(where: { $0.id == OPPOSetting.lowLatency }),
              case .toggle(let on) = setting.value else { return nil }
        XCTAssertEqual(setting.page, .sound)
        return on
    }

    func testT110ShowsLowLatencyOnceTheBudsListIt() {
        makeSession(name: "realme Buds T110", config: t110Config())
        connect()
        XCTAssertEqual(buds.sent(0x010D).first?.payload, [0x02, 0x05, 0x06])
        XCTAssertEqual(lowLatency, false)
        XCTAssertNil(session.snapshot.equalizer, "no preset table for the T110")
    }

    func testLowLatencyWriteIsReadBackAfterTheBudsApplyIt() {
        makeSession(name: "realme Buds T110", config: t110Config())
        connect()
        session.set(settingID: OPPOSetting.lowLatency, value: .toggle(true))
        XCTAssertEqual(lowLatency, true, "shown at once")
        buds.run()
        XCTAssertEqual(buds.sent(0x0403).last?.payload, [0x06, 0x01])
        XCTAssertEqual(buds.sent(0x010D).count, 1, "read back only after the delay")
        scheduler.fire(delay: 1.0)
        buds.run()
        XCTAssertEqual(buds.sent(0x010D).count, 2)
        XCTAssertEqual(lowLatency, true)
        XCTAssertNil(session.snapshot.lastError)
    }

    func testRefusedLowLatencyWriteRestoresTheSwitch() {
        var config = t110Config()
        config.featureWriteStatus = 0x02
        makeSession(name: "realme Buds T110", config: config)
        connect()
        session.set(settingID: OPPOSetting.lowLatency, value: .toggle(true))
        buds.run()
        XCTAssertEqual(lowLatency, false)
        XCTAssertNotNil(session.snapshot.lastError)
    }

    func testLowLatencyFollowsPushesAndSwitchReports() {
        makeSession(name: "realme Buds T110", config: t110Config())
        connect()
        buds.pushGameMode(true)
        buds.run()
        XCTAssertEqual(lowLatency, true)
        buds.pushFeatures([(0x06, 0x00)])
        buds.run()
        XCTAssertEqual(lowLatency, false)
        XCTAssertTrue(logLines.contains("0503 feature switches: 06=00 (low latency)"), logLines.joined(separator: "\n"))
    }

    func testLowLatencyHiddenWhenTheBudsDontListIt() {
        var config = t110Config()
        config.features = [0x05: 0x00]
        makeSession(name: "realme Buds T110", config: config)
        connect()
        XCTAssertNil(lowLatency)
        session.set(settingID: OPPOSetting.lowLatency, value: .toggle(true))
        buds.run()
        XCTAssertNil(lowLatency)
    }

    func testLowLatencyQueuedWhileClosedIsSentAfterHandshake() {
        makeSession(name: "realme Buds T110", config: t110Config())
        session.set(settingID: OPPOSetting.lowLatency, value: .toggle(true))
        XCTAssertEqual(session.queuedIntents, [.setFeature(id: 0x06, on: true)])
        buds.run()
        XCTAssertEqual(buds.sent(0x0403).first?.payload, [0x06, 0x01])
        scheduler.fire(delay: 1.0)
        buds.run()
        XCTAssertEqual(lowLatency, true)
    }

    func testModelsWithoutLowLatencyNeverAskForSwitches() {
        makeSession()  // OnePlus Buds 4: not in this change
        connect()
        XCTAssertTrue(buds.sent(0x010D).isEmpty)
        session.set(settingID: OPPOSetting.lowLatency, value: .toggle(true))
        buds.run()
        XCTAssertTrue(buds.sent(0x0403).isEmpty)
        XCTAssertTrue(session.snapshot.extras.isEmpty)
    }

    func testUnknownEqualizerIDsAreLoggedForMapping() {
        makeSession(name: "realme Buds T110", config: t110Config())
        connect()
        XCTAssertEqual(buds.sent(0x010F).count, 1, "read only to log the id")
        let expected = "EQ preset id 02 (read) is not in realme Buds T110's table; "
            + "note which preset realme Link / HeyMelody shows and send us Copy Diagnostics"
        XCTAssertTrue(logLines.contains(expected), logLines.joined(separator: "\n"))
        buds.pushEqualizerChanged(0x00)
        buds.pushEqualizerChanged(0x00)
        buds.run()
        XCTAssertEqual(logLines.filter { $0.hasPrefix("EQ preset id 00 (changed on the buds (0504))") }.count, 1,
                       "logged once per connection")
        XCTAssertNil(session.snapshot.equalizer)
        XCTAssertTrue(logLines.contains("command bitmap 93 04; bits set: 0 0105 firmware, 1 0106 battery, "
                                        + "4 0109 wearing, 7 0403 feature switches, 10 010F/0406 EQ"))
        XCTAssertTrue(logLines.contains("offered events: 01 battery, 02 wearing, 05 game mode"))
        XCTAssertTrue(logLines.contains("feature switches: 05=00 (unknown), 06=00 (low latency)"))
    }

    func testUnknownEqualizerIDOnAKnownTableKeepsTheCurrentPreset() {
        makeSession()
        connect()
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 0)
        buds.pushEqualizerChanged(0x09)
        buds.run()
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 0)
        XCTAssertTrue(logLines.contains { $0.hasPrefix("EQ preset id 09 (changed on the buds (0504)) is not in OnePlus Buds 4's table") })
        buds.pushEqualizerChanged(0x02)
        buds.run()
        XCTAssertEqual(session.snapshot.equalizer?.currentPreset?.name, "Bass")
    }

    func testNoDiagnosticEqualizerReadWithoutABitmap() {
        var config = t110Config()
        config.bitmap = nil
        makeSession(name: "realme Buds T110", config: config)
        connect()
        scheduler.fireAll()
        buds.run()
        XCTAssertTrue(buds.sent(0x010F).isEmpty)
    }

    // MARK: Pushes

    func testPushesUpdateBatteryAndNoise() {
        makeSession()
        connect()
        buds.pushBattery([0x01, 0x32, 0x03, 0x64])
        buds.pushNoise(mask: 0x0100)
        buds.run()
        XCTAssertEqual(session.snapshot.batteries.left?.level, 50)
        XCTAssertEqual(session.snapshot.batteries.right?.level, 85, "a part left out keeps its level")
        XCTAssertEqual(session.snapshot.batteries.chargingCase?.level, 100)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
    }

    func testHoldCyclePushIsNotAMode() {
        makeSession()
        connect()
        buds.run()
        session.receive(OPPOFrame(command: 0x0204, sequence: 0xFF, payload: [0x03, 0x02, 0x01, 0x07, 0x08]).encoded())
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
    }

    func testUnknownReportKeepsTheShownMode() {
        makeSession()
        connect()
        buds.pushNoise(mask: 0x1000)
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
        XCTAssertTrue(logLines.contains("noise report 0x1000 not in OnePlus Buds 4's table"))
    }

    func testEQChangeReportedByTheBuds() {
        makeSession()
        connect()
        session.receive(OPPOFrame(command: 0x0504, sequence: 0xFF, payload: [0x02]).encoded())
        XCTAssertEqual(session.snapshot.equalizer?.currentPreset?.name, "Bass")
    }

    // MARK: Writes

    func testNoiseControlWriteUsesTheModelsBitAndReadsBack() {
        makeSession()
        connect()
        session.setNoiseControl(HeadsetNoiseSelection(.adaptive))
        XCTAssertEqual(session.snapshot.noiseControl?.current, HeadsetNoiseSelection(.adaptive), "shown at once")
        buds.run()
        XCTAssertEqual(buds.sent(0x0404).last?.payload, [0x01, 0x01, 0x00, 0x08])
        let reads = buds.sent(0x010C)
        XCTAssertEqual(reads.count, 2, "connect read + read-back")
        XCTAssertEqual(session.snapshot.noiseControl?.current, HeadsetNoiseSelection(.adaptive))

        session.setNoiseControl(HeadsetNoiseSelection(.noiseCancelling, level: .medium))
        buds.run()
        XCTAssertEqual(buds.sent(0x0404).last?.payload, [0x01, 0x01, 0x20])
        XCTAssertEqual(session.snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .medium))
    }

    func testGenericNoiseCancellingShowsTheReportedLevel() {
        makeSession()
        connect()
        session.setNoiseControl(.noiseCancelling)
        buds.run()
        XCTAssertEqual(buds.sent(0x0404).last?.payload, [0x01, 0x01, 0x02])
        XCTAssertEqual(session.snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .deep))
    }

    func testRefusedNoiseWriteRevertsAndExplains() {
        var config = FakeOPPOBuds.Config()
        config.budInEar = false
        makeSession(config: config)
        connect()
        session.setNoiseControl(.transparency)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
        XCTAssertEqual(session.snapshot.lastError, "Put an earbud in your ear to change noise control.")
    }

    func testOptionTheModelLacksIsIgnored() {
        makeSession(name: "OnePlus Buds Z2", config: {
            var c = FakeOPPOBuds.Config()
            c.productIDBytes = [0x14, 0x10, 0x06]
            return c
        }())
        connect()
        let before = buds.received.count
        session.setNoiseControl(HeadsetNoiseSelection(.adaptive))
        buds.run()
        XCTAssertEqual(buds.received.count, before)
    }

    func testReportDuringUnansweredWriteIsIgnored() {
        makeSession()
        connect()
        session.setNoiseControl(.transparency)  // in flight, not answered yet
        session.receive(OPPOFrame(command: 0x0204, sequence: 0xFF, payload: [0x03, 0x01, 0x01, 0x08]).encoded())
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
    }

    func testEqualizerWrite() {
        makeSession()
        connect()
        session.setEqualizerPreset(id: 1)
        buds.run()
        XCTAssertEqual(buds.sent(0x0406).last?.payload, [0x01])
        XCTAssertEqual(session.snapshot.equalizer?.currentPreset?.name, "Clear Vocals")
    }

    // MARK: Queued intents and reconnects

    func testIntentsWhileClosedOpenTheChannelAndAreSentAfterHandshake() {
        makeSession()
        session.setNoiseControl(.transparency)
        session.setNoiseControl(HeadsetNoiseSelection(.noiseCancelling, level: .light))  // newest wins
        session.setEqualizerPreset(id: 2)
        XCTAssertEqual(session.queuedIntents, [.setNoiseControl(HeadsetNoiseSelection(.noiseCancelling, level: .light)),
                                               .setEqualizerPreset(2)])
        XCTAssertEqual(buds.openCalls, 1)
        XCTAssertTrue(session.snapshot.isConnecting)
        buds.run()
        let commands = buds.sentCommands()
        let subscribeIndex = commands.firstIndex(of: 0x0205)!
        XCTAssertEqual(commands[subscribeIndex + 1], 0x0404, "queued intents go first after the handshake")
        XCTAssertEqual(buds.sent(0x0404).map { $0.payload }, [[0x01, 0x01, 0x40]])
        XCTAssertEqual(buds.sent(0x0406).map { $0.payload }, [[0x02]])
        XCTAssertEqual(session.snapshot.noiseControl?.current, HeadsetNoiseSelection(.noiseCancelling, level: .light))
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 2)
        XCTAssertTrue(session.queuedIntents.isEmpty)
    }

    func testEnsureChannelOpenIsIdempotentAndFailureClearsQueue() {
        makeSession()
        buds.opensSucceed = false
        session.setEqualizerPreset(id: 1)
        session.ensureChannelOpen()
        XCTAssertEqual(buds.openCalls, 1)
        buds.run()
        XCTAssertFalse(session.snapshot.isConnecting)
        XCTAssertEqual(session.snapshot.lastError, "refused")
        XCTAssertTrue(session.queuedIntents.isEmpty)
    }

    func testUnansweredWriteIsResentAfterReconnectAndReadyFiresOnce() {
        makeSession()
        connect()
        XCTAssertEqual(readyCount, 1)
        session.setNoiseControl(.transparency)
        buds.close()  // drops before the reply
        XCTAssertFalse(session.snapshot.isChannelOpen)
        XCTAssertEqual(session.queuedIntents, [.setNoiseControl(.transparency)])
        connect()
        XCTAssertEqual(buds.sent(0x0404).count, 2)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        XCTAssertEqual(readyCount, 1, "one HUD per session, not per channel reopen")
    }

    func testOpenWatchdog() {
        makeSession()
        session.ensureChannelOpen()
        scheduler.fire(delay: 60)
        XCTAssertFalse(session.snapshot.isConnecting)
        XCTAssertNotNil(session.snapshot.lastError)
    }

    // MARK: The buds' requests, timing

    func testTimeRequestIsAnswered() {
        var config = FakeOPPOBuds.Config()
        config.asksForTime = true
        makeSession(config: config)
        connect()
        let answer = buds.sent(0x8500).first
        XCTAssertEqual(answer?.sequence, 0x10)
        XCTAssertEqual(answer?.payload, [0x00] + withUnsafeBytes(of: UInt32(1_800_000_000).littleEndian, Array.init))
    }

    func testSettleDelayAndSilentLink() {
        var timing = OPPODeviceSession.Timing()
        timing.settleDelay = 0.3
        timing.silentLinkTimeout = 8
        makeSession(timing: timing)
        var silent = 0
        session.onSilentLink = { silent += 1 }
        buds.connect()
        XCTAssertTrue(buds.received.isEmpty, "waits before the handshake")
        buds.isOpen = false  // the buds stop listening: nothing comes back
        scheduler.fire(delay: 0.3)
        scheduler.fire(delay: 8)
        XCTAssertEqual(silent, 1)
        XCTAssertNotNil(session.snapshot.lastError)
    }

    func testReadyTimeoutWhenNoiseNeverReported() {
        var config = FakeOPPOBuds.Config()
        config.silentCommands = [0x010C]
        makeSession(config: config)
        connect()
        XCTAssertEqual(readyCount, 0)
        scheduler.fire(delay: 2.0)
        XCTAssertEqual(readyCount, 1)
    }

    func testRefreshReReadsBattery() {
        var timing = OPPODeviceSession.Timing()
        timing.refreshInterval = 300
        makeSession(timing: timing)
        connect()
        let before = buds.sent(0x0106).count
        scheduler.fire(delay: 300)
        buds.run()
        XCTAssertEqual(buds.sent(0x0106).count, before + 1)
        XCTAssertTrue(scheduler.activeDelays.contains(300), "scheduled again")
    }

    func testDriverProtocolConformance() {
        makeSession()
        let driver: HeadsetDriver = session
        XCTAssertEqual(driver.brand, .oppoFamily)
        XCTAssertEqual(driver.transportKind,
                       .rfcomm(serviceUUIDs: OPPOProtocol.vendorServiceUUIDs + [OPPOProtocol.serialPortServiceUUID]))
        var changes = 0
        driver.onSnapshotChange = { _ in changes += 1 }
        buds.connect()
        buds.run()
        XCTAssertGreaterThan(changes, 0)
    }
}
