//
//  SonySettingsTests.swift
//  SonyAirPodsMacTests
//
//  Capability discovery (function lists, model, firmware) and the sound and
//  device settings added from Open Sound Connect's protocol notes, against
//  the simulated headset.
//

import XCTest
#if canImport(SonyMDRCore)
@testable import SonyMDRCore
#else
@testable import SonyAirPodsMac
#endif

final class SonySettingsTests: XCTestCase {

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

    private func connect(name: String = "WH-1000XM5", model: FakeSonyHeadset.Model,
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

    private static var v2: FakeSonyHeadset.Model {
        FakeSonyHeadset.Model(version: .v2, isEarbuds: false, ancLayout: .v2(subcode: 0x17, hasWindByte: false))
    }

    private static var v1: FakeSonyHeadset.Model {
        FakeSonyHeadset.Model(version: .v1, isEarbuds: false, ancLayout: .v1(windNoiseVariant: false))
    }

    // MARK: Payloads

    func testDiscoveryPayloads() {
        XCTAssertEqual(SonyPayloadDecoder.decode([0x07, 0x00, 0x03, 0x21, 0x00, 0x2A, 0x00, 0x67, 0x00], version: .v2),
                       .supportFunctions([0x21, 0x2A, 0x67], table: 1))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x07, 0x00, 0x02, 0x11, 0x62], version: .v1),
                       .supportFunctions([0x11, 0x62], table: 1))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x05, 0x01, 0x07] + Array("WF-C510".utf8), version: .v2),
                       .deviceInfo(type: 0x01, value: "WF-C510"))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x13, 0x02, 0x02], version: .v2), .codec(.aac))
        // 0x13 is a battery notification on v1, not the codec.
        XCTAssertEqual(SonyPayloadDecoder.decode([0x13, 0x00, 0x50, 0x00], version: .v1),
                       .battery(kind: .single, level: 80, isCharging: false, rightLevel: nil, rightCharging: nil))
        // v2 plain case battery `22 02` and single `22 08`.
        XCTAssertEqual(SonyPayloadDecoder.decode([0x23, 0x02, 0x40, 0x01], version: .v2),
                       .battery(kind: .chargingCase, level: 64, isCharging: true, rightLevel: nil, rightCharging: nil))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x23, 0x08, 0x40, 0x00], version: .v2),
                       .battery(kind: .single, level: 64, isCharging: false, rightLevel: nil, rightCharging: nil))
    }

    func testSettingsPayloads() {
        XCTAssertEqual(SonyCommand.setConnectionPriority(.stableConnection, version: .v1), [0xE8, 0x01, 0x00, 0x01])
        XCTAssertEqual(SonyCommand.setConnectionPriority(.stableConnection, version: .v2), [0xE8, 0x00, 0x01])
        // v1 E7: sub 01 is priority, 02 is DSEE.
        XCTAssertEqual(SonyPayloadDecoder.decode([0xE7, 0x01, 0x00, 0x01], version: .v1), .connectionPriority(.stableConnection))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xE7, 0x02, 0x00, 0x01], version: .v1), .upscaling(true))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xE7, 0x00, 0x00], version: .v2), .connectionPriority(.soundQuality))

        let options = SpeakToChatOptions(sensitivity: .high, timeout: .long, voiceFocus: true)
        XCTAssertEqual(SonyCommand.setSpeakToChatOptions(options, version: .v1), [0xFC, 0x05, 0x00, 0x01, 0x01, 0x02])
        XCTAssertEqual(SonyCommand.setSpeakToChatOptions(options, version: .v2), [0xFC, 0x0C, 0x01, 0x02])
        XCTAssertEqual(SonyPayloadDecoder.decode([0xFB, 0x0C, 0x02, 0x03], version: .v2),
                       .speakToChatOptions(SpeakToChatOptions(sensitivity: .low, timeout: .never, voiceFocus: nil)))

        XCTAssertEqual(SonyCommand.setAutoPowerOff(0x02, version: .v1), [0xF8, 0x04, 0x01, 0x02, 0x02])
        XCTAssertEqual(SonyCommand.setAutoPowerOff(0x02, version: .v2), [0x28, 0x04, 0x02, 0x00])
        XCTAssertEqual(SonyCommand.setAutoPowerOff(0x10, version: .v2, wearingVariant: true), [0x28, 0x05, 0x10, 0x00])
        XCTAssertEqual(SonyCommand.setAutoPause(true, version: .v1), [0xF8, 0x03, 0x00, 0x01])
        XCTAssertEqual(SonyCommand.setAutoPause(true, version: .v2), [0xF8, 0x01, 0x00])
        XCTAssertEqual(SonyCommand.setVoiceGuidance(true, version: .v1), [0x48, 0x01, 0x01, 0x01])
        XCTAssertEqual(SonyCommand.setVoiceGuidance(true, version: .v2), [0x48, 0x01, 0x00])
        XCTAssertEqual(SonyCommand.setVoiceGuidanceVolume(-2), [0x48, 0x20, 0xFE, 0x00])
        XCTAssertEqual(SonyCommand.setVoiceGuidanceVolume(9), [0x48, 0x20, 0x02, 0x00])
        XCTAssertEqual(SonyCommand.setGeneralSetting(slot: 0xD1, value: true, version: .v1), [0xD8, 0xD1, 0x01, 0x01])
        XCTAssertEqual(SonyCommand.setGeneralSetting(slot: 0xD1, value: true, version: .v2), [0xD8, 0xD1, 0x00, 0x00])
        XCTAssertEqual(SonyCommand.powerOff(version: .v1), [0x22, 0x00, 0x01])
        XCTAssertEqual(SonyCommand.powerOff(version: .v2), [0x24, 0x03, 0x01])
        XCTAssertEqual(SonyCommand.setPairingMode(true, kind: .classic), [0x34, 0x00, 0x01, 0x00])
    }

    func testEqualizerBandPayloads() {
        let cap = EqualizerCapability(inquiredType: 0x00, presets: [], bandCount: 5, hasClearBass: true, stepCenter: 10)
        XCTAssertEqual(SonyCommand.setEqualizerBands([1, 2, 3, -4, 15], clearBass: -10, capability: cap,
                                                     presetID: 0xA0, version: .v2),
                       [0x58, 0x00, 0xA0, 0x06, 0, 11, 12, 13, 6, 20])
        // v1 applies bands to the editable preset (FF).
        XCTAssertEqual(SonyCommand.setEqualizerBands([0, 0, 0, 0, 0], clearBass: nil, capability: cap,
                                                     presetID: 0x10, version: .v1),
                       [0x58, 0x00, 0xFF, 0x06, 10, 10, 10, 10, 10, 10])
        var capability: [UInt8] = [0x51, 0x00, 0x06, 21, 0x02, 0x00, 0x03] + Array("Off".utf8)
        capability += [0x10, 0x00]
        XCTAssertEqual(SonyPayloadDecoder.decode(capability, version: .v2),
                       .equalizerCapability(EqualizerCapability(
                           inquiredType: 0x00,
                           presets: [EqualizerPresetInfo(id: 0x00, name: "Off"), EqualizerPresetInfo(id: 0x10, name: "Bright")],
                           bandCount: 5, hasClearBass: true, stepCenter: 10)))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x57, 0x00, 0xA0, 0x02, 0x05, 0x06], version: .v2),
                       .equalizerLevels(presetID: 0xA0, steps: [0x05, 0x06]))
    }

    // MARK: Discovery

    func testModelFirmwareAndFunctionsAreRead() {
        var model = Self.v2
        model.modelName = "WH-1000XM5"
        connect(model: model)
        XCTAssertEqual(session.status.modelName, "WH-1000XM5")
        XCTAssertEqual(session.status.firmwareVersion, "1.2.3")
        XCTAssertEqual(session.status.supportedFunctions?.contains(0x6B), true)
        XCTAssertEqual(session.status.battery?.level, 60)
    }

    func testBudgetEarbudsWithoutSoundControlHideTheSection() {
        var model = FakeSonyHeadset.Model(version: .v2, isEarbuds: true, ancLayout: .v2AmbientOnly(subcode: 0x22),
                                          dualBatteryCode: 0x01, answersANCQuery: false, answersFeatureQueries: false)
        model.extraFunctions = []
        connect(name: "Sony Earbuds", model: model) { headset in
            headset.model.answersFunctionList = true
        }
        // The fake lists 0x67, so this one is ambient-only, decided by the list alone.
        XCTAssertEqual(session.status.soundControl, .ambientOnly)
        XCTAssertEqual(session.status.form, .earbuds)
    }

    // MARK: Sound settings

    func testEqualizerBandsAndClearBass() {
        var model = Self.v2
        model.hasEqualizerBands = true
        connect(model: model)
        XCTAssertEqual(session.status.equalizer?.bandCount, 5)
        XCTAssertEqual(session.status.equalizer?.hasClearBass, true)
        XCTAssertEqual(session.status.equalizerBands, [0, 0, 0, 0, 0])
        XCTAssertEqual(session.status.clearBass, 0)

        session.setEqualizerBands([2, -3, 0, 4, 10], clearBass: 5)
        headset.run()
        XCTAssertEqual(headset.eqSteps, [15, 12, 7, 10, 14, 20])
        XCTAssertEqual(session.status.equalizerBands, [2, -3, 0, 4, 10])
        XCTAssertEqual(session.status.clearBass, 5)

        session.setEqualizerPreset(id: 0x10)
        headset.run()
        XCTAssertEqual(headset.eqPreset, 0x10)
        XCTAssertEqual(session.status.equalizerPreset, .bright)
    }

    func testConnectionPriorityAndSpeakToChatOptions() {
        var model = Self.v1
        model.hasConnectionPriority = true
        connect(name: "WH-1000XM4", model: model)
        XCTAssertEqual(session.status.connectionPriority, .soundQuality)
        XCTAssertEqual(session.status.speakToChatOptions?.timeout, .standard)

        session.setConnectionPriority(.stableConnection)
        session.setSpeakToChatOptions(SpeakToChatOptions(sensitivity: .low, timeout: .never, voiceFocus: false))
        headset.run()
        XCTAssertEqual(headset.connectionPriority, 0x01)
        XCTAssertEqual(headset.stcSensitivity, 0x02)
        XCTAssertEqual(headset.stcTimeout, 0x03)
        XCTAssertEqual(session.status.connectionPriority, .stableConnection)
        // DSEE keeps working next to it (v1 E7 sub-commands differ).
        XCTAssertEqual(session.status.supportsDSEE, true)
    }

    // MARK: Device settings

    func testAutoPowerOffAndPauseV2() {
        var model = Self.v2
        model.hasAutoPowerOff = true
        model.hasAutoPause = true
        connect(model: model)
        XCTAssertEqual(session.status.autoPowerOff, 0x01)
        XCTAssertEqual(session.status.autoPowerOffOptions, AutoPowerOff.v2Options)
        XCTAssertEqual(session.status.autoPause, true)

        session.setAutoPowerOff(0x11)
        session.setAutoPause(false)
        headset.run()
        XCTAssertEqual(headset.autoPowerOff, 0x11)
        XCTAssertFalse(headset.autoPause)
        XCTAssertEqual(session.status.autoPause, false)
    }

    func testAutoPowerOffOptionsV1() {
        var model = Self.v1
        model.hasAutoPowerOff = true
        connect(name: "WH-1000XM4", model: model)
        XCTAssertEqual(session.status.autoPowerOffOptions, [0x00, 0x01, 0x11])
        session.setAutoPowerOff(0x00)
        headset.run()
        XCTAssertEqual(headset.autoPowerOff, 0x00)
    }

    func testVoiceGuidance() {
        for base in [Self.v1, Self.v2] {
            var model = base
            model.hasVoiceGuidance = true
            connect(model: model)
            XCTAssertEqual(session.status.voiceGuidance, true, "\(base.version)")
            session.setVoiceGuidance(false)
            headset.run()
            XCTAssertFalse(headset.voiceGuidance, "\(base.version)")
            XCTAssertEqual(session.status.voiceGuidance, false, "\(base.version)")
        }
        // Volume exists on v2 only.
        XCTAssertEqual(session.status.voiceGuidanceVolume, 0)
        session.setVoiceGuidanceVolume(-1)
        headset.run()
        XCTAssertEqual(headset.voiceGuidanceVolume, -1)
    }

    func testGeneralSettings() {
        for base in [Self.v1, Self.v2] {
            var model = base
            model.generalSettings = [0xD1: "MULTIPOINT_SETTING"]
            connect(model: model) { $0.generalSettingValues[0xD1] = true }
            let setting = session.status.generalSettings.first
            XCTAssertEqual(setting?.title, "Connect to 2 Devices Simultaneously", "\(base.version)")
            XCTAssertEqual(setting?.value, true, "\(base.version)")
            XCTAssertNotNil(setting?.detail)

            session.setGeneralSetting(slot: 0xD1, value: false)
            headset.run()
            XCTAssertEqual(headset.generalSettingValues[0xD1], false, "\(base.version)")
            XCTAssertEqual(session.status.generalSettings.first?.value, false)
        }
    }

    func testPowerOffOnlyWhenListed() {
        connect(model: Self.v2)
        XCTAssertFalse(session.status.canPowerOff)
        session.powerOff()
        headset.run()
        XCTAssertFalse(headset.poweredOff)

        var model = Self.v2
        model.hasPowerOff = true
        connect(model: model)
        XCTAssertTrue(session.status.canPowerOff)
        session.powerOff()
        headset.run()
        XCTAssertTrue(headset.poweredOff)
    }

    // MARK: Multipoint extras

    private static let mac = "AA:BB:CC:DD:EE:01"
    private static let phone = "AA:BB:CC:DD:EE:02"

    private func seed(_ headset: FakeSonyHeadset, phonePlaying: Bool) {
        headset.pairedDevices = [
            PairedDevice(address: Self.mac, name: "MacBook", isConnected: true, isPlaying: !phonePlaying),
            PairedDevice(address: Self.phone, name: "Phone", isConnected: true, isPlaying: phonePlaying),
        ]
    }

    func testPairingMode() {
        var model = Self.v2
        model.pairedListKind = .classic
        connect(model: model) { self.seed($0, phonePlaying: false) }
        XCTAssertEqual(session.status.pairingMode, false)
        session.setPairingMode(true)
        headset.run()
        XCTAssertTrue(headset.pairingMode)
        XCTAssertEqual(session.status.pairingMode, true)
    }

    func testPinToThisMacSwitchesAudioBack() {
        var model = Self.v2
        model.pairedListKind = .classic
        connect(model: model) { self.seed($0, phonePlaying: true) }
        session.localAddress = Self.mac
        XCTAssertEqual(session.status.pairedDevices?.first { $0.isPlaying }?.address, Self.phone)

        session.pinPlaybackToLocalDevice = true
        headset.run()
        XCTAssertEqual(session.status.pairedDevices?.first { $0.isPlaying }?.address, Self.mac)
        XCTAssertTrue(headset.table2Commands.contains([0x3C, 0x01] + Array(Self.mac.utf8)))
    }

    func testV1MultipointListUsesItsOwnType() {
        var model = Self.v1
        model.pairedListKind = .classicV1
        connect(name: "WH-1000XM4", model: model) { self.seed($0, phonePlaying: false) }
        XCTAssertEqual(session.status.pairedDevices?.count, 2)
        XCTAssertTrue(headset.table2Commands.contains([0x36, 0x01]))
        // Pinning never sends the v2-only switch command on v1.
        session.localAddress = Self.phone
        session.pinPlaybackToLocalDevice = true
        headset.run()
        XCTAssertFalse(headset.table2Commands.contains { $0.first == 0x3C })
    }

    // MARK: Open watchdog

    func testConnectingGivesUpWhenTheChannelNeverOpens() {
        scheduler = ManualScheduler()
        headset = FakeSonyHeadset(model: Self.v2)
        session = SonyDeviceSession(deviceName: "WF-C510", transport: headset, scheduler: scheduler)
        session.log = { [unowned self] in trace.append($0) }
        headset.session = session
        session.refreshStatus()            // transport never calls back
        XCTAssertTrue(session.status.isConnecting)
        scheduler.fireAll()
        XCTAssertFalse(session.status.isConnecting)
        XCTAssertNotNil(session.status.lastError)
    }

    func testWatchdogIsCancelledOnceTheChannelOpens() {
        connect(model: Self.v2)
        scheduler.fireAll()                // discovery and status timers only
        headset.run()
        XCTAssertFalse(session.status.isConnecting)
        XCTAssertNil(session.status.lastError)
    }

    // MARK: Connection timing and readiness

    private func makeSession(model: FakeSonyHeadset.Model, timing: SonyDeviceSession.Timing) {
        scheduler = ManualScheduler()
        headset = FakeSonyHeadset(model: model)
        session = SonyDeviceSession(deviceName: "WF-C510", transport: headset,
                                    scheduler: scheduler, timing: timing)
        session.log = { [unowned self] in trace.append($0) }
        headset.session = session
    }

    func testReadyNeverFiresWhileTheChannelIsClosed() {
        makeSession(model: Self.v2, timing: SonyDeviceSession.Timing())
        var readyCount = 0
        session.onReady = { readyCount += 1 }
        session.refreshStatus()            // open requested, never completed
        scheduler.fireAll()
        scheduler.fireAll()
        XCTAssertEqual(readyCount, 0, "the HUD must not announce a connection that never opened")
    }

    func testReadyFiresOnceAfterBatteryAndSoundMode() {
        makeSession(model: Self.v2, timing: SonyDeviceSession.Timing())
        var readyCount = 0
        var batteryAtReady: BatteryReading?
        session.onReady = { [unowned self] in
            readyCount += 1
            batteryAtReady = session.status.battery
        }
        session.refreshStatus()
        headset.run()
        scheduler.fireAll()
        headset.run()
        XCTAssertEqual(readyCount, 1)
        XCTAssertNotNil(batteryAtReady, "announced before the battery was known")

        // Sony closes the channel; the silent reopen must not announce again.
        headset.closeChannel()
        session.refreshStatus()
        headset.run()
        scheduler.fireAll()
        headset.run()
        XCTAssertEqual(readyCount, 1)
    }

    func testSettleDelayHoldsInitBack() {
        var timing = SonyDeviceSession.Timing()
        timing.settleDelay = 0.35
        makeSession(model: Self.v2, timing: timing)
        session.refreshStatus()
        headset.run()                      // channel opens
        XCTAssertTrue(headset.isOpen)
        XCTAssertTrue(headset.commands.isEmpty, "Init went out before the settle delay")
        scheduler.fireAll()                // settle elapsed
        headset.run()
        XCTAssertEqual(headset.commands.first, SonyCommand.initRequest())
        XCTAssertTrue(session.status.isHandshakeComplete)
    }

    func testRefreshRereadsBatteryWhileConnected() {
        var timing = SonyDeviceSession.Timing()
        timing.refreshInterval = 60
        makeSession(model: Self.v2, timing: timing)
        session.refreshStatus()
        headset.run()
        scheduler.fireAll()
        headset.run()
        let batteryQueries = { [unowned self] in
            headset.commands.filter { $0.first == SonyCommand.batteryRequest(type: 0x00, version: .v2).first }.count
        }
        let before = batteryQueries()
        XCTAssertGreaterThan(before, 0)
        scheduler.fireAll()                // refresh interval elapsed
        headset.run()
        XCTAssertGreaterThan(batteryQueries(), before)
    }
}
