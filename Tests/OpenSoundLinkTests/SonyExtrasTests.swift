//
//  SonyExtrasTests.swift
//  OpenSoundLinkTests
//
//  Adaptive (automatic) ambient sound, NC Optimizer, listening modes,
//  playback and volume, safe listening and wearing status: payloads (with
//  bytes from real headsets where captures exist) and the session against
//  the simulated headset. Also checks that the WF-C510 path is unchanged.
//
//  Captures: mos9527/SonyHeadphonesClient tests/ (WH-1000XM3 4.5.2,
//  WF-1000XM5 6.1.0, WF-LC900 2.0.3); the 0x89 example is from Gadgetbridge.
//

import XCTest
#if canImport(SonyMDRCore)
@testable import SonyMDRCore
#else
@testable import OpenSoundLink
#endif

final class SonyExtrasTests: XCTestCase {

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

    private func connect(name: String, model: FakeSonyHeadset.Model,
                         before: ((FakeSonyHeadset) -> Void)? = nil) {
        scheduler = ManualScheduler()
        headset = FakeSonyHeadset(model: model)
        before?(headset)
        session = SonyDeviceSession(deviceName: name, transport: headset, scheduler: scheduler)
        session.log = { [unowned self] in trace.append($0) }
        headset.session = session
        session.refreshStatus()
        headset.run()
    }

    private static let t2 = MDRDataType.command2.rawValue

    // MARK: - Payloads: adaptive ambient sound (ANC 0x19)

