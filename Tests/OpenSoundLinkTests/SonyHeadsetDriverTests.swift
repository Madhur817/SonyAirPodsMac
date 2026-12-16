//
//  SonyHeadsetDriverTests.swift
//  OpenSoundLinkTests
//
//  The Sony session through the brand-neutral HeadsetDriver protocol: every
//  call must send exactly what the matching Sony setter sends.
//

import XCTest
#if canImport(HeadsetCore)
@testable import HeadsetCore
#else
@testable import OpenSoundLink
#endif

final class SonyHeadsetDriverTests: XCTestCase {

    private static let wfC510: FakeSonyHeadset.Model = {
        var model = FakeSonyHeadset.Model()
        model.isEarbuds = true
        model.dualBatteryCode = 0x01
        model.ancLayout = .v2AmbientOnly(subcode: 0x22)
        model.answersFeatureQueries = false
        model.hasButtonFunctions = true
        model.modelName = "WF-C510"
        return model
    }()

    private static let flagship: FakeSonyHeadset.Model = {
        var model = FakeSonyHeadset.Model()
        model.hasEqualizerBands = true
        model.hasConnectionPriority = true
        model.hasAutoPause = true
        model.hasVoiceGuidance = true
        model.generalSettings = [0xD1: "MULTIPOINT_SETTING"]
        model.hasPlayback = true
        model.backgroundMusicType = 0x03
        model.hasCinema = true
        return model
    }()

    private struct Run {
        let scheduler: ManualScheduler
        let headset: FakeSonyHeadset
        let session: SonyDeviceSession
    }

    private func connect(_ name: String, _ model: FakeSonyHeadset.Model) -> Run {
        let scheduler = ManualScheduler()
        let headset = FakeSonyHeadset(model: model)
        headset.soundMode = .ambientSound
        let session = SonyDeviceSession(deviceName: name, transport: headset, scheduler: scheduler)
        headset.session = session
        session.refreshStatus()
        headset.run()
        scheduler.fireAll()
        headset.run()
        return Run(scheduler: scheduler, headset: headset, session: session)
    }

    /// Runs `sony` on one connected headset and `driver` on another, and
    /// checks that both sent the same commands and ended in the same status.
    private func assertSame(_ name: String, _ model: FakeSonyHeadset.Model,
                            sony: (SonyDeviceSession) -> Void, driver: (HeadsetDriver) -> Void,
                            file: StaticString = #filePath, line: UInt = #line) {
        let a = connect(name, model)
        let b = connect(name, model)
        XCTAssertEqual(a.headset.commands, b.headset.commands, "handshakes differ", file: file, line: line)
        let before = a.headset.commands.count
        sony(a.session)
        driver(b.session)
        a.headset.run()
        b.headset.run()
        XCTAssertGreaterThan(a.headset.commands.count, before, "nothing was sent", file: file, line: line)
        XCTAssertEqual(a.headset.commands, b.headset.commands, file: file, line: line)
        XCTAssertEqual(a.session.status, b.session.status, file: file, line: line)
    }

    func testIdentityAndTransport() {
        let run = connect("WF-C510", Self.wfC510)
        let driver: HeadsetDriver = run.session
        XCTAssertEqual(driver.brand, .sony)
        XCTAssertEqual(driver.transportKind, .rfcomm(serviceUUIDs: [SonyServiceUUID.mdrV2, SonyServiceUUID.mdrV1]))
        XCTAssertEqual(driver.snapshot, run.session.status.headsetSnapshot(deviceName: "WF-C510"))
        XCTAssertEqual(driver.snapshot.noiseControl?.options, [.transparency, .off])

        let session = SonyDeviceSession(deviceName: "WH-1000XM4", transport: FakeSonyHeadset(model: .init()),
                                        scheduler: ManualScheduler())
        session.transportWillOpen(serviceUUID: SonyServiceUUID.mdrV1.lowercased())
        XCTAssertEqual(session.versionHint, .v1)
        session.transportWillOpen(serviceUUID: SonyServiceUUID.mdrV2)
        XCTAssertEqual(session.versionHint, .v2)
    }

    func testSnapshotChangesAreReported() {
        let run = connect("WF-C510", Self.wfC510)
        var snapshots: [HeadsetSnapshot] = []
        run.session.onSnapshotChange = { snapshots.append($0) }
        XCTAssertEqual(run.session.status.soundMode, .ambientSound)
        run.session.setNoiseControl(.off)
        XCTAssertEqual(snapshots.last?.noiseControl?.current, .off)
    }

