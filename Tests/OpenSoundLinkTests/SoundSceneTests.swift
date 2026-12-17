//
//  SoundSceneTests.swift
//  OpenSoundLinkTests
//
//  Scenes: what a scene saves from the headset, what applying it sends to a
//  given headset, how the list is stored, and applying one through the
//  session against the simulated headset.
//

import XCTest
#if canImport(HeadsetCore)
@testable import HeadsetCore
#else
@testable import OpenSoundLink
#endif

final class SoundSceneTests: XCTestCase {

    private var scheduler: ManualScheduler!
    private var headset: FakeSonyHeadset!
    private var session: SonyDeviceSession!
    private var trace: [String] = []

    override func tearDown() {
        if testRun?.hasSucceeded == false, !trace.isEmpty {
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

    /// A headset that has reported everything a scene can hold.
    private static var fullStatus: SonyDeviceStatus {
        var status = SonyDeviceStatus()
        status.protocolVersion = .v2
        status.isHandshakeComplete = true
        status.soundMode = .ambientSound
        status.ambientLevel = 12
        status.focusOnVoice = true
        status.supportsEqualizer = true
        status.equalizerPreset = .bassBoost
        status.equalizerPresetID = SonyEQPreset.bassBoost.rawValue
        status.equalizer = EqualizerCapability(inquiredType: 0x00, presets: [], bandCount: 5,
                                               hasClearBass: true, stepCenter: 10)
        status.equalizerBands = [1, 2, 3, 4, 5]
        status.clearBass = -2
        status.supportsDSEE = true
        status.dseeEnabled = true
        status.supportsSpeakToChat = true
        status.speakToChatEnabled = false
        return status
    }

    /// `fullStatus` with the Custom 1 preset selected.
    private static var customStatus: SonyDeviceStatus {
        var status = fullStatus
        status.equalizerPreset = .custom1
        status.equalizerPresetID = SonyEQPreset.custom1.rawValue
        return status
    }

    /// Ambient-only earbuds without an equalizer, DSEE or Speak-to-Chat.
    private static var budgetStatus: SonyDeviceStatus {
        var status = SonyDeviceStatus()
        status.soundControl = .ambientOnly
        status.soundMode = .off
        status.supportsEqualizer = false
        status.supportsDSEE = false
        status.supportsSpeakToChat = false
        return status
    }

    private static let sampleID = UUID(uuidString: "0E5A4C59-6D43-4B53-9F0F-4E1C2B7A9D10")!

    // MARK: Capture

    func testCapturesEverythingTheHeadsetReports() {
        let scene = SoundScene(name: "Commute", capturing: Self.fullStatus)
        XCTAssertEqual(scene.name, "Commute")
        XCTAssertEqual(scene.soundMode, .ambientSound)
        XCTAssertEqual(scene.ambientLevel, 12)
        XCTAssertEqual(scene.focusOnVoice, true)
        XCTAssertEqual(scene.equalizerPresetID, SonyEQPreset.bassBoost.rawValue)
        XCTAssertNil(scene.equalizerBands, "a fixed preset needs only its ID")
        XCTAssertNil(scene.clearBass)
        XCTAssertEqual(scene.dsee, true)
        XCTAssertEqual(scene.speakToChat, false)
        XCTAssertEqual(scene.summary, "Ambient 12 · Focus on Voice · Bass Boost · DSEE on · Speak-to-Chat off")
    }

    func testCustomPresetKeepsItsBandLevels() {
        var status = Self.customStatus
        let scene = SoundScene(name: "Custom", capturing: status)
        XCTAssertEqual(scene.equalizerPresetID, 0xA1)
        XCTAssertEqual(scene.equalizerBands, [1, 2, 3, 4, 5])
        XCTAssertEqual(scene.clearBass, -2)
        XCTAssertEqual(scene.summary, "Ambient 12 · Focus on Voice · Custom 1 · DSEE on · Speak-to-Chat off")

        // A preset SonyEQPreset doesn't know, and one only reported by enum.
        status.equalizerPresetID = 0xA3
        XCTAssertEqual(SoundScene(name: "x", capturing: status).equalizerBands, [1, 2, 3, 4, 5])
        status.equalizerPresetID = nil
        status.equalizerPreset = .manual
        XCTAssertEqual(SoundScene(name: "x", capturing: status).equalizerPresetID, 0xA0)

        // No Clear Bass on this headset.
        status.equalizer?.hasClearBass = false
        XCTAssertNil(SoundScene(name: "x", capturing: status).clearBass)
        XCTAssertEqual(SoundScene(name: "x", capturing: status).equalizerBands, [1, 2, 3, 4, 5])

        // Levels that don't match the bands, or no band description: preset only.
        status.equalizerBands = [1, 2, 3]
        XCTAssertNil(SoundScene(name: "x", capturing: status).equalizerBands)
        XCTAssertEqual(SoundScene(name: "x", capturing: status).equalizerPresetID, 0xA0)
        status.equalizerBands = [1, 2, 3, 4, 5]
        status.equalizer = nil
        XCTAssertNil(SoundScene(name: "x", capturing: status).equalizerBands)
    }

    func testSkipsWhatTheHeadsetHasNotReported() {
        // Connected, but DSEE, Speak-to-Chat and the equalizer haven't answered.
        var status = SonyDeviceStatus()
        status.soundMode = .noiseCancelling
        status.ambientLevel = 7
        status.focusOnVoice = true
        let scene = SoundScene(name: "Quiet", capturing: status)
        XCTAssertEqual(scene.soundMode, .noiseCancelling)
        XCTAssertNil(scene.ambientLevel, "the level only matters in Ambient Sound")
        XCTAssertNil(scene.focusOnVoice)
        XCTAssertNil(scene.equalizerPresetID)
        XCTAssertNil(scene.dsee)
        XCTAssertNil(scene.speakToChat)
        XCTAssertEqual(scene.summary, "Noise Cancelling")
        XCTAssertTrue(SoundScene.canCapture(status))

        status.soundMode = .off
        XCTAssertEqual(SoundScene(name: "x", capturing: status).summary, "Sound Mode Off")

        // A headset without sound control or anything else has nothing to save.
        var bare = Self.budgetStatus
        bare.soundControl = .none
        XCTAssertTrue(SoundScene(name: "x", capturing: bare).isEmpty)
        XCTAssertFalse(SoundScene.canCapture(bare))
    }

    func testUpdateKeepsWhatTheHeadsetDoesNotReport() {
        var scene = SoundScene(name: "Desk", capturing: Self.customStatus)

        // Budget earbuds: only the sound mode.
        XCTAssertTrue(scene.capture(Self.budgetStatus))
        XCTAssertEqual(scene.soundMode, .off)
        XCTAssertNil(scene.ambientLevel, "replaced together with the sound mode")
        XCTAssertNil(scene.focusOnVoice)
        XCTAssertEqual(scene.equalizerPresetID, 0xA1, "kept: these earbuds have no equalizer")
        XCTAssertEqual(scene.equalizerBands, [1, 2, 3, 4, 5])
        XCTAssertEqual(scene.dsee, true)
        XCTAssertEqual(scene.speakToChat, false)

        // A fixed preset replaces the custom one and its levels.
        XCTAssertTrue(scene.capture(Self.fullStatus))
        XCTAssertEqual(scene.equalizerPresetID, SonyEQPreset.bassBoost.rawValue)
        XCTAssertNil(scene.equalizerBands)
        XCTAssertNil(scene.clearBass)
        XCTAssertEqual(scene.ambientLevel, 12)

        // Nothing to take: nothing changes.
        var bare = Self.budgetStatus
        bare.soundControl = .none
        let before = scene
        XCTAssertFalse(scene.capture(bare))
        XCTAssertEqual(scene, before)
    }

    // MARK: What applying sends

    func testApplyingSendsOnlyWhatTheHeadsetHas() {
        let full = SoundScene(name: "All", capturing: Self.customStatus)
        XCTAssertEqual(full.settingsToApply(for: Self.fullStatus), full.settings)
        XCTAssertEqual(full.settings.count, 7)
        XCTAssertNil(full.unavailableSummary(for: Self.fullStatus))

        let flight = SoundScene(name: "Flight", soundMode: .noiseCancelling, equalizerPresetID: 0x16, dsee: true)
        XCTAssertEqual(flight.settingsToApply(for: Self.budgetStatus), [])
        XCTAssertEqual(flight.unavailableSummary(for: Self.budgetStatus), "Noise Cancelling, Equalizer, DSEE")
        XCTAssertFalse(flight.isActive(on: Self.budgetStatus))

        let street = SoundScene(name: "Street", soundMode: .ambientSound, ambientLevel: 25, focusOnVoice: true,
                                dsee: true)
        XCTAssertEqual(street.settingsToApply(for: Self.budgetStatus),
                       [.soundMode(.ambientSound), .ambientLevel(20), .focusOnVoice(true)])
        XCTAssertEqual(street.unavailableSummary(for: Self.budgetStatus), "DSEE")

        // Without sound control the level and Focus on Voice aren't listed separately.
        var bare = Self.budgetStatus
        bare.soundControl = .none
        XCTAssertEqual(street.unavailableSummary(for: bare), "Ambient Sound, DSEE")

        // Features the headset hasn't confirmed yet are sent anyway.
        XCTAssertEqual(flight.settingsToApply(for: SonyDeviceStatus()),
                       [.soundMode(.noiseCancelling), .equalizerPreset(0x16), .dsee(true)])
    }

    func testBandLevelsAreFittedToTheHeadset() {
        let scene = SoundScene(name: "EQ", equalizerPresetID: 0xA0, equalizerBands: [12, -3, 0, 4, -11], clearBass: 5)
        var status = SonyDeviceStatus()
        status.supportsEqualizer = true

        // Bands not described yet: the preset only.
        XCTAssertEqual(scene.settingsToApply(for: status), [.equalizerPreset(0xA0)])
        XCTAssertEqual(scene.unavailableSummary(for: status), "Custom EQ levels")

        status.equalizer = EqualizerCapability(inquiredType: 0x00, presets: [], bandCount: 5,
                                               hasClearBass: false, stepCenter: 10)
        XCTAssertEqual(scene.settingsToApply(for: status),
                       [.equalizerPreset(0xA0), .equalizerBands([10, -3, 0, 4, -10], clearBass: nil)])

        status.equalizer?.hasClearBass = true
        XCTAssertEqual(scene.settingsToApply(for: status).last, .equalizerBands([10, -3, 0, 4, -10], clearBass: 5))
        let flat = SoundScene(name: "Flat", equalizerPresetID: 0xA0, equalizerBands: [0, 0, 0, 0, 0])
        XCTAssertEqual(flat.settingsToApply(for: status).last, .equalizerBands([0, 0, 0, 0, 0], clearBass: 0))

        // A 10-band headset can't take 5 levels.
        status.equalizer?.bandCount = 10
        XCTAssertEqual(scene.settingsToApply(for: status), [.equalizerPreset(0xA0)])
    }

    func testIsActiveWhenTheHeadsetAlreadyMatches() {
        let status = Self.customStatus
        let scene = SoundScene(name: "Now", capturing: status)
        XCTAssertTrue(scene.isActive(on: status))

        var changed = status
        changed.ambientLevel = 13
        XCTAssertFalse(scene.isActive(on: changed))
        changed = status
        changed.clearBass = 0
        XCTAssertFalse(scene.isActive(on: changed))

        // Not reported yet: not shown as current on a guess.
        var unknown = status
        unknown.supportsDSEE = nil
        XCTAssertFalse(scene.isActive(on: unknown))

        // A setting the headset lacks doesn't count against it.
        var noDSEE = status
        noDSEE.supportsDSEE = false
        noDSEE.dseeEnabled = false
        XCTAssertTrue(scene.isActive(on: noDSEE))

        XCTAssertFalse(SoundScene(name: "Empty").isActive(on: status))
    }

    func testSummary() {
        XCTAssertEqual(SoundScene(name: "a").summary, "No settings")
        XCTAssertEqual(SoundScene(name: "b", soundMode: .noiseCancelling, equalizerPresetID: 0x00).summary,
                       "Noise Cancelling · EQ Off")
        XCTAssertEqual(SoundScene(name: "c", soundMode: .off, equalizerPresetID: 0xA3, speakToChat: true).summary,
                       "Sound Mode Off · Custom 3 · Speak-to-Chat on")
        XCTAssertEqual(SoundScene(name: "d", soundMode: .ambientSound, dsee: false).summary, "Ambient Sound · DSEE off")
    }

    func testSonySummariesKeepSonyPresetNames() {
        let scene = SoundScene(name: "Commute", capturing: Self.fullStatus)
        XCTAssertNil(scene.equalizerPresetName, "a Sony scene saves no preset name")
        XCTAssertFalse(scene.isFromOtherBrand)
        let expected = "Ambient 12 · Focus on Voice · Bass Boost · DSEE on · Speak-to-Chat off"
        XCTAssertEqual(scene.summary(on: Self.fullStatus), expected)
        XCTAssertEqual(scene.summary(on: nil), expected)

        // Shown while another brand is connected, whose preset 0x10 is something else.
        var other = HeadsetSnapshot(brand: .oppoFamily, deviceName: "Buds")
        other.equalizer = HeadsetEqualizerState(presets: [HeadsetEqualizerPreset(id: SonyEQPreset.bassBoost.rawValue,
                                                                                 name: "Bold")], currentID: nil)
        XCTAssertEqual(scene.summary(on: other), expected, "Sony's settings mark it as a Sony scene")
        XCTAssertEqual(SoundScene(name: "b", soundMode: .noiseCancelling, equalizerPresetID: 0x00).summary(on: Self.fullStatus),
                       "Noise Cancelling · EQ Off")
    }

    func testSonyStoredFormHasNoPresetName() {
        let scene = SoundScene(id: Self.sampleID, name: "Commute", capturing: Self.fullStatus)
        let text = String(decoding: SceneLibrary(scenes: [scene]).jsonData, as: UTF8.self)
        XCTAssertEqual(text, #"[{"ambientLevel":12,"dsee":true,"equalizerPreset":22,"focusOnVoice":true,"#
                       + #""id":"0E5A4C59-6D43-4B53-9F0F-4E1C2B7A9D10","name":"Commute","soundMode":"ambientSound","#
                       + #""speakToChat":false}]"#)
        XCTAssertFalse(text.contains("equalizerPresetName"))
        XCTAssertEqual(SceneLibrary(jsonData: Data(text.utf8)).scenes, [scene])

        // Updating an OPPO scene from a Sony headset drops the OPPO name with its preset.
        var mixed = SoundScene(id: Self.sampleID, name: "Mixed", equalizerPresetID: 3)
        mixed.equalizerPresetName = "Bass"
        XCTAssertTrue(mixed.capture(Self.fullStatus))
        XCTAssertEqual(mixed.equalizerPresetID, SonyEQPreset.bassBoost.rawValue)
        XCTAssertNil(mixed.equalizerPresetName)
        XCTAssertTrue(mixed.summary.contains("Bass Boost"), mixed.summary)
    }

    // MARK: Storage

    func testJSONRoundTrip() {
        let library = SceneLibrary(scenes: [SoundScene(name: "Full", capturing: Self.customStatus),
                                            SoundScene(name: "Bare", soundMode: .off)])
        let decoded = SceneLibrary(jsonData: library.jsonData)
        XCTAssertEqual(decoded, library)
        XCTAssertEqual(decoded.scenes.map(\.name), ["Full", "Bare"])

        // The stored form: only the settings a scene holds.
        let scene = SoundScene(id: Self.sampleID, name: "Off", soundMode: .off, equalizerPresetID: 0x16)
        XCTAssertEqual(String(decoding: SceneLibrary(scenes: [scene]).jsonData, as: UTF8.self),
                       #"[{"equalizerPreset":22,"id":"0E5A4C59-6D43-4B53-9F0F-4E1C2B7A9D10","name":"Off","soundMode":"off"}]"#)
    }

    func testReadsStoredJSON() {
        let json = """
        [{"id": "0E5A4C59-6D43-4B53-9F0F-4E1C2B7A9D10", "name": "Focus", "soundMode": "ambientSound",
          "ambientLevel": 5, "focusOnVoice": false, "equalizerPreset": 161, "equalizerBands": [1, 2, 3, 4, 5],
          "clearBass": -2, "dsee": true, "speakToChat": false}]
        """
        XCTAssertEqual(SceneLibrary(jsonData: Data(json.utf8)).scenes, [
            SoundScene(id: Self.sampleID, name: "Focus", soundMode: .ambientSound, ambientLevel: 5,
                       focusOnVoice: false, equalizerPresetID: 0xA1, equalizerBands: [1, 2, 3, 4, 5],
                       clearBass: -2, dsee: true, speakToChat: false)
        ])
    }

    func testUnreadableEntriesAndValuesAreSkipped() {
        let json = """
        [
          {"id": "0E5A4C59-6D43-4B53-9F0F-4E1C2B7A9D10", "name": "Future", "soundMode": "adaptive",
           "ambientLevel": 40, "dsee": "yes", "equalizerPreset": 300, "speakToChat": true},
          {"name": "No ID"},
          {"id": "0E5A4C59-6D43-4B53-9F0F-4E1C2B7A9D10", "name": "Same ID"},
          42,
          {"id": "6A0C8E35-1B7F-4D0A-8C55-2F9E3D4B1A20", "name": "  Two\\nlines  "}
        ]
        """
        let scenes = SceneLibrary(jsonData: Data(json.utf8)).scenes
        XCTAssertEqual(scenes.map(\.name), ["Future", "Two lines"])
        XCTAssertNil(scenes[0].soundMode)
        XCTAssertEqual(scenes[0].ambientLevel, 20)
        XCTAssertNil(scenes[0].dsee)
        XCTAssertNil(scenes[0].equalizerPresetID)
        XCTAssertEqual(scenes[0].speakToChat, true)

        XCTAssertTrue(SceneLibrary(jsonData: Data("not json".utf8)).scenes.isEmpty)
        XCTAssertTrue(SceneLibrary(jsonData: Data(#"{"id": "x"}"#.utf8)).scenes.isEmpty)
    }

    func testLibraryEditing() throws {
        var library = SceneLibrary()
        XCTAssertEqual(library.suggestedName, "Scene 1")

        let first = library.add(named: "  Scene 1 ", capturing: Self.fullStatus)
        XCTAssertEqual(first?.name, "Scene 1")
        XCTAssertEqual(library.suggestedName, "Scene 2")
        XCTAssertNil(library.add(named: "   ", capturing: Self.fullStatus), "blank name")
        var bare = Self.budgetStatus
        bare.soundControl = .none
        XCTAssertNil(library.add(named: "Nothing", capturing: bare), "nothing to save")
        let long = library.add(named: String(repeating: "x", count: 40), capturing: Self.fullStatus)
        XCTAssertEqual(long?.name.count, SoundScene.maxNameLength)
        XCTAssertEqual(library.scenes.count, 2)

        let id = try XCTUnwrap(first?.id)
        XCTAssertTrue(library.rename(id, to: "Work"))
        XCTAssertFalse(library.rename(id, to: " "))
        XCTAssertFalse(library.rename(UUID(), to: "Gone"))
        XCTAssertEqual(library.scene(withID: id)?.name, "Work")
        XCTAssertEqual(library.suggestedName, "Scene 1")

        var quieter = Self.fullStatus
        quieter.ambientLevel = 5
        XCTAssertTrue(library.update(id, capturing: quieter))
        XCTAssertEqual(library.scene(withID: id)?.ambientLevel, 5)
        XCTAssertFalse(library.update(UUID(), capturing: quieter))

        library.remove(id)
        XCTAssertNil(library.scene(withID: id))
        XCTAssertEqual(library.scenes.map(\.name), [String(repeating: "x", count: 32)])
    }

    func testStoredInUserDefaults() throws {
        let suite = "SoundSceneTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(SceneLibrary.load(from: defaults), SceneLibrary())

        var library = SceneLibrary()
        library.add(named: "Commute", capturing: Self.fullStatus)
        library.add(named: "Desk", capturing: Self.customStatus)
        library.save(to: defaults)
        XCTAssertNotNil(defaults.string(forKey: SceneLibrary.defaultsKey), "stored as readable JSON text")
        XCTAssertEqual(SceneLibrary.load(from: defaults), library)

        // Stored as data reads too.
        defaults.set(library.jsonData, forKey: SceneLibrary.defaultsKey)
        XCTAssertEqual(SceneLibrary.load(from: defaults), library)

        // No scenes, no key.
        SceneLibrary().save(to: defaults)
        XCTAssertNil(defaults.object(forKey: SceneLibrary.defaultsKey))
    }

    // MARK: Applying through the session

    func testApplyingSendsEachSettingOnce() {
        var model = FakeSonyHeadset.Model(version: .v2, isEarbuds: false, ancLayout: .v2(subcode: 0x17, hasWindByte: false))
        model.hasEqualizerBands = true
        connect(model: model)
        XCTAssertEqual(session.status.supportsDSEE, true)
        XCTAssertEqual(session.status.supportsSpeakToChat, true)
        let before = headset.commands.count

        let scene = SoundScene(name: "Street", soundMode: .ambientSound, ambientLevel: 12, focusOnVoice: true,
                               equalizerPresetID: 0xA1, equalizerBands: [2, -3, 0, 4, 10], clearBass: 5,
                               dsee: true, speakToChat: true)
        XCTAssertFalse(scene.isActive(on: session.status))
        session.apply(scene)
        headset.run()

        let sent = Array(headset.commands.dropFirst(before))
        XCTAssertEqual(sent.map { $0[0] }, [0x68, 0x58, 0x58, 0xE8, 0xF8], "one ANC command, then preset and levels")
        XCTAssertEqual(sent.first, [0x68, 0x17, 0x01, 0x01, 0x01, 0x01, 12])
        XCTAssertEqual(headset.soundMode, .ambientSound)
        XCTAssertEqual(headset.ambientLevel, 12)
        XCTAssertTrue(headset.focusOnVoice)
        XCTAssertEqual(headset.eqPreset, 0xA1)
        XCTAssertEqual(headset.eqSteps, [15, 12, 7, 10, 14, 20])
        XCTAssertTrue(headset.dsee)
        XCTAssertTrue(headset.speakToChat)
        XCTAssertEqual(headset.rejectedANCSets, [])
        XCTAssertTrue(scene.isActive(on: session.status))

        // Applying it again sends it again (the headset may have changed it).
        session.apply(scene)
        headset.run()
        XCTAssertEqual(headset.commands.count, before + 10)
    }

    func testSceneWaitsForTheChannelToReopen() {
        var model = FakeSonyHeadset.Model(version: .v1, isEarbuds: false, ancLayout: .v1(windNoiseVariant: false))
        model.hasEqualizerBands = true
        connect(name: "WH-1000XM4", model: model)
        XCTAssertEqual(session.status.equalizer?.bandCount, 5)
        headset.closeChannel()

        let scene = SoundScene(name: "Custom", soundMode: .ambientSound, ambientLevel: 7,
                               equalizerPresetID: 0xA0, equalizerBands: [1, 1, 1, 1, 1], clearBass: -1, dsee: true)
        session.apply(scene)
        XCTAssertEqual(session.status.soundMode, .ambientSound, "shown at once")
        XCTAssertEqual(session.status.equalizerPresetID, 0xA0)
        headset.run()

        XCTAssertEqual(headset.openCount, 2)
        XCTAssertEqual(headset.soundMode, .ambientSound)
        XCTAssertEqual(headset.ambientLevel, 7)
        XCTAssertEqual(headset.eqPreset, 0xA0, "v1 needs the preset selected before its levels")
        XCTAssertEqual(headset.eqSteps, [9, 11, 11, 11, 11, 11])
        XCTAssertTrue(headset.dsee)
        XCTAssertTrue(scene.isActive(on: session.status))
    }

    func testAmbientOnlyEarbudsGetOnlyTheirSettings() {
        let wfC510 = FakeSonyHeadset.Model(version: .v2, isEarbuds: true, ancLayout: .v2AmbientOnly(subcode: 0x22),
                                           dualBatteryCode: 0x01, answersFeatureQueries: false)
        connect(name: "WF-C510", model: wfC510) { $0.soundMode = .off }
        XCTAssertEqual(session.status.supportsDSEE, false)
        let before = headset.commands.count

        let flight = SoundScene(name: "Flight", soundMode: .noiseCancelling, equalizerPresetID: 0x16, dsee: true)
        session.apply(flight)
        headset.run()
        XCTAssertEqual(headset.commands.count, before, "sent a setting these earbuds lack")
        XCTAssertEqual(session.status.soundMode, .off)

        let street = SoundScene(name: "Street", soundMode: .ambientSound, ambientLevel: 12, focusOnVoice: true,
                                dsee: true)
        session.apply(street)
        headset.run()
        XCTAssertEqual(Array(headset.commands.dropFirst(before)), [[0x68, 0x22, 0x01, 0x01, 0x01, 12]])
        XCTAssertEqual(headset.soundMode, .ambientSound)
        XCTAssertTrue(street.isActive(on: session.status))
    }
}
