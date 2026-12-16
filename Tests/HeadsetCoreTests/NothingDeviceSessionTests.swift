//
//  NothingDeviceSessionTests.swift
//  HeadsetCoreTests
//
//  NothingDeviceSession against FakeNothingBuds: handshake, model lookup,
//  status, pushes, noise control and EQ writes with read-back, refusals,
//  queued intents, retries, split and joined reads, and the ready moment.
//

import XCTest
@testable import HeadsetCore

final class NothingDeviceSessionTests: XCTestCase {

    private var scheduler: HeadsetManualScheduler!
    private var buds: FakeNothingBuds!
    private var session: NothingDeviceSession!
    private var readyCount = 0
    private var logLines: [String] = []

    private let deep = HeadsetNoiseSelection(.noiseCancelling, level: .deep)
    private let medium = HeadsetNoiseSelection(.noiseCancelling, level: .medium)
    private let light = HeadsetNoiseSelection(.noiseCancelling, level: .light)
    private let adaptive = HeadsetNoiseSelection(.noiseCancelling, level: .automatic)

    private func makeSession(name: String = "Ear (2)", config: FakeNothingBuds.Config = .init(),
                             timing: NothingDeviceSession.Timing = .init()) {
        scheduler = HeadsetManualScheduler()
        buds = FakeNothingBuds(config)
        session = NothingDeviceSession(deviceName: name, transport: buds, scheduler: scheduler, timing: timing)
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

    /// Fires the reply timer until the session gives up on silent commands.
    private func drainTimeouts() {
        for _ in 0..<10 {
            scheduler.fire(delay: 1.0)
            buds.run()
        }
    }

    // MARK: Handshake and status

    func testHandshakeOrderAndStatus() {
        makeSession()
        connect()
        XCTAssertEqual(Array(buds.sentCommands().prefix(3)), [0xC001, 0xF001, 0xC01C])
        XCTAssertEqual(Array(buds.sentCommands().dropFirst(3)), [0xC007, 0xC01E, 0xC01F, 0xC00A, 0xC042])
        XCTAssertTrue(buds.received.allSatisfy { $0.control == NothingProtocol.hostControl })
        XCTAssertEqual(session.protocolVersion, "4.0")
        XCTAssertEqual(session.modelID, "B155")
        let s = session.snapshot
        XCTAssertTrue(s.isHandshakeComplete)
        XCTAssertFalse(s.isConnecting)
        XCTAssertEqual(s.brand, .nothing)
        XCTAssertEqual(s.modelName, "Nothing Ear (2)")
        XCTAssertEqual(s.batteries.left, HeadsetBattery(level: 90))
        XCTAssertEqual(s.batteries.right, HeadsetBattery(level: 85, isCharging: true))
        XCTAssertEqual(s.batteries.chargingCase, HeadsetBattery(level: 64))
        XCTAssertNil(s.batteries.single)
        XCTAssertEqual(s.noiseControl?.current, .off)
        XCTAssertEqual(s.noiseControl?.modes, [.noiseCancelling, .transparency, .off])
        XCTAssertEqual(s.noiseControl?.noiseCancellingLevels, [.deep, .medium, .light, .automatic])
        XCTAssertEqual(s.equalizer?.currentPreset?.name, "Balanced")
        XCTAssertEqual(s.wear, HeadsetWearState(leftInEar: true, rightInEar: false))
        XCTAssertEqual(s.firmwareVersion, "2.0.5")
        XCTAssertEqual(readyCount, 1)
    }

    func testOneRequestInFlightAndFrameNumbers() {
        makeSession()
        connect()
        let fsns = buds.received.map { $0.fsn }
        XCTAssertEqual(fsns, Array(1...UInt8(fsns.count)))
    }

    func testFrameNumbersWrapAfter250() {
        makeSession()
        connect()
        for _ in 0..<130 { session.refreshStatus(); buds.run() }
        let fsns = buds.received.map { $0.fsn }
        XCTAssertGreaterThan(fsns.count, 250)
        XCTAssertTrue(fsns.allSatisfy { (1...250).contains($0) })
        XCTAssertEqual(fsns[250], 1)
    }

    func testNoActivationWithoutVersionReply() {
        var config = FakeNothingBuds.Config()
        config.protocolVersion = nil
        makeSession(config: config)
        connect()
        XCTAssertEqual(buds.sent(0xC001).count, 1)
        drainTimeouts()
        XCTAssertEqual(buds.sent(0xC001).count, 2, "one retry for the handshake queries")
        XCTAssertTrue(buds.sent(0xF001).isEmpty)
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        XCTAssertEqual(session.snapshot.modelName, "Nothing Ear (2)")
    }

    func testModelFromNameWhenModelIDIsNotAnswered() {
        var config = FakeNothingBuds.Config()
        config.modelIDBytes = nil
        makeSession(name: "Nothing ear (1)", config: config)
        XCTAssertEqual(session.snapshot.modelName, "Nothing Ear (1)", "known from the name before connecting")
        connect()
        drainTimeouts()
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
        XCTAssertNil(session.modelID)
        XCTAssertEqual(session.snapshot.noiseControl?.noiseCancellingLevels, [.deep, .light])
    }

    func testModelIDBeatsTheName() {
        var config = FakeNothingBuds.Config()
        config.modelIDBytes = [0x62, 0xB1]  // B162, Ear (a)
        makeSession(name: "My earbuds", config: config)
        XCTAssertNil(session.snapshot.noiseControl)
        connect()
        XCTAssertEqual(session.snapshot.modelName, "Nothing Ear (a)")
        XCTAssertNotNil(session.snapshot.noiseControl)
    }

    func testUnknownModelHidesNoiseAndEQButKeepsBatteryAndWear() {
        var config = FakeNothingBuds.Config()
        config.modelIDBytes = [0x95, 0xB1]  // B195: named CMF Buds Pro 2, other settings
        makeSession(name: "CMF Buds Pro 2", config: config)
        XCTAssertNotNil(session.snapshot.noiseControl, "the name matched first")
        connect()
        XCTAssertEqual(session.modelID, "B195")
        XCTAssertNil(session.snapshot.modelName)
        XCTAssertNil(session.snapshot.noiseControl)
        XCTAssertNil(session.snapshot.equalizer)
        XCTAssertEqual(session.snapshot.batteries.left?.level, 90)
        XCTAssertNotNil(session.snapshot.wear)
        XCTAssertTrue(buds.sent(0xC01E).isEmpty, "no mode read without the model's table")
        XCTAssertTrue(buds.sent(0xC050).isEmpty)
        XCTAssertEqual(readyCount, 1, "ready once battery is known")
        session.setNoiseControl(.transparency)
        session.setEqualizerPreset(id: 1)
        buds.run()
        XCTAssertTrue(buds.sent(0xF00F).isEmpty)
        XCTAssertTrue(buds.sent(0xF010).isEmpty)
        XCTAssertTrue(buds.sent(0xF01D).isEmpty)
    }

    func testModelWithoutNoiseControlOrWearSensor() {
        var config = FakeNothingBuds.Config()
        config.modelIDBytes = [0x74, 0xB1]  // B174, Ear (open)
        makeSession(name: "Nothing Ear (open)", config: config)
        connect()
        XCTAssertNil(session.snapshot.noiseControl)
        XCTAssertNil(session.snapshot.wear)
        XCTAssertNotNil(session.snapshot.equalizer)
        XCTAssertTrue(buds.sent(0xC01E).isEmpty)
        XCTAssertTrue(buds.sent(0xC00A).isEmpty)
        XCTAssertEqual(readyCount, 1)
    }

    func testSingleBatteryAndSplitReads() {
        var config = FakeNothingBuds.Config()
        config.batteries = [(0x06, 0x37)]
        config.chunkSize = 3
        makeSession(config: config)
        connect()
        XCTAssertEqual(session.snapshot.batteries.single, HeadsetBattery(level: 55))
        XCTAssertEqual(session.snapshot.batteries.lowestBud, HeadsetBattery(level: 55))
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
    }

    func testPayloadOnlyChecksumsAreAccepted() {
        var config = FakeNothingBuds.Config()
        config.payloadOnlyCRC = true
        config.modelIDBytes = [0x72, 0xB1]  // B172, CMF Buds Pro 2
        config.listeningModeID = 4
        makeSession(name: "CMF Buds Pro 2", config: config)
        connect()
        XCTAssertEqual(session.snapshot.batteries.left?.level, 90)
        XCTAssertEqual(session.snapshot.equalizer?.currentPreset?.name, "Enhance Vocals")
        XCTAssertTrue(buds.sent(0xC01F).isEmpty, "CMF listening-mode models use 0xC050")
    }

    // MARK: Pushes

    func testPushesUpdateBatteryNoiseAndWear() {
        makeSession()
        connect()
        buds.pushBattery([(0x02, 0x50), (0x04, 0xC8)])
        buds.pushNoise(mode: 0x07, level: 0x01)
        buds.run()
        XCTAssertEqual(session.snapshot.batteries.left, HeadsetBattery(level: 80))
        XCTAssertEqual(session.snapshot.batteries.right, HeadsetBattery(level: 85, isCharging: true), "kept")
        XCTAssertEqual(session.snapshot.batteries.chargingCase, HeadsetBattery(level: 72, isCharging: true))
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        let statusReads = buds.sent(0xC00A).count
        buds.pushEarphoneStatus([(0x02, 0x84), (0x03, 0x84)])
        buds.run()
        XCTAssertEqual(buds.sent(0xC00A).count, statusReads + 1, "the push triggers a fresh read")
        XCTAssertEqual(session.snapshot.wear, HeadsetWearState(leftInEar: true, rightInEar: true))
    }

    func testJoinedFramesAndGarbage() {
        makeSession()
        connect()
        let push1 = buds.frame(0xE003, fsn: 0, [0x01, 0x03, 0x00, 0x02, 0x03, 0x00])
        let push2 = buds.frame(0xE001, fsn: 0, [0x01, 0x03, 0x1E])
        buds.inject([0xDE, 0xAD] + push1 + push2)
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, light)
        XCTAssertEqual(session.snapshot.batteries.right, HeadsetBattery(level: 30))
        XCTAssertTrue(logLines.contains { $0.contains("skippedBytes(2)") })
    }