    func testNoiseControlIsTheSonySoundMode() {
        assertSame("WF-C510", Self.wfC510, sony: { $0.setSoundMode(.off) }, driver: { $0.setNoiseControl(.off) })
        assertSame("WH-1000XM4", Self.flagship, sony: { $0.setSoundMode(.ambientSound) },
                   driver: { $0.setNoiseControl(.transparency) })
        assertSame("WH-1000XM4", Self.flagship, sony: { $0.setSoundMode(.off) },
                   driver: { $0.setNoiseControl(.off) })
    }

    func testUnknownModesAreIgnored() {
        let run = connect("WF-C510", Self.wfC510)
        let before = run.headset.commands
        let status = run.session.status
        run.session.setNoiseControl(.adaptive)
        run.session.setNoiseControl(.noiseCancelling)   // the WF-C510 has none
        run.session.set(settingID: "sony.nothing", value: .toggle(true))
        run.session.set(settingID: SonySettingID.ambientLevel, value: .toggle(true))
        run.headset.run()
        XCTAssertEqual(run.headset.commands, before)
        XCTAssertEqual(run.session.status, status)
    }

    func testExtrasGoThroughTheSonySetters() {
        assertSame("WF-C510", Self.wfC510, sony: { $0.setAmbientLevel(7) },
                   driver: { $0.set(settingID: SonySettingID.ambientLevel, value: .level(7, range: 1...20)) })
        assertSame("WF-C510", Self.wfC510, sony: { $0.setFocusOnVoice(true) },
                   driver: { $0.set(settingID: SonySettingID.focusOnVoice, value: .toggle(true)) })
        assertSame("WF-C510", Self.wfC510,
                   sony: { $0.setButtonFunctions(ButtonAssignment(left: .volume, right: .playback)) },
                   driver: { $0.set(settingID: SonySettingID.leftButton, value: .choice(id: "volume", options: [])) })
        assertSame("WH-1000XM4", Self.flagship, sony: { $0.setDSEE(true) },
                   driver: { $0.set(settingID: SonySettingID.dsee, value: .toggle(true)) })
        assertSame("WH-1000XM4", Self.flagship, sony: { $0.setSpeakToChat(true) },
                   driver: { $0.set(settingID: SonySettingID.speakToChat, value: .toggle(true)) })
        assertSame("WH-1000XM4", Self.flagship, sony: { $0.setConnectionPriority(.stableConnection) },
                   driver: { $0.set(settingID: SonySettingID.connectionPriority, value: .choice(id: "1", options: [])) })
        assertSame("WH-1000XM4", Self.flagship, sony: { $0.setAutoPause(false) },
                   driver: { $0.set(settingID: SonySettingID.autoPause, value: .toggle(false)) })
        assertSame("WH-1000XM4", Self.flagship, sony: { $0.setVoiceGuidance(false) },
                   driver: { $0.set(settingID: SonySettingID.voiceGuidance, value: .toggle(false)) })
        assertSame("WH-1000XM4", Self.flagship, sony: { $0.setGeneralSetting(slot: 0xD1, value: true) },
                   driver: { $0.set(settingID: SonySettingID.general(slot: 0xD1), value: .toggle(true)) })
    }

    func testPlaybackAndListeningMode() {
        assertSame("WH-1000XM4", Self.flagship, sony: { $0.sendPlaybackControl(.play) },
                   driver: { $0.sendMediaKey(.play) })
        assertSame("WH-1000XM4", Self.flagship, sony: { $0.sendPlaybackControl(.nextTrack) },
                   driver: { $0.sendMediaKey(.next) })
        assertSame("WH-1000XM4", Self.flagship, sony: { $0.setVolume(20) }, driver: { $0.setVolume(20) })
        assertSame("WH-1000XM4", Self.flagship, sony: { $0.setListeningMode(.cinema) },
                   driver: { $0.setSoundStyle(id: "cinema") })
    }

    func testEqualizerPreset() {
        assertSame("WH-1000XM4", Self.flagship, sony: { $0.setEqualizer(.bassBoost) },
                   driver: { $0.setEqualizerPreset(id: SonyEQPreset.bassBoost.rawValue) })
    }
}
