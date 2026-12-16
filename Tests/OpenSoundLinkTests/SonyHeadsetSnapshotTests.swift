//
//  SonyHeadsetSnapshotTests.swift
//  OpenSoundLinkTests
//
//  The Sony status as the brand-neutral model sees it.
//

import XCTest
#if canImport(HeadsetCore)
@testable import HeadsetCore
#else
@testable import OpenSoundLink
#endif

final class SonyHeadsetSnapshotTests: XCTestCase {

    /// A WF-C510 as it reports itself: ambient-only, earbuds, no DSEE.
    private func wfC510() -> SonyDeviceStatus {
        var status = SonyDeviceStatus()
        status.form = .earbuds
        status.soundControl = .ambientOnly
        status.protocolVersion = .v2
        status.isChannelOpen = true
        status.isHandshakeComplete = true
        status.leftBattery = BatteryReading(level: 80, isCharging: false)
        status.rightBattery = BatteryReading(level: 70, isCharging: true)
        status.caseBattery = BatteryReading(level: 40, isCharging: false)
        status.soundMode = .ambientSound
        status.ambientLevel = 12
        status.focusOnVoice = true
        status.supportsEqualizer = true
        status.equalizerPresetID = 0x16
        status.supportsDSEE = false
        status.supportsSpeakToChat = false
        status.modelName = "WF-C510"
        status.firmwareVersion = "1.2.0"
        return status
    }

    func testSoundModesMapToNoiseSelections() {
        XCTAssertEqual(SoundMode.noiseCancelling.headsetSelection, .noiseCancelling)
        XCTAssertEqual(SoundMode.ambientSound.headsetSelection, .transparency)
        XCTAssertEqual(SoundMode.off.headsetSelection, .off)
        for mode in SoundMode.allCases {
            XCTAssertEqual(SoundMode(mode.headsetSelection), mode)
        }
        XCTAssertEqual(SoundMode(HeadsetNoiseSelection(.noiseCancelling, level: .deep)), .noiseCancelling)
        XCTAssertNil(SoundMode(.adaptive))
    }

    func testAmbientOnlyEarbuds() {
        let snapshot = wfC510().headsetSnapshot(deviceName: "WF-C510")
        XCTAssertEqual(snapshot.brand, .sony)
        XCTAssertEqual(snapshot.deviceName, "WF-C510")
        XCTAssertEqual(snapshot.modelName, "WF-C510")
        XCTAssertEqual(snapshot.form, .earbuds)
        XCTAssertTrue(snapshot.isChannelOpen)
        XCTAssertTrue(snapshot.isHandshakeComplete)
        XCTAssertNil(snapshot.batteries.single)
        XCTAssertEqual(snapshot.batteries.left, HeadsetBattery(level: 80))
        XCTAssertEqual(snapshot.batteries.right, HeadsetBattery(level: 70, isCharging: true))
        XCTAssertEqual(snapshot.batteries.chargingCase, HeadsetBattery(level: 40))
        XCTAssertEqual(snapshot.batteries.lowestBud?.level, 70)
        XCTAssertEqual(snapshot.noiseControl?.options, [.transparency, .off])
        XCTAssertEqual(snapshot.noiseControl?.modes, [.transparency, .off])
        XCTAssertEqual(snapshot.noiseControl?.current, .transparency)
        XCTAssertEqual(snapshot.noiseControl?.noiseCancellingLevels, [])
        XCTAssertEqual(snapshot.equalizer?.currentID, 0x16)
        XCTAssertEqual(snapshot.equalizer?.currentPreset?.name, "Bass Boost")
        XCTAssertNil(snapshot.equalizer?.bands)
        XCTAssertEqual(snapshot.firmwareVersion, "1.2.0")
        XCTAssertNil(snapshot.playback)
        XCTAssertNil(snapshot.volume)
        XCTAssertNil(snapshot.soundStyle)
        XCTAssertNil(snapshot.wear)
        XCTAssertEqual(snapshot.extras.map(\.id), [SonySettingID.ambientLevel, SonySettingID.focusOnVoice])
        XCTAssertEqual(snapshot.extras.first?.value, .level(12, range: 1...20))
        XCTAssertEqual(snapshot.extras.last?.value, .toggle(true))
    }