    func testUnknownReportKeepsTheShownMode() {
        makeSession()
        connect()
        buds.pushNoise(mode: 0x06, level: 0x01)
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
        XCTAssertTrue(logLines.contains { $0.contains("not in Nothing Ear (2)'s table") })
    }

    // MARK: Noise control

    func testNoiseControlWritesAndReadBack() {
        makeSession()
        connect()
        let cases: [(HeadsetNoiseSelection, UInt8)] = [(deep, 0x01), (medium, 0x02), (light, 0x03), (adaptive, 0x04),
                                                       (.transparency, 0x07), (.off, 0x05)]
        for (selection, value) in cases {
            let reads = buds.sent(0xC01E).count
            session.setNoiseControl(selection)
            XCTAssertEqual(session.snapshot.noiseControl?.current, selection, "optimistic")
            buds.run()
            XCTAssertEqual(buds.sent(0xF00F).last?.payload, [0x01, value, 0x00])
            XCTAssertEqual(buds.sent(0xC01E).count, reads + 1, "read back")
            XCTAssertEqual(session.snapshot.noiseControl?.current, selection, "confirmed by the buds")
        }
    }

    func testPlainNoiseCancellingSendsTheRememberedLevel() {
        var config = FakeNothingBuds.Config()
        config.noiseLevel = 0x03  // returns to Low
        makeSession(config: config)
        connect()
        session.setNoiseControl(.noiseCancelling)
        XCTAssertEqual(session.snapshot.noiseControl?.current, light, "shows the level it will send")
        buds.run()
        XCTAssertEqual(buds.sent(0xF00F).last?.payload, [0x01, 0x03, 0x00])
        XCTAssertEqual(session.snapshot.noiseControl?.current, light)
    }

