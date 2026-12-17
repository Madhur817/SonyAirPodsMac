//
//  HeadsetSceneTests.swift
//  HeadsetCoreTests
//
//  Scenes on a brand other than Sony: what a scene saves from the
//  brand-neutral snapshot, what applying it sends through the driver, how
//  the stored form keeps Sony scenes readable, and the scene shortcut.
//

import XCTest
@testable import HeadsetCore

final class HeadsetSceneTests: XCTestCase {

    private var scheduler: HeadsetManualScheduler!
    private var buds: FakeOPPOBuds!
    private var session: OPPODeviceSession!

    private static let sampleID = UUID(uuidString: "0E5A4C59-6D43-4B53-9F0F-4E1C2B7A9D10")!

    private func connectBudsFour() {
        scheduler = HeadsetManualScheduler()
        buds = FakeOPPOBuds()
        session = OPPODeviceSession(deviceName: "OnePlus Buds 4", transport: buds, scheduler: scheduler,
                                    now: { Date(timeIntervalSince1970: 1_800_000_000) })
        buds.session = session
        buds.connect()
        buds.run()
    }

    /// A snapshot with one extra of each kind a scene can hold.
    private static var snapshotWithExtras: HeadsetSnapshot {
        var snapshot = HeadsetSnapshot(brand: .oppoFamily, deviceName: "Buds")
        snapshot.noiseControl = HeadsetNoiseControlState(
            options: [.noiseCancelling, HeadsetNoiseSelection(.noiseCancelling, level: .deep), .transparency, .off],
            current: HeadsetNoiseSelection(.noiseCancelling, level: .deep))
        snapshot.equalizer = HeadsetEqualizerState(presets: [HeadsetEqualizerPreset(id: 0, name: "Balanced"),
                                                             HeadsetEqualizerPreset(id: 1, name: "Bass")],
                                                   currentID: 1)
        snapshot.extras = [
            HeadsetSetting(id: "oppo.gameMode", title: "Game Mode", page: .sound, value: .toggle(true)),
            HeadsetSetting(id: "oppo.bass", title: "Bass Level", page: .sound, value: .level(3, range: 0...5)),
            HeadsetSetting(id: "oppo.spatial", title: "Spatial Audio", page: .voice,
                           value: .choice(id: "music", options: [HeadsetChoiceOption(id: "music", title: "Music"),
                                                                 HeadsetChoiceOption(id: "film", title: "Film")])),
            HeadsetSetting(id: "oppo.touchLock", title: "Touch Lock", page: .controls, value: .toggle(false)),
            HeadsetSetting(id: "oppo.findBuds", title: "Find", page: .sound, value: .action(progress: nil))
        ]
        return snapshot
    }

    // MARK: Capture

    func testCapturesWhatTheSnapshotReports() {
        let scene = Self.snapshotWithExtras.capturedScene(id: Self.sampleID, name: "Commute")
        XCTAssertEqual(scene.id, Self.sampleID)
        XCTAssertEqual(scene.noiseControl, HeadsetNoiseSelection(.noiseCancelling, level: .deep))
        XCTAssertEqual(scene.soundMode, .noiseCancelling, "Sony reads it as its own mode")
        XCTAssertEqual(scene.equalizerPresetID, 1)
        XCTAssertEqual(scene.extras, ["oppo.gameMode": .flag(true), "oppo.bass": .number(3), "oppo.spatial": .text("music")],
                       "sound and voice settings only; no controls, actions or readings")
        XCTAssertNil(scene.ambientLevel)
        XCTAssertTrue(SoundScene.canCapture(Self.snapshotWithExtras))
        XCTAssertFalse(SoundScene.canCapture(HeadsetSnapshot(brand: .oppoFamily, deviceName: "x")))
        var withoutPreset = scene
        withoutPreset.equalizerPresetID = nil
        XCTAssertEqual(withoutPreset.summary, "Noise Cancelling (Deep) · Bass 3 · GameMode on · Spatial")
    }

    func testCapturingFromBudsKeepsWhatTheyDoNotReport() {
        connectBudsFour()
        var scene = SoundScene(name: "Mixed", soundMode: .ambientSound, ambientLevel: 12, dsee: true)
        XCTAssertTrue(scene.capture(session.snapshot))
        XCTAssertEqual(scene.noiseControl, .off)
        XCTAssertNil(scene.ambientLevel, "the sound mode group is replaced")
        XCTAssertEqual(scene.dsee, true, "kept: these buds don't have it")
        XCTAssertEqual(scene.equalizerPresetID, session.snapshot.equalizer?.currentID)
    }