    func testFlagshipOverEar() {
        var status = SonyDeviceStatus()
        status.battery = BatteryReading(level: 55, isCharging: false)
        status.soundMode = .noiseCancelling
        status.supportsDSEE = true
        status.dseeEnabled = true
        status.supportsSpeakToChat = true
        status.speakToChatOptions = SpeakToChatOptions(sensitivity: .high, timeout: .long, voiceFocus: nil)
        status.supportsEqualizer = true
        status.equalizer = EqualizerCapability(inquiredType: 0, presets: [EqualizerPresetInfo(id: 0x00, name: "Off"),
                                                                          EqualizerPresetInfo(id: 0xA0, name: "Manual")],
                                               bandCount: 5, hasClearBass: true, stepCenter: 10)
        status.equalizerPresetID = 0xA0
        status.equalizerBands = [1, 2, 3, 4, 5]
        status.wearingStatus = .worn
        status.playbackState = .playing
        status.volume = 12
        status.listeningModes = [.standard, .backgroundMusic, .cinema]
        status.listeningMode = .backgroundMusic
        status.backgroundMusicRoom = .middle
        status.unavailableListeningModes = [.cinema]
        status.lastError = "Oops"

        let snapshot = status.headsetSnapshot(deviceName: "WH-1000XM5")
        XCTAssertEqual(snapshot.form, .overEar)
        XCTAssertEqual(snapshot.batteries.single, HeadsetBattery(level: 55))
        XCTAssertEqual(snapshot.batteries.lowestBud?.level, 55)
        XCTAssertEqual(snapshot.noiseControl?.options, [.noiseCancelling, .transparency, .off])
        XCTAssertEqual(snapshot.noiseControl?.current, .noiseCancelling)
        XCTAssertEqual(snapshot.equalizer?.presets.map(\.id), [0x00, 0xA0])
        XCTAssertEqual(snapshot.equalizer?.bands,
                       HeadsetEqualizerBands(labels: ["400", "1k", "2.5k", "6.3k", "16k"], range: -10...10,
                                             values: [1, 2, 3, 4, 5]))
        XCTAssertEqual(snapshot.wear, HeadsetWearState(onHead: true))
        XCTAssertEqual(snapshot.playback, .playing)
        XCTAssertEqual(snapshot.playbackControls, [.play, .pause, .next, .previous])
        XCTAssertEqual(snapshot.volume, HeadsetLevel(value: 12, range: 0...30))
        XCTAssertEqual(snapshot.soundStyle?.options.map(\.id), ["standard", "backgroundMusic", "cinema"])
        XCTAssertEqual(snapshot.soundStyle?.currentID, "backgroundMusic")
        XCTAssertEqual(snapshot.soundStyle?.unavailableIDs, ["cinema"])
        XCTAssertEqual(snapshot.lastError, "Oops")
        XCTAssertEqual(snapshot.extras.map(\.id), [
            SonySettingID.ambientLevel, SonySettingID.focusOnVoice, SonySettingID.backgroundMusicRoom,
            SonySettingID.dsee, SonySettingID.speakToChat, SonySettingID.speakToChatSensitivity,
            SonySettingID.speakToChatTimeout
        ])
        let room = snapshot.extras.first { $0.id == SonySettingID.backgroundMusicRoom }
        XCTAssertEqual(room?.page, .sound)
        if case .choice(let id, let options)? = room?.value {
            XCTAssertEqual(id, "1")
            XCTAssertEqual(options.map(\.title), ["My Room", "Living Room", "Café"])
        } else {
            XCTFail("room should be a choice")
        }
        XCTAssertEqual(snapshot.extras.first { $0.id == SonySettingID.speakToChat }?.page, .voice)
    }

    func testFeaturesNotReportedOrMissingStayHidden() {
        var status = SonyDeviceStatus()
        status.soundControl = .none
        status.supportsEqualizer = false
        let snapshot = status.headsetSnapshot(deviceName: "WH-CH520")
        XCTAssertNil(snapshot.noiseControl)
        XCTAssertNil(snapshot.equalizer)
        // Not answered yet: the equalizer is shown, as in the Sony UI.
        status.supportsEqualizer = nil
        XCTAssertNotNil(status.headsetSnapshot(deviceName: "WH-CH520").equalizer)
        // DSEE and Speak-to-Chat count as extras only once reported.
        XCTAssertTrue(status.sonyExtras.isEmpty)
    }

    func testEqualizerChoicesIncludeTheCurrentPreset() {
        var status = SonyDeviceStatus()
        status.equalizerPresetID = 0x05
        let choices = status.equalizerPresetChoices
        XCTAssertEqual(choices.map(\.id), SonyEQPreset.selectable.map(\.rawValue) + [0x05])
        XCTAssertEqual(choices.last?.name, "EDM")
    }

    func testWearingStatus() {
        XCTAssertEqual(WearingStatus.leftRemoved.headsetWear(for: .earbuds),
                       HeadsetWearState(leftInEar: false, rightInEar: true))
        XCTAssertEqual(WearingStatus.rightRemoved.headsetWear(for: .earbuds),
                       HeadsetWearState(leftInEar: true, rightInEar: false))
        XCTAssertEqual(WearingStatus.removed.headsetWear(for: .earbuds),
                       HeadsetWearState(leftInEar: false, rightInEar: false))
        XCTAssertEqual(WearingStatus.removed.headsetWear(for: .overEar), HeadsetWearState(onHead: false))
        XCTAssertNil(WearingStatus.unknown.headsetWear(for: .earbuds))
    }

    func testControlsAndDeviceExtras() {
        var status = SonyDeviceStatus()
        status.soundControl = .none
        status.buttonFunctions = ButtonAssignment(left: .playback, right: .volume)
        status.ambientButtonCycle = .ambientOff
        status.touchSensorEnabled = false
        status.generalSettings = [GeneralSetting(slot: 0xD2, key: "MULTIPOINT_SETTING", isBoolean: true, value: true),
                                  GeneralSetting(slot: 0xD3, key: "X", isBoolean: false, value: nil)]
        status.autoPause = true
        status.autoPowerOff = 0x11
        status.autoPowerOffOptions = [0x00, 0x01]
        status.voiceGuidance = true
        status.voiceGuidanceVolume = -1
        let extras = status.sonyExtras
        XCTAssertEqual(extras.map(\.id), [
            SonySettingID.voiceGuidance, SonySettingID.voiceGuidanceVolume,
            SonySettingID.leftButton, SonySettingID.rightButton, SonySettingID.ambientButtonCycle,
            SonySettingID.touchSensor, "sony.general.210", SonySettingID.autoPause, SonySettingID.autoPowerOff
        ])
        XCTAssertEqual(extras[1].value, .level(-1, range: -2...2))
        if case .choice(let id, let options) = extras[2].value {
            XCTAssertEqual(id, "playback")
            XCTAssertEqual(options.count, EarbudButtonFunction.allCases.count)
        } else {
            XCTFail("button should be a choice")
        }
        if case .choice(let id, let options) = extras.last?.value {
            XCTAssertEqual(id, "17")
            XCTAssertEqual(options.map(\.id), ["0", "1", "17"])
        } else {
            XCTFail("auto power off should be a choice")
        }
    }
}