    func testPlainNoiseCancellingFallsBackToTheFirstLevel() {
        var config = FakeNothingBuds.Config()
        config.noiseLevel = 0x02  // Mid, which Ear (1) doesn't have
        config.modelIDBytes = [0x81, 0xB1]
        makeSession(name: "Nothing ear (1)", config: config)
        connect()
        session.setNoiseControl(.noiseCancelling)
        buds.run()
        XCTAssertEqual(buds.sent(0xF00F).last?.payload, [0x01, 0x01, 0x00])
        XCTAssertEqual(session.snapshot.noiseControl?.current, deep)
    }

    func testOptionTheModelLacksIsIgnored() {
        makeSession(name: "Nothing ear (1)", config: {
            var config = FakeNothingBuds.Config()
            config.modelIDBytes = [0x81, 0xB1]
            return config
        }())
        connect()
        session.setNoiseControl(medium)
        session.setNoiseControl(adaptive)
        buds.run()
        XCTAssertTrue(buds.sent(0xF00F).isEmpty)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
    }

    func testRefusedNoiseWriteRevertsAndExplains() {
        var config = FakeNothingBuds.Config()
        config.acceptedNoiseValues = [0x05, 0x07]
        makeSession(config: config)
        connect()
        session.setNoiseControl(deep)
        XCTAssertEqual(session.snapshot.noiseControl?.current, deep)
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off)
        XCTAssertEqual(session.snapshot.lastError, "The earbuds refused the noise-control change.")
        session.setNoiseControl(.transparency)
        buds.run()
        XCTAssertNil(session.snapshot.lastError)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
    }

    func testReportDuringUnansweredWriteIsIgnored() {
        var config = FakeNothingBuds.Config()
        config.silentCommands = [0xF00F]
        makeSession(config: config)
        connect()
        session.setNoiseControl(.transparency)
        buds.pushNoise(mode: 0x05, level: 0x02)
        buds.run()
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency, "the stale Off report is ignored")
        drainTimeouts()
        XCTAssertEqual(buds.sent(0xF00F).count, 3, "sent, then retried twice")
        XCTAssertEqual(session.snapshot.noiseControl?.current, .off, "read back after giving up")
    }

    // MARK: EQ

    func testEqualizerWriteAndReadBack() {
        makeSession()
        connect()
        session.setEqualizerPreset(id: 3)
        XCTAssertEqual(session.snapshot.equalizer?.currentPreset?.name, "More Bass")
        buds.run()
        XCTAssertEqual(buds.sent(0xF010).last?.payload, [0x03, 0x00])
        XCTAssertEqual(buds.sent(0xC01F).count, 2, "read back")
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 3)
    }

    func testListeningModeWriteOnCMF() {
        var config = FakeNothingBuds.Config()
        config.modelIDBytes = [0x87, 0xB1]  // B187, CMF Buds Pro 2
        makeSession(name: "CMF Buds Pro 2", config: config)
        connect()
        session.setEqualizerPreset(id: 5)
        buds.run()
        XCTAssertEqual(buds.sent(0xF01D).last?.payload, [0x05, 0x00])
        XCTAssertTrue(buds.sent(0xF010).isEmpty)
        XCTAssertEqual(session.snapshot.equalizer?.currentPreset?.name, "Classical")
    }

    func testCustomPresetIsShownAsUnknownID() {
        var config = FakeNothingBuds.Config()
        config.equalizerID = 5  // the Custom slot
        makeSession(config: config)
        connect()
        XCTAssertEqual(session.snapshot.equalizer?.currentID, 5)
        XCTAssertNil(session.snapshot.equalizer?.currentPreset)
    }

    // MARK: Channel lifecycle

    func testIntentsWhileClosedOpenTheChannelAndAreSentAfterHandshake() {
        makeSession()
        session.setNoiseControl(.transparency)
        session.setNoiseControl(deep)
        session.setEqualizerPreset(id: 2)
        XCTAssertEqual(session.queuedIntents, [.setNoiseControl(deep), .setEqualizerPreset(2)])
        XCTAssertEqual(buds.openCalls, 1)
        XCTAssertTrue(session.snapshot.isConnecting)
        buds.run()
        XCTAssertEqual(buds.sent(0xF00F).map { $0.payload }, [[0x01, 0x01, 0x00]], "newest wins")
        XCTAssertEqual(buds.sent(0xF010).map { $0.payload }, [[0x02, 0x00]])
        let commands = buds.sentCommands()
        XCTAssertLessThan(commands.firstIndex(of: 0xC01C)!, commands.firstIndex(of: 0xF00F)!)
        XCTAssertTrue(session.queuedIntents.isEmpty)
        XCTAssertEqual(session.snapshot.noiseControl?.current, deep)
    }

    func testEnsureChannelOpenIsIdempotentAndFailureClearsQueue() {
        makeSession()
        session.refreshStatus()
        session.ensureChannelOpen()
        XCTAssertEqual(buds.openCalls, 1)
        buds.opensSucceed = false
        buds.run()
        XCTAssertEqual(session.snapshot.lastError, "refused")
        XCTAssertFalse(session.snapshot.isConnecting)
        XCTAssertTrue(session.queuedIntents.isEmpty)
    }

    func testUnansweredWriteIsResentAfterReconnectAndReadyFiresOnce() {
        makeSession()
        connect()
        XCTAssertEqual(readyCount, 1)
        buds.config.silentCommands = [0xF00F]
        session.setNoiseControl(.transparency)
        buds.close()
        XCTAssertEqual(session.queuedIntents, [.setNoiseControl(.transparency)])
        XCTAssertFalse(session.snapshot.isHandshakeComplete)
        buds.config.silentCommands = []
        connect()
        XCTAssertEqual(buds.sent(0xF00F).count, 2)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        XCTAssertEqual(readyCount, 1, "not announced again on a reopen")
    }

    func testOpenWatchdog() {
        makeSession()
        session.ensureChannelOpen()
        scheduler.fire(delay: 60)
        XCTAssertFalse(session.snapshot.isConnecting)
        XCTAssertNotNil(session.snapshot.lastError)
    }

    func testSettleDelay() {
        makeSession(timing: .live)
        buds.connect()
        XCTAssertTrue(buds.received.isEmpty)
        scheduler.fire(delay: 0.3)
        buds.run()
        XCTAssertEqual(buds.sentCommands().first, 0xC001)
        XCTAssertTrue(session.snapshot.isHandshakeComplete)
    }

    func testReadyTimeoutWhenNoiseNeverReported() {
        var config = FakeNothingBuds.Config()
        config.silentCommands = [0xC01E]
        makeSession(config: config)
        connect()
        XCTAssertEqual(readyCount, 0)
        scheduler.fire(delay: 2.0)
        XCTAssertEqual(readyCount, 1)
    }

    func testRefreshReReadsBattery() {
        var timing = NothingDeviceSession.Timing()
        timing.refreshInterval = 300
        makeSession(timing: timing)
        connect()
        let reads = buds.sent(0xC007).count
        scheduler.fire(delay: 300)
        buds.run()
        XCTAssertEqual(buds.sent(0xC007).count, reads + 1)
        XCTAssertTrue(scheduler.activeDelays.contains(300), "rescheduled")
    }

    func testDriverProtocolConformance() {
        makeSession()
        let driver: HeadsetDriver = session
        XCTAssertEqual(driver.brand, .nothing)
        XCTAssertEqual(driver.transportKind, .rfcomm(serviceUUIDs: ["AEAC4A03-DFF5-498F-843A-34487CF133EB"]))
        var snapshots: [HeadsetSnapshot] = []
        driver.onSnapshotChange = { snapshots.append($0) }
        connect()
        XCTAssertEqual(snapshots.last, session.snapshot)
        XCTAssertGreaterThan(snapshots.count, 1)
    }
}