    func testNoiseAdaptivePayloads() {
        let layout = SonyANCLayout.v2NoiseAdaptive
        XCTAssertEqual(SonyCommand.soundModeRequest(layout: layout), [0x66, 0x19])
        XCTAssertEqual(SonyCommand.setSoundMode(.noiseCancelling, focusOnVoice: true, ambientLevel: 10, layout: layout),
                       [0x68, 0x19, 0x01, 0x01, 0x00, 0x00, 10, 0x00, 0x00])
        XCTAssertEqual(SonyCommand.setSoundMode(.ambientSound, focusOnVoice: true, ambientLevel: 18, layout: layout,
                                                adaptive: true, adaptiveSensitivity: .high),
                       [0x68, 0x19, 0x01, 0x01, 0x01, 0x01, 18, 0x01, 0x01])
        XCTAssertEqual(SonyCommand.setSoundMode(.off, focusOnVoice: false, ambientLevel: 5, layout: layout,
                                                adaptive: true, adaptiveSensitivity: .low),
                       [0x68, 0x19, 0x01, 0x00, 0x00, 0x00, 5, 0x01, 0x02])
        // Reply and notification.
        XCTAssertEqual(SonyPayloadDecoder.decode([0x67, 0x19, 0x01, 0x01, 0x01, 0x00, 0x0A, 0x01, 0x02], version: .v2),
                       .noiseAdaptiveSoundMode(.ambientSound, focusOnVoice: false, ambientLevel: 10,
                                               adaptive: true, sensitivity: .low))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x69, 0x19, 0x01, 0x01, 0x00, 0x00, 0x14, 0x00, 0x00], version: .v2),
                       .noiseAdaptiveSoundMode(.noiseCancelling, focusOnVoice: false, ambientLevel: 20,
                                               adaptive: false, sensitivity: .standard))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x67, 0x19, 0x01, 0x00, 0x00, 0x00, 0x14, 0x00, 0x00], version: .v2),
                       .noiseAdaptiveSoundMode(.off, focusOnVoice: false, ambientLevel: 20,
                                               adaptive: false, sensitivity: .standard))
        // The WF-1000XM5's 0x17 reply still decodes as before.
        XCTAssertEqual(SonyPayloadDecoder.decode([0x67, 0x17, 0x01, 0x00, 0x01, 0x00, 0x14], version: .v2),
                       .soundMode(.off, focusOnVoice: false, ambientLevel: 20,
                                  layout: .v2(subcode: 0x17, hasWindByte: false)))
        XCTAssertEqual(SonyANCLayout.defaultLayout(for: .v2, noiseAdaptive: true), .v2NoiseAdaptive)
        XCTAssertEqual(SonyANCLayout.defaultLayout(for: .v2, soundControl: .ambientOnly, noiseAdaptive: true),
                       .v2AmbientOnly(subcode: 0x22))
    }

    // MARK: - Payloads: NC Optimizer (v1)

    func testNCOptimizerPayloads() {
        XCTAssertEqual(SonyCommand.ncOptimizerStatusRequest(), [0x82, 0x01])
        XCTAssertEqual(SonyCommand.ncOptimizerResultRequest(), [0x86, 0x01])
        XCTAssertEqual(SonyCommand.setNCOptimizer(start: true), [0x84, 0x01, 0x00, 0x01])
        XCTAssertEqual(SonyCommand.setNCOptimizer(start: false), [0x84, 0x01, 0x00, 0x00])
        // WH-1000XM3 captures.
        XCTAssertEqual(SonyPayloadDecoder.decode([0x85, 0x01, 0x01, 0x00], version: .v1), .ncOptimizerPhase(.idle))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x83, 0x01, 0x00, 0x00], version: .v1), .ncOptimizerPhase(.idle))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x85, 0x01, 0x00, 0x10], version: .v1), .ncOptimizerPhase(.optimizing))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x87, 0x01, 0x01, 0x01, 0x01, 0x08], version: .v1),
                       .ncOptimizerResult(personalMeasured: true, pressure: 0.8))
        // Gadgetbridge's example notification.
        XCTAssertEqual(SonyPayloadDecoder.decode([0x89, 0x01, 0x01, 0x01, 0x01, 0x0A], version: .v1),
                       .ncOptimizerResult(personalMeasured: true, pressure: 1.0))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x87, 0x01, 0x01, 0x00, 0x01, 0x00], version: .v1),
                       .ncOptimizerResult(personalMeasured: false, pressure: nil))
        // Not decoded on v2 (where these codes have other layouts).
        XCTAssertNil(SonyPayloadDecoder.decode([0x85, 0x01, 0x00, 0x00], version: .v2))
    }

    // MARK: - Payloads: playback and volume

    func testPlaybackPayloads() {
        XCTAssertEqual(SonyCommand.playbackStatusRequest(), [0xA2, 0x01])
        XCTAssertEqual(SonyCommand.playbackControl(.play), [0xA4, 0x01, 0x00, 0x07])
        XCTAssertEqual(SonyCommand.playbackControl(.pause), [0xA4, 0x01, 0x00, 0x01])
        XCTAssertEqual(SonyCommand.playbackControl(.nextTrack), [0xA4, 0x01, 0x00, 0x02])
        XCTAssertEqual(SonyCommand.playbackControl(.previousTrack), [0xA4, 0x01, 0x00, 0x03])
        XCTAssertEqual(SonyCommand.volumeRequest(version: .v1), [0xA6, 0x01, 0x20])
        XCTAssertEqual(SonyCommand.volumeRequest(version: .v2), [0xA6, 0x20])
        XCTAssertEqual(SonyCommand.setVolume(21, version: .v1), [0xA8, 0x01, 0x20, 21])
        XCTAssertEqual(SonyCommand.setVolume(12, version: .v2), [0xA8, 0x20, 12])
        XCTAssertEqual(SonyCommand.setVolume(45, version: .v2), [0xA8, 0x20, 30])
        XCTAssertEqual(SonyCommand.setVolume(-3, version: .v1), [0xA8, 0x01, 0x20, 0])

        // WH-1000XM3 (v1) captures.
        XCTAssertEqual(SonyPayloadDecoder.decode([0xA7, 0x01, 0x20, 0x15], version: .v1), .volume(21))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xA9, 0x01, 0x20, 0x14], version: .v1), .volume(20))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xA3, 0x01, 0x00, 0x00], version: .v1), .playbackState(.unknown))
        // WF-1000XM5 and WF-LC900 (v2) captures.
        XCTAssertEqual(SonyPayloadDecoder.decode([0xA7, 0x20, 0x0C], version: .v2), .volume(12))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xA7, 0x20, 0x1E], version: .v2), .volume(30))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xA3, 0x01, 0x00, 0x02, 0x00], version: .v2), .playbackState(.paused))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xA5, 0x01, 0x00, 0x01, 0x00], version: .v2), .playbackState(.playing))
        // Track names (type 01) aren't used.
        XCTAssertNil(SonyPayloadDecoder.decode([0xA7, 0x01, 0x01, 0x00, 0x01, 0x00, 0x01, 0x00, 0x01, 0x00], version: .v2))
        XCTAssertNil(SonyPayloadDecoder.decode([0xA7, 0x20, 0x0C], version: .v1))
    }

    // MARK: - Payloads: listening modes (v2)

    func testListeningModePayloads() {
        XCTAssertEqual(SonyCommand.listeningModeRequest(type: 0x09), [0xE6, 0x09])
        XCTAssertEqual(SonyCommand.listeningModeStatusRequest(type: 0x04), [0xE2, 0x04])
        XCTAssertEqual(SonyCommand.setBackgroundMusic(true, room: .large, type: 0x09), [0xE8, 0x09, 0x00, 0x02])
        XCTAssertEqual(SonyCommand.setBackgroundMusic(false, room: .small, type: 0x03), [0xE8, 0x03, 0x01, 0x00])
        XCTAssertEqual(SonyCommand.setCinema(true), [0xE8, 0x04, 0x00])
        XCTAssertEqual(SonyCommand.setCinema(false), [0xE8, 0x04, 0x01])

        // WF-LC900 captures: BGM with error codes (type 09), on 00 / off 01.
        XCTAssertEqual(SonyPayloadDecoder.decode([0xE7, 0x09, 0x00, 0x02], version: .v2),
                       .listeningModeSetting(type: 0x09, enabled: true, room: .large))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xE9, 0x09, 0x01, 0x02], version: .v2),
                       .listeningModeSetting(type: 0x09, enabled: false, room: .large))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xE9, 0x09, 0x00, 0x01], version: .v2),
                       .listeningModeSetting(type: 0x09, enabled: true, room: .middle))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xE7, 0x04, 0x00], version: .v2),
                       .listeningModeSetting(type: 0x04, enabled: true, room: nil))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xE3, 0x09, 0x01, 0x00], version: .v2),
                       .listeningModeAvailability(type: 0x09, available: false))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xE5, 0x04, 0x00], version: .v2),
                       .listeningModeAvailability(type: 0x04, available: true))
        // The same codes still mean DSEE / connection priority (captures).
        XCTAssertEqual(SonyPayloadDecoder.decode([0xE7, 0x01, 0x01], version: .v2), .upscaling(true))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xE7, 0x00, 0x01], version: .v2), .connectionPriority(.stableConnection))
        XCTAssertNil(SonyPayloadDecoder.decode([0xE3, 0x01, 0x01], version: .v2)) // DSEE status: unused
        XCTAssertNil(SonyPayloadDecoder.decode([0xE7, 0x04, 0x00], version: .v1))
    }

    // MARK: - Payloads: safe listening, wearing status (v2, table 2)

    func testSafeListeningAndWearingPayloads() {
        XCTAssertEqual(SonyCommand.soundPressureRequest(type: 0x03), [0x5A, 0x03])
        XCTAssertEqual(SonyCommand.wearingStatusRequest(), [0xF2, 0x00])
        // WF-1000XM5 / WF-LC900 captures: no level while nothing plays.
        XCTAssertEqual(SonyPayloadDecoder.decode([0x5B, 0x03, 0xFF, 0x00], version: .v2, dataType: Self.t2),
                       .soundPressure(SoundPressureReading(level: nil, reasonCode: 0x00)))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x5B, 0x01, 0x48, 0x00], version: .v2, dataType: Self.t2),
                       .soundPressure(SoundPressureReading(level: 72, reasonCode: 0x00)))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xF3, 0x00, 0x02], version: .v2, dataType: Self.t2),
                       .wearingStatus(.leftRemoved))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xF5, 0x00, 0x04], version: .v2, dataType: Self.t2),
                       .wearingStatus(.removed))
        // Table 1's F3 / 5B are something else.
        XCTAssertNil(SonyPayloadDecoder.decode([0xF3, 0x00, 0x02], version: .v2))
        XCTAssertNil(SonyPayloadDecoder.decode([0x5B, 0x03, 0xFF, 0x00], version: .v1, dataType: Self.t2))
    }

    // MARK: - Session: adaptive ambient sound

    private static var xm6: FakeSonyHeadset.Model {
        FakeSonyHeadset.Model(version: .v2, isEarbuds: false, ancLayout: .v2NoiseAdaptive)
    }

    func testNoiseAdaptiveHeadsetUsesSubcommand19() {
        connect(name: "WH-1000XM6", model: Self.xm6) { $0.soundMode = .noiseCancelling }

        XCTAssertTrue(headset.commands.contains([0x66, 0x19]))
        XCTAssertFalse(headset.commands.contains([0x66, 0x15]), "only the sub-command the headset lists")
        XCTAssertEqual(session.status.adaptiveAmbient, false)
        XCTAssertEqual(session.status.adaptiveSensitivity, .standard)
        XCTAssertEqual(session.status.soundMode, .noiseCancelling)

        session.setAmbientLevel(14)
        session.selectAmbientSound(adaptive: true)
        headset.run()
        XCTAssertEqual(headset.ancSets.last, [0x68, 0x19, 0x01, 0x01, 0x01, 0x00, 14, 0x01, 0x00])
        XCTAssertTrue(headset.adaptiveAmbient)
        XCTAssertEqual(headset.soundMode, .ambientSound)
        XCTAssertEqual(session.status.adaptiveAmbient, true)
        XCTAssertTrue(headset.rejectedANCSets.isEmpty)

        session.setAdaptiveSensitivity(.high)
        headset.run()
        XCTAssertEqual(headset.adaptiveSensitivity, .high)
        XCTAssertEqual(session.status.adaptiveSensitivity, .high)

        // Other modes keep the headset's automatic-ambient setting.
        session.setSoundMode(.noiseCancelling)
        headset.run()
        XCTAssertEqual(headset.ancSets.last, [0x68, 0x19, 0x01, 0x01, 0x00, 0x00, 14, 0x01, 0x01])

        session.selectAmbientSound(adaptive: false)
        headset.run()
        XCTAssertFalse(headset.adaptiveAmbient)
        XCTAssertEqual(session.status.soundMode, .ambientSound)
        XCTAssertEqual(session.status.adaptiveAmbient, false)
    }

    func testNoiseAdaptiveHeadsetReportsItsSetting() {
        connect(name: "WH-1000XM6", model: Self.xm6) {
            $0.soundMode = .ambientSound
            $0.adaptiveAmbient = true
            $0.adaptiveSensitivity = .low
        }
        XCTAssertEqual(session.status.soundMode, .ambientSound)
        XCTAssertEqual(session.status.adaptiveAmbient, true)
        XCTAssertEqual(session.status.adaptiveSensitivity, .low)
    }

    func testNoiseAdaptiveLayoutFallbackWhenTheHeadsetIsSilent() {
        var model = Self.xm6
        model.answersANCQuery = false
        connect(name: "WH-1000XM6", model: model)
        session.setSoundMode(.ambientSound)
        headset.run()
        scheduler.fireAll() // layout timeout
        headset.run()
        XCTAssertEqual(headset.ancSets.last?.count, 9)
        XCTAssertEqual(headset.ancSets.last?[1], 0x19)
        XCTAssertEqual(headset.soundMode, .ambientSound)
    }

    func testHeadsetWithoutNoiseAdaptationHasNoAdaptivePill() {
        connect(name: "WH-1000XM5",
                model: FakeSonyHeadset.Model(version: .v2, ancLayout: .v2(subcode: 0x17, hasWindByte: false)))
        XCTAssertNil(session.status.adaptiveAmbient)
        XCTAssertNil(session.status.adaptiveSensitivity)
        XCTAssertFalse(headset.commands.contains([0x66, 0x19]))

        // The Ambient pill is plain Ambient Sound here.
        session.selectAmbientSound(adaptive: true)
        headset.run()
        XCTAssertEqual(headset.ancSets.last?.count, 7)
        XCTAssertEqual(headset.soundMode, .ambientSound)
        session.setAdaptiveSensitivity(.high)
        headset.run()
        XCTAssertEqual(headset.ancSets.count, 1)
    }

    // MARK: - Session: NC Optimizer

    func testNCOptimizerStartsAndShowsTheResult() {
        var model = FakeSonyHeadset.Model(version: .v1, ancLayout: .v1(windNoiseVariant: false))
        model.hasNCOptimizer = true
        connect(name: "WH-1000XM3", model: model)

        XCTAssertTrue(headset.commands.contains([0x82, 0x01]))
        XCTAssertEqual(session.status.ncOptimizer?.phase, .idle)
        XCTAssertEqual(session.status.ncOptimizer?.pressure, 0.8)
        XCTAssertEqual(session.status.ncOptimizer?.personalMeasured, true)

        session.startNCOptimizer()
        XCTAssertEqual(session.status.ncOptimizer?.phase.isRunning, true)
        headset.run()
        XCTAssertEqual(headset.commands.filter { $0.first == 0x84 }, [[0x84, 0x01, 0x00, 0x01]])
        XCTAssertEqual(session.status.ncOptimizer?.phase, .finished)
        // The new result is read when the run ends.
        XCTAssertEqual(session.status.ncOptimizer?.pressure, 0.9)

        session.cancelNCOptimizer() // not running: nothing to cancel
        headset.run()
        XCTAssertEqual(headset.commands.filter { $0.first == 0x84 }.count, 1)
    }

    func testNCOptimizerCanBeCancelled() {
        var model = FakeSonyHeadset.Model(version: .v1, ancLayout: .v1(windNoiseVariant: false))
        model.hasNCOptimizer = true
        connect(name: "WH-1000XM4", model: model)
        session.startNCOptimizer()
        session.cancelNCOptimizer()
        headset.run()
        XCTAssertEqual(headset.commands.filter { $0.first == 0x84 }.last, [0x84, 0x01, 0x00, 0x00])
        XCTAssertEqual(session.status.ncOptimizer?.phase, .idle)
    }

    func testNoOptimizerWhenNotListed() {
        connect(name: "WH-1000XM3", model: FakeSonyHeadset.Model(version: .v1, ancLayout: .v1(windNoiseVariant: false)))
        XCTAssertNil(session.status.ncOptimizer)
        XCTAssertFalse(headset.commands.contains { $0.first == 0x82 || $0.first == 0x86 })
        session.startNCOptimizer()
        headset.run()
        XCTAssertFalse(headset.commands.contains { $0.first == 0x84 })
    }

    // MARK: - Session: playback and volume

    func testPlaybackAndVolumeV2() {
        var model = FakeSonyHeadset.Model(version: .v2, ancLayout: .v2(subcode: 0x17, hasWindByte: false))
        model.hasPlayback = true
        connect(name: "WH-1000XM5", model: model)

        XCTAssertEqual(session.status.playbackState, .paused)
        XCTAssertEqual(session.status.volume, 12)

        session.sendPlaybackControl(.play)
        headset.run()
        XCTAssertTrue(headset.commands.contains([0xA4, 0x01, 0x00, 0x07]))
        XCTAssertEqual(headset.playback, .playing)
        XCTAssertEqual(session.status.playbackState, .playing)

        session.sendPlaybackControl(.nextTrack)
        headset.run()
        XCTAssertTrue(headset.commands.contains([0xA4, 0x01, 0x00, 0x02]))

        session.setVolume(20)
        headset.run()
        XCTAssertTrue(headset.commands.contains([0xA8, 0x20, 20]))
        XCTAssertEqual(headset.volume, 20)
        XCTAssertEqual(session.status.volume, 20)
    }

    func testPlaybackAndVolumeV1() {
        var model = FakeSonyHeadset.Model(version: .v1, ancLayout: .v1(windNoiseVariant: false))
        model.hasPlayback = true
        connect(name: "WH-1000XM3", model: model)
        XCTAssertTrue(headset.commands.contains([0xA6, 0x01, 0x20]))
        XCTAssertEqual(session.status.volume, 12)

        session.setVolume(31)
        headset.run()
        XCTAssertTrue(headset.commands.contains([0xA8, 0x01, 0x20, 30]))
        XCTAssertEqual(headset.volume, 30)

        session.sendPlaybackControl(.pause)
        headset.run()
        XCTAssertEqual(headset.playback, .paused)
    }

    func testVolumeChangeWhileClosedIsQueued() {
        var model = FakeSonyHeadset.Model(version: .v2, ancLayout: .v2(subcode: 0x17, hasWindByte: false))
        model.hasPlayback = true
        connect(name: "WH-1000XM5", model: model)
        headset.closeChannel()
        session.setVolume(5)
        session.setVolume(7)
        headset.run()
        XCTAssertEqual(headset.volume, 7)
        XCTAssertEqual(headset.commands.filter { $0.first == 0xA8 }, [[0xA8, 0x20, 7]])
    }

    // MARK: - Session: listening modes

    private static var listeningModel: FakeSonyHeadset.Model {
        var model = FakeSonyHeadset.Model(version: .v2, isEarbuds: true, ancLayout: .v2(subcode: 0x17, hasWindByte: false))
        model.backgroundMusicType = 0x09
        model.hasCinema = true
        return model
    }

    func testListeningModesSwitchOneOffBeforeTheOtherOn() {
        connect(name: "WF-LC900", model: Self.listeningModel)
        XCTAssertEqual(session.status.listeningModes, [.standard, .backgroundMusic, .cinema])
        XCTAssertEqual(session.status.listeningMode, .standard)
        XCTAssertEqual(session.status.backgroundMusicRoom, .middle)

        session.setListeningMode(.backgroundMusic)
        headset.run()
        let bgmOn: [UInt8] = [0xE8, 0x09, 0x00, 0x01]
        XCTAssertTrue(headset.backgroundMusicOn)
        let check = headset.commands.lastIndex(of: [0xE2, 0x09])
        let set = headset.commands.lastIndex(of: bgmOn)
        XCTAssertNotNil(check)
        XCTAssertNotNil(set)
        if let check = check, let set = set { XCTAssertLessThan(check, set, "availability is checked first") }
        XCTAssertEqual(session.status.listeningMode, .backgroundMusic)

        session.setBackgroundMusicRoom(.large)
        headset.run()
        XCTAssertTrue(headset.commands.contains([0xE8, 0x09, 0x00, 0x02]))
        XCTAssertEqual(headset.backgroundMusicRoom, .large)

        session.setListeningMode(.cinema)
        headset.run()
        let off = headset.commands.lastIndex(of: [0xE8, 0x09, 0x01, 0x02])
        let cinema = headset.commands.lastIndex(of: [0xE8, 0x04, 0x00])
        XCTAssertNotNil(off)
        XCTAssertNotNil(cinema)
        if let off = off, let cinema = cinema { XCTAssertLessThan(off, cinema) }
        XCTAssertFalse(headset.backgroundMusicOn)
        XCTAssertTrue(headset.cinemaOn)
        XCTAssertEqual(session.status.listeningMode, .cinema)

        session.setListeningMode(.standard)
        headset.run()
        XCTAssertEqual(headset.commands.last(where: { $0.first == 0xE8 }), [0xE8, 0x04, 0x01])
        XCTAssertFalse(headset.cinemaOn)
        XCTAssertEqual(session.status.listeningMode, .standard)
    }

    func testUnavailableListeningModeIsNotSwitchedOn() {
        connect(name: "WH-1000XM6", model: Self.listeningModel) { $0.backgroundMusicAvailable = false }
        XCTAssertEqual(session.status.unavailableListeningModes, [.backgroundMusic])

        session.setListeningMode(.backgroundMusic)
        headset.run()
        XCTAssertFalse(headset.commands.contains { $0.first == 0xE8 && $0[1] == 0x09 })
        XCTAssertFalse(headset.backgroundMusicOn)
        XCTAssertEqual(session.status.listeningMode, .standard)
        XCTAssertNotNil(session.status.listeningModeError)

        // Becomes available: the next try goes through.
        headset.backgroundMusicAvailable = true
        session.setListeningMode(.backgroundMusic)
        headset.run()
        XCTAssertTrue(headset.backgroundMusicOn)
        XCTAssertNil(session.status.listeningModeError)
        XCTAssertEqual(session.status.unavailableListeningModes, [])
    }

    func testListeningModeWithoutStatusReplyUsesTheLastReport() {
        connect(name: "WF-LC900", model: Self.listeningModel)
        headset.answersListeningStatus = false
        session.setListeningMode(.cinema)
        headset.run()
        XCTAssertFalse(headset.cinemaOn)
        scheduler.fireAll() // availability timeout
        headset.run()
        XCTAssertTrue(headset.cinemaOn)
        XCTAssertEqual(session.status.listeningMode, .cinema)
    }

    func testListeningModeChangeSurvivesAChannelDrop() {
        connect(name: "WF-LC900", model: Self.listeningModel)
        headset.answersListeningStatus = false
        session.setListeningMode(.cinema)
        headset.run()
        headset.closeChannel()
        headset.answersListeningStatus = true
        session.ensureChannelOpen()
        headset.run()
        XCTAssertTrue(headset.cinemaOn)
    }

    // MARK: - Session: safe listening and wearing status

    func testSoundPressureAndWearingStatus() {
        var model = FakeSonyHeadset.Model(version: .v2, isEarbuds: true, ancLayout: .v2(subcode: 0x17, hasWindByte: false))
        model.safeListeningFunction = 0x53
        model.hasWearingStatus = true
        connect(name: "WF-1000XM5", model: model) { $0.wearing = .rightRemoved }

        XCTAssertTrue(headset.table2Commands.contains([0x5A, 0x03]))
        XCTAssertTrue(headset.table2Commands.contains([0xF2, 0x00]))
        XCTAssertEqual(session.status.soundPressure, SoundPressureReading(level: nil, reasonCode: 0x00))
        XCTAssertEqual(session.status.wearingStatus, .rightRemoved)

        headset.soundPressure = 74
        session.refreshLiveReadings()
        headset.run()
        XCTAssertEqual(session.status.soundPressure?.level, 74)
    }

    func testLiveReadingsDontReopenTheChannel() {
        var model = FakeSonyHeadset.Model(version: .v2, ancLayout: .v2(subcode: 0x17, hasWindByte: false))
        model.safeListeningFunction = 0x50
        connect(name: "WH-1000XM5", model: model)
        XCTAssertTrue(headset.table2Commands.contains([0x5A, 0x00]))
        headset.closeChannel()
        let opens = headset.openCount
        session.refreshLiveReadings()
        headset.run()
        XCTAssertEqual(headset.openCount, opens)
    }

    // MARK: - WF-C510 (v2, ambient only): nothing changes

    private static let wfC510 = FakeSonyHeadset.Model(
        version: .v2, isEarbuds: true, ancLayout: .v2AmbientOnly(subcode: 0x22),
        dualBatteryCode: 0x01, answersFeatureQueries: false)

    /// Codes this branch added; none may reach a headset that doesn't list them.
    private static func isNewCommand(_ payload: [UInt8]) -> Bool {
        guard let code = payload.first else { return false }
        if [0x82, 0x84, 0x86, 0xA2, 0xA4, 0xA6, 0xA8, 0xE2].contains(code) { return true }
        if code == 0x66 || code == 0x68, payload.count > 1, payload[1] == 0x19 { return true }
        if [0xE6, 0xE8].contains(code), payload.count > 1, [0x03, 0x04, 0x09].contains(payload[1]) { return true }
        return false
    }

    func testWFC510SeesNoneOfTheNewFeatures() {
        connect(name: "WF-C510", model: Self.wfC510) { $0.soundMode = .off }

        XCTAssertNil(session.status.adaptiveAmbient)
        XCTAssertNil(session.status.adaptiveSensitivity)
        XCTAssertNil(session.status.ncOptimizer)
        XCTAssertNil(session.status.listeningModes)
        XCTAssertNil(session.status.listeningMode)
        XCTAssertNil(session.status.playbackState)
        XCTAssertNil(session.status.volume)
        XCTAssertNil(session.status.soundPressure)
        XCTAssertNil(session.status.wearingStatus)
        XCTAssertFalse(headset.commands.contains(where: Self.isNewCommand), "\(headset.commands.filter(Self.isNewCommand))")
        XCTAssertFalse(headset.table2Commands.contains { $0.first == 0x5A || $0.first == 0xF2 })

        // The new controls do nothing here.
        session.startNCOptimizer()
        session.setListeningMode(.backgroundMusic)
        session.setVolume(10)
        session.sendPlaybackControl(.play)
        session.setAdaptiveSensitivity(.high)
        headset.run()
        XCTAssertFalse(headset.commands.contains(where: Self.isNewCommand))
    }

    func testWFC510SoundModeBytesUnchanged() {
        connect(name: "WF-C510", model: Self.wfC510) { $0.soundMode = .off }
        XCTAssertEqual(session.status.soundControl, .ambientOnly)
        XCTAssertTrue(headset.commands.contains([0x66, 0x22]))

        session.setAmbientLevel(12)
        session.setSoundMode(.ambientSound)
        headset.run()
        XCTAssertEqual(headset.ancSets.last, [0x68, 0x22, 0x01, 0x01, 0x00, 12])

        // The popover's Ambient pill on a headset without automatic ambient.
        session.setSoundMode(.off)
        headset.run()
        session.selectAmbientSound(adaptive: false)
        headset.run()
        XCTAssertEqual(headset.ancSets.last, [0x68, 0x22, 0x01, 0x01, 0x00, 12])
        XCTAssertNil(session.status.adaptiveAmbient)
        XCTAssertTrue(headset.rejectedANCSets.isEmpty)
    }

    /// If a WF-C510 lists the playback controller, only that is added; its
    /// sound mode still uses 0x22.
    func testWFC510WithPlaybackKeepsItsSoundMode() {
        var model = Self.wfC510
        model.hasPlayback = true
        connect(name: "WF-C510", model: model) { $0.soundMode = .off }
        XCTAssertEqual(session.status.volume, 12)
        XCTAssertNil(session.status.adaptiveAmbient)
        session.setSoundMode(.ambientSound)
        headset.run()
        XCTAssertEqual(headset.ancSets.last?[1], 0x22)
        XCTAssertEqual(headset.ancSets.last?.count, 6)
    }
}