    // MARK: Summary

    func testSummaryUsesTheBrandsPresetName() {
        let scene = Self.snapshotWithExtras.capturedScene(id: Self.sampleID, name: "Commute")
        XCTAssertEqual(scene.equalizerPresetName, "Bass")
        XCTAssertTrue(scene.isFromOtherBrand)
        let expected = "Noise Cancelling (Deep) · Bass · Bass 3 · GameMode on · Spatial"
        XCTAssertEqual(scene.summary, expected, "not Sony's name for preset 1")
        XCTAssertEqual(scene.summary(on: Self.snapshotWithExtras), expected)
        XCTAssertEqual(scene.summary(on: SonyDeviceStatus()), expected)
        XCTAssertEqual(scene.equalizerTitle(), "Bass")
    }

    func testPresetNameIsStoredAndRead() {
        let scene = Self.snapshotWithExtras.capturedScene(id: Self.sampleID, name: "Commute")
        let text = String(decoding: SceneLibrary(scenes: [scene]).jsonData, as: UTF8.self)
        XCTAssertTrue(text.contains(#""equalizerPreset":1,"equalizerPresetName":"Bass""#), text)
        let decoded = SceneLibrary(jsonData: Data(text.utf8)).scenes
        XCTAssertEqual(decoded, [scene])
        XCTAssertEqual(decoded.first?.summary, scene.summary)

        // A name without a preset, or of the wrong type, is dropped.
        let json = """
        [{"id": "0E5A4C59-6D43-4B53-9F0F-4E1C2B7A9D10", "name": "A", "equalizerPresetName": "Bass", "soundMode": "off"},
         {"id": "6A0C8E35-1B7F-4D0A-8C55-2F9E3D4B1A20", "name": "B", "equalizerPreset": 1, "equalizerPresetName": 4}]
        """
        let scenes = SceneLibrary(jsonData: Data(json.utf8)).scenes
        XCTAssertEqual(scenes.map(\.name), ["A", "B"])
        XCTAssertNil(scenes[0].equalizerPresetName)
        XCTAssertEqual(scenes[1].equalizerPresetID, 1)
        XCTAssertNil(scenes[1].equalizerPresetName)
        let reencoded = String(decoding: SceneLibrary(scenes: [scenes[0]]).jsonData, as: UTF8.self)
        XCTAssertFalse(reencoded.contains("equalizerPresetName"))
    }

    func testOlderScenesWithoutANameUseTheConnectedHeadset() {
        // Saved by 1.3 on OPPO buds: their settings, preset 1, no name.
        let json = """
        [{"id": "0E5A4C59-6D43-4B53-9F0F-4E1C2B7A9D10", "name": "Old", "soundMode": "noiseCancelling",
          "noiseLevel": "deep", "equalizerPreset": 1, "extras": {"oppo.gameMode": true}}]
        """
        let old = SceneLibrary(jsonData: Data(json.utf8)).scenes[0]
        XCTAssertNil(old.equalizerPresetName)
        XCTAssertEqual(old.summary(on: Self.snapshotWithExtras), "Noise Cancelling (Deep) · Bass · GameMode on")
        XCTAssertEqual(old.summary, "Noise Cancelling (Deep) · Equalizer · GameMode on",
                       "never Sony's name for another brand's preset")

        // Only a preset: Sony's name unless the connected headset of another brand lists it.
        let bare = SoundScene(id: Self.sampleID, name: "Bare", equalizerPresetID: 1)
        XCTAssertEqual(bare.summary(on: Self.snapshotWithExtras), "Bass")
        XCTAssertEqual(bare.summary, EqualizerPresetInfo.displayName(for: 1))
        XCTAssertEqual(bare.summary(on: SonyDeviceStatus()), EqualizerPresetInfo.displayName(for: 1))

        // Updating it from the buds stores the name.
        var updated = old
        XCTAssertTrue(updated.capture(Self.snapshotWithExtras))
        XCTAssertEqual(updated.equalizerPresetName, "Bass")
    }

    func testCustomPresetMissingFromTheListHasNoName() {
        var snapshot = Self.snapshotWithExtras
        snapshot.equalizer?.currentID = 9
        let scene = snapshot.capturedScene(id: Self.sampleID, name: "Custom")
        XCTAssertEqual(scene.equalizerPresetID, 9)
        XCTAssertNil(scene.equalizerPresetName)
        XCTAssertTrue(scene.summary.contains("Equalizer"), scene.summary)
    }

    // MARK: Applying

    func testPlanFitsTheSceneToTheHeadset() {
        let snapshot = Self.snapshotWithExtras
        var scene = SoundScene(name: "x", soundMode: .noiseCancelling, ambientLevel: 4, equalizerPresetID: 0, dsee: true)
        scene.extras["oppo.bass"] = .number(9)
        scene.extras["oppo.spatial"] = .text("concert")
        let plan = snapshot.plan(for: scene)
        XCTAssertEqual(plan.noiseControl, .noiseCancelling)
        XCTAssertEqual(plan.equalizerPresetID, 0)
        XCTAssertEqual(plan.extras.map(\.id), ["oppo.bass"])
        XCTAssertEqual(plan.extras.first?.value, .level(5, range: 0...5), "clamped")
        XCTAssertEqual(plan.missing, ["Spatial Audio", "Ambient level", "DSEE"])
        XCTAssertEqual(snapshot.unavailableSummary(of: scene), "Spatial Audio, Ambient level, DSEE")
        XCTAssertTrue(snapshot.canApply(scene))

        // A level the headset lacks isn't guessed; a mode without one picks the first.
        let lightOnly = SoundScene(name: "light")
        var light = lightOnly
        light.noiseControl = HeadsetNoiseSelection(.noiseCancelling, level: .light)
        XCTAssertNil(snapshot.plan(for: light).noiseControl)
        XCTAssertFalse(snapshot.canApply(light))
        var adaptive = lightOnly
        adaptive.noiseControl = .adaptive
        XCTAssertEqual(snapshot.unavailableSummary(of: adaptive), "Adaptive")
    }

    func testIsActive() {
        let snapshot = Self.snapshotWithExtras
        let scene = snapshot.capturedScene(id: UUID(), name: "now")
        XCTAssertTrue(snapshot.isActive(scene))
        var other = scene
        other.extras["oppo.gameMode"] = .flag(false)
        XCTAssertFalse(snapshot.isActive(other))
        XCTAssertFalse(snapshot.isActive(SoundScene(name: "empty")))
    }

    func testAppliesThroughTheDriver() {
        connectBudsFour()
        let before = buds.sent(0x0404).count
        let scene = SoundScene(name: "Transparent", soundMode: .ambientSound, ambientLevel: 12)
        XCTAssertFalse(session.snapshot.isActive(scene))
        XCTAssertEqual(session.snapshot.unavailableSummary(of: scene), "Ambient level")
        scene.apply(to: session)
        buds.run()
        XCTAssertEqual(buds.sent(0x0404).count, before + 1)
        XCTAssertEqual(session.snapshot.noiseControl?.current, .transparency)
        XCTAssertTrue(session.snapshot.isActive(scene))

        // Nothing it has: nothing sent.
        let sonyOnly = SoundScene(name: "DSEE", dsee: true)
        XCTAssertFalse(session.snapshot.canApply(sonyOnly))
        sonyOnly.apply(to: session)
        buds.run()
        XCTAssertEqual(buds.sent(0x0404).count, before + 1)
    }

    func testCyclingScenesOnOtherBrands() {
        let snapshot = Self.snapshotWithExtras
        let a = SoundScene(name: "A", soundMode: .off)
        let b = SoundScene(name: "B", dsee: true)
        let c = snapshot.capturedScene(id: UUID(), name: "C")
        let library = SceneLibrary(scenes: [a, b, c])
        XCTAssertEqual(library.sceneToCycle(from: snapshot, lastCycled: nil)?.name, "A", "after C, which is active")
        XCTAssertEqual(library.sceneToCycle(from: HeadsetSnapshot(brand: .oppoFamily, deviceName: "x"),
                                            lastCycled: nil)?.name, nil)
    }

    // MARK: Storage

    func testSonyScenesKeepTheirStoredForm() {
        let scene = SoundScene(id: Self.sampleID, name: "Calls", soundMode: .ambientSound, ambientLevel: 5,
                               focusOnVoice: true, equalizerPresetID: 0xA1, equalizerBands: [1, 2, 3, 4, 5],
                               clearBass: -2, dsee: true, speakToChat: false)
        let text = String(decoding: SceneLibrary(scenes: [scene]).jsonData, as: UTF8.self)
        XCTAssertEqual(text, #"[{"ambientLevel":5,"clearBass":-2,"dsee":true,"equalizerBands":[1,2,3,4,5],"#
                       + #""equalizerPreset":161,"focusOnVoice":true,"id":"0E5A4C59-6D43-4B53-9F0F-4E1C2B7A9D10","#
                       + #""name":"Calls","soundMode":"ambientSound","speakToChat":false}]"#)
        XCTAssertEqual(SceneLibrary(jsonData: Data(text.utf8)).scenes, [scene])
    }

    func testOtherBrandsAddKeysOlderVersionsIgnore() {
        var deep = SoundScene(id: Self.sampleID, name: "Deep", equalizerPresetID: 1)
        deep.noiseControl = HeadsetNoiseSelection(.noiseCancelling, level: .deep)
        deep.extras = ["oppo.gameMode": .flag(true), "oppo.bass": .number(1), "oppo.spatial": .text("film")]
        let text = String(decoding: SceneLibrary(scenes: [deep]).jsonData, as: UTF8.self)
        XCTAssertEqual(text, #"[{"equalizerPreset":1,"extras":{"oppo.bass":1,"oppo.gameMode":true,"oppo.spatial":"film"},"#
                       + #""id":"0E5A4C59-6D43-4B53-9F0F-4E1C2B7A9D10","name":"Deep","noiseLevel":"deep","#
                       + #""soundMode":"noiseCancelling"}]"#,
                       "an older version reads Noise Cancelling and the preset, and skips the rest")
        XCTAssertEqual(SceneLibrary(jsonData: Data(text.utf8)).scenes, [deep])

        var adaptive = SoundScene(id: Self.sampleID, name: "Auto")
        adaptive.noiseControl = .adaptive
        let adaptiveText = String(decoding: SceneLibrary(scenes: [adaptive]).jsonData, as: UTF8.self)
        XCTAssertEqual(adaptiveText,
                       #"[{"id":"0E5A4C59-6D43-4B53-9F0F-4E1C2B7A9D10","name":"Auto","noiseMode":"adaptive"}]"#)
        XCTAssertEqual(SceneLibrary(jsonData: Data(adaptiveText.utf8)).scenes, [adaptive])
    }

    func testUnreadableNewValuesAreSkipped() {
        let json = """
        [{"id": "0E5A4C59-6D43-4B53-9F0F-4E1C2B7A9D10", "name": "Future", "noiseMode": "superQuiet",
          "noiseLevel": "max", "extras": {"a": [1], "b": 1, "c": true, "d": "x", "sony.dsee": 5}},
         {"id": "6A0C8E35-1B7F-4D0A-8C55-2F9E3D4B1A20", "name": "Bad extras", "extras": 7, "soundMode": "off"}]
        """
        let scenes = SceneLibrary(jsonData: Data(json.utf8)).scenes
        XCTAssertEqual(scenes.map(\.name), ["Future", "Bad extras"])
        XCTAssertNil(scenes[0].noiseControl)
        XCTAssertEqual(scenes[0].extras, ["b": .number(1), "c": .flag(true), "d": .text("x")],
                       "Sony's settings come only from their own keys")
        XCTAssertEqual(scenes[1].soundMode, .off)
        XCTAssertTrue(scenes[1].extras.isEmpty)
    }

    func testValueKinds() {
        let decoded = try? JSONDecoder().decode([HeadsetSceneValue].self, from: Data("[true, 1, 0, \"1\", false]".utf8))
        XCTAssertEqual(decoded, [.flag(true), .number(1), .number(0), .text("1"), .flag(false)])
        XCTAssertEqual(HeadsetSceneValue.flag(true).settingValue(fitting: .level(1, range: 0...3)), nil)
        XCTAssertEqual(HeadsetSceneValue.number(-4).settingValue(fitting: .level(1, range: -2...2)),
                       .level(-2, range: -2...2))
        XCTAssertNil(HeadsetSceneValue(.reading("72 dB")))
        XCTAssertNil(HeadsetSceneValue(.action(progress: nil)))
    }
}
