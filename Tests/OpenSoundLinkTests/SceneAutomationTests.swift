//
//  SceneAutomationTests.swift
//  OpenSoundLinkTests
//
//  Scene rules (storage, matching, schedules, the engine's decisions), the
//  scene-cycling shortcut and the URL scheme.
//

import XCTest
#if canImport(HeadsetCore)
@testable import HeadsetCore
#else
@testable import OpenSoundLink
#endif

final class SceneAutomationTests: XCTestCase {

    // MARK: Fixtures

    private let calls = SoundScene(name: "Calls", soundMode: .ambientSound, ambientLevel: 15, focusOnVoice: true)
    private let focus = SoundScene(name: "Focus", soundMode: .noiseCancelling)
    private let relax = SoundScene(name: "Relax", soundMode: .off)
    private var scenes: [SoundScene] { [calls, focus, relax] }

    private static let zoom = "us.zoom.xos"
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.firstWeekday = 2
        return calendar
    }()

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day,
                                           hour: hour, minute: minute, second: second))!
    }

    /// A v2 headset with noise cancelling, in Noise Cancelling.
    private func status(_ mode: SoundMode = .noiseCancelling, level: Int = 20) -> SonyDeviceStatus {
        var status = SonyDeviceStatus()
        status.protocolVersion = .v2
        status.isHandshakeComplete = true
        status.soundMode = mode
        status.ambientLevel = level
        status.supportsDSEE = false
        status.supportsSpeakToChat = false
        status.supportsEqualizer = false
        return status
    }

    private func appRule(_ scene: SoundScene, bundleID: String = zoom, name: String = "Zoom",
                         onLeave: AppLeaveAction = .restorePrevious) -> SceneRule {
        SceneRule(sceneID: scene.id, trigger: .appActivates(AppTrigger(bundleID: bundleID, appName: name,
                                                                         onLeave: onLeave)))
    }

    // MARK: Headset match

    func testAddressesMatchWhateverTheSeparators() {
        let match = HeadsetMatch(address: "AC-80-0A-12-34-56", name: "WH-1000XM5")
        XCTAssertTrue(match.matches(address: "ac:80:0a:12:34:56", name: "Other name"))
        XCTAssertFalse(match.matches(address: "ac:80:0a:12:34:57", name: "WH-1000XM5"))
        XCTAssertNil(HeadsetMatch.normalizedAddress("not an address"))
        XCTAssertNil(HeadsetMatch.normalizedAddress("ac80"))
    }

    func testNameMatchesWhenThereIsNoAddress() {
        let match = HeadsetMatch(address: nil, name: "wh-1000xm5")
        XCTAssertTrue(match.matches(address: "ac-80-0a-12-34-56", name: "WH-1000XM5"))
        XCTAssertFalse(match.matches(address: "ac-80-0a-12-34-56", name: "WF-1000XM5"))
        XCTAssertTrue(HeadsetMatch.any.matches(address: "", name: "Anything"))
        XCTAssertTrue(HeadsetMatch(address: "", name: "").isAny)
    }

    // MARK: Storage

    func testRulesRoundTripThroughJSON() {
        let list = SceneRuleList(rules: [
            SceneRule(sceneID: focus.id, trigger: .headsetConnects(.any)),
            SceneRule(sceneID: focus.id, isEnabled: false,
                      trigger: .headsetConnects(HeadsetMatch(address: "ac-80-0a-12-34-56", name: "XM5"))),
            appRule(calls),
            appRule(calls, onLeave: .keepSettings),
            appRule(calls, onLeave: .applyScene(relax.id)),
            SceneRule(sceneID: relax.id, trigger: .schedule(ScheduleTime(hour: 18, minute: 30, weekdays: [2, 6]))),
        ])
        XCTAssertEqual(SceneRuleList(jsonData: list.jsonData), list)
    }

    func testUnreadableRulesAreSkipped() {
        let good = SceneRule(sceneID: focus.id, trigger: .headsetConnects(.any))
        let json = """
        [\(String(decoding: SceneRuleList(rules: [good]).jsonData.dropFirst().dropLast(), as: UTF8.self)),
         {"id": "\(UUID().uuidString)", "scene": "\(UUID().uuidString)", "trigger": "bluetoothRadioOn"},
         {"id": "\(UUID().uuidString)", "scene": "\(UUID().uuidString)", "trigger": "appActivates", "bundleID": ""},
         {"id": "nope"}, 42]
        """
        XCTAssertEqual(SceneRuleList(jsonData: Data(json.utf8)).rules, [good])
        XCTAssertEqual(SceneRuleList(jsonData: Data("{}".utf8)).rules, [])
    }

    func testListSavesToUserDefaults() {
        let defaults = UserDefaults(suiteName: "SceneAutomationTests-\(UUID().uuidString)")!
        var list = SceneRuleList()
        let rule = appRule(calls)
        list.save(rule)
        list.save(rule)    // same ID: replaced, not added
        list.setEnabled(rule.id, false)
        list.save(to: defaults)
        XCTAssertNotNil(defaults.string(forKey: SceneRuleList.defaultsKey))
        let loaded = SceneRuleList.load(from: defaults)
        XCTAssertEqual(loaded.rules.count, 1)
        XCTAssertEqual(loaded.rules.first?.isEnabled, false)
        list.remove(rule.id)
        list.save(to: defaults)
        XCTAssertNil(defaults.object(forKey: SceneRuleList.defaultsKey))
    }

    // MARK: Schedule arithmetic

    func testScheduleOccurrences() {
        let weekdays = ScheduleTime(hour: 9, minute: 0, weekdays: ScheduleTime.workdays)
        // Saturday 19 June 2027, 10:00: the last run was Friday 9:00, the next is Monday 9:00.
        let saturday = date(2027, 6, 19, 10, 0)
        XCTAssertEqual(weekdays.lastOccurrence(atOrBefore: saturday, calendar: calendar), date(2027, 6, 18, 9, 0))
        XCTAssertEqual(weekdays.nextOccurrence(after: saturday, calendar: calendar), date(2027, 6, 21, 9, 0))
        let everyDay = ScheduleTime(hour: 9, minute: 0)
        XCTAssertEqual(everyDay.lastOccurrence(atOrBefore: date(2027, 6, 19, 9, 0), calendar: calendar),
                       date(2027, 6, 19, 9, 0))
        XCTAssertEqual(everyDay.nextOccurrence(after: date(2027, 6, 19, 9, 0), calendar: calendar),
                       date(2027, 6, 20, 9, 0))
        XCTAssertEqual(ScheduleTime(hour: 30, minute: -5).hour, 23)
        XCTAssertEqual(ScheduleTime(hour: 30, minute: -5).minute, 0)
    }

    func testWeekdaySummary() {
        XCTAssertEqual(ScheduleTime(hour: 9, minute: 0).weekdaySummary(calendar: calendar), "Every day")
        XCTAssertEqual(ScheduleTime(hour: 9, minute: 0, weekdays: ScheduleTime.workdays)
            .weekdaySummary(calendar: calendar), "Weekdays")
        XCTAssertEqual(ScheduleTime(hour: 9, minute: 0, weekdays: [1, 7]).weekdaySummary(calendar: calendar),
                       "Weekends")
        // Monday first in this calendar.
        XCTAssertEqual(ScheduleTime(hour: 9, minute: 0, weekdays: [1, 2, 4]).weekdaySummary(calendar: calendar),
                       "Mon, Wed, Sun")
        XCTAssertEqual(ScheduleTime.orderedWeekdays(calendar: calendar), [2, 3, 4, 5, 6, 7, 1])
    }

    // MARK: Engine: headset connects

    func testSpecificHeadsetRuleWinsOverAny() {
        var engine = SceneAutomationEngine(rules: [
            SceneRule(sceneID: relax.id, trigger: .headsetConnects(.any)),
            SceneRule(sceneID: focus.id, trigger: .headsetConnects(HeadsetMatch(address: "ac-80-0a-12-34-56",
                                                                                 name: "XM5"))),
        ])
        XCTAssertEqual(engine.headsetReady(address: "AC:80:0A:12:34:56", name: "XM5", status: status(),
                                           scenes: scenes, frontmostApp: nil, now: t0), [focus])
        XCTAssertEqual(engine.headsetReady(address: "11:22:33:44:55:66", name: "XM4", status: status(),
                                           scenes: scenes, frontmostApp: nil, now: t0), [relax])
    }

    func testDisabledRulesAndDeletedScenesDoNothing() {
        var engine = SceneAutomationEngine(rules: [
            SceneRule(sceneID: focus.id, isEnabled: false, trigger: .headsetConnects(.any)),
            SceneRule(sceneID: UUID(), trigger: .headsetConnects(.any)),
        ])
        XCTAssertEqual(engine.headsetReady(address: "", name: "XM5", status: status(), scenes: scenes,
                                           frontmostApp: nil, now: t0), [])
    }

    func testConnectingWhileAnAppWithARuleIsInFront() {
        var engine = SceneAutomationEngine(rules: [
            SceneRule(sceneID: focus.id, trigger: .headsetConnects(.any)),
            appRule(calls),
        ])
        XCTAssertEqual(engine.frontmostAppChanged(to: Self.zoom, status: nil, scenes: scenes, now: t0), [])
        XCTAssertEqual(engine.headsetReady(address: "", name: "XM5", status: status(.off), scenes: scenes,
                                           frontmostApp: Self.zoom, now: t0), [focus, calls])
        // Leaving Zoom goes back to the connect rule's scene.
        XCTAssertEqual(engine.frontmostAppChanged(to: "com.apple.finder", status: status(.ambientSound),
                                                  scenes: scenes, now: t0 + 60), [focus])
    }

    // MARK: Engine: apps

    func testAppRuleRestoresThePreviousSettings() {
        var engine = SceneAutomationEngine(rules: [appRule(calls)])
        let before = status(.noiseCancelling)
        XCTAssertEqual(engine.frontmostAppChanged(to: Self.zoom, status: before, scenes: scenes, now: t0), [calls])
        let restore = engine.frontmostAppChanged(to: "com.apple.Safari", status: status(.ambientSound, level: 15),
                                                 scenes: scenes, now: t0 + 60)
        XCTAssertEqual(restore.count, 1)
        XCTAssertEqual(restore.first?.soundMode, .noiseCancelling)
        XCTAssertEqual(restore.first?.name, "Before Zoom")
        // Nothing pending any more.
        XCTAssertEqual(engine.frontmostAppChanged(to: "com.apple.finder", status: before, scenes: scenes,
                                                  now: t0 + 90), [])
    }

    func testAppRuleLeaveOptions() {
        var keep = SceneAutomationEngine(rules: [appRule(calls, onLeave: .keepSettings)])
        XCTAssertEqual(keep.frontmostAppChanged(to: Self.zoom, status: status(), scenes: scenes, now: t0), [calls])
        XCTAssertEqual(keep.frontmostAppChanged(to: "x", status: status(), scenes: scenes, now: t0 + 5), [])

        var other = SceneAutomationEngine(rules: [appRule(calls, onLeave: .applyScene(relax.id))])
        XCTAssertEqual(other.frontmostAppChanged(to: Self.zoom, status: status(), scenes: scenes, now: t0), [calls])
        XCTAssertEqual(other.frontmostAppChanged(to: "x", status: status(), scenes: scenes, now: t0 + 5), [relax])
    }

    func testSwitchingBetweenTwoAppsWithRulesRestoresTheOriginalSettings() {
        var engine = SceneAutomationEngine(rules: [appRule(calls), appRule(relax, bundleID: "com.microsoft.teams2",
                                                                          name: "Teams")])
        XCTAssertEqual(engine.frontmostAppChanged(to: Self.zoom, status: status(.noiseCancelling), scenes: scenes,
                                                  now: t0), [calls])
        XCTAssertEqual(engine.frontmostAppChanged(to: "com.microsoft.teams2", status: status(.ambientSound),
                                                  scenes: scenes, now: t0 + 1), [relax])
        let restore = engine.frontmostAppChanged(to: "com.apple.finder", status: status(.off), scenes: scenes,
                                                 now: t0 + 2)
        XCTAssertEqual(restore.first?.soundMode, .noiseCancelling)
    }

    func testTheSameAppComingBackDoesNotReapply() {
        var engine = SceneAutomationEngine(rules: [appRule(calls)])
        XCTAssertEqual(engine.frontmostAppChanged(to: Self.zoom, status: status(), scenes: scenes, now: t0), [calls])
        XCTAssertEqual(engine.frontmostAppChanged(to: Self.zoom.uppercased(), status: status(), scenes: scenes,
                                                  now: t0 + 1), [])
    }

    func testAppRuleWithoutAHeadsetAppliesNothing() {
        var engine = SceneAutomationEngine(rules: [appRule(calls)])
        XCTAssertEqual(engine.frontmostAppChanged(to: Self.zoom, status: nil, scenes: scenes, now: t0), [])
        XCTAssertEqual(engine.activeAppRuleID, engine.rules[0].id)
        XCTAssertEqual(engine.frontmostAppChanged(to: "x", status: status(), scenes: scenes, now: t0 + 1), [])
    }

    // MARK: Engine: manual changes

    func testManualChangeAfterAnAppRuleWins() {
        var engine = SceneAutomationEngine(rules: [appRule(calls)])
        XCTAssertEqual(engine.frontmostAppChanged(to: Self.zoom, status: status(), scenes: scenes, now: t0), [calls])
        // The headset confirms the scene, then the user turns noise cancelling back on.
        engine.statusChanged(status(.ambientSound, level: 15).with(focusOnVoice: true), now: t0 + 1)
        engine.statusChanged(status(.noiseCancelling), now: t0 + 10)
        XCTAssertNil(engine.pendingLeave)
        XCTAssertEqual(engine.frontmostAppChanged(to: "x", status: status(), scenes: scenes, now: t0 + 20), [])
        // The next trigger fires as usual.
        XCTAssertEqual(engine.frontmostAppChanged(to: Self.zoom, status: status(), scenes: scenes, now: t0 + 30),
                       [calls])
    }

    func testHeadsetCatchingUpIsNotAManualChange() {
        var engine = SceneAutomationEngine(rules: [appRule(calls)])
        _ = engine.frontmostAppChanged(to: Self.zoom, status: status(), scenes: scenes, now: t0)
        // Old values still coming in before the headset confirms: not a manual change.
        engine.statusChanged(status(.noiseCancelling), now: t0 + 0.2)
        engine.statusChanged(status(.ambientSound, level: 15).with(focusOnVoice: true), now: t0 + 0.5)
        // A reply with an intermediate value right after: still settling.
        engine.statusChanged(status(.ambientSound, level: 14).with(focusOnVoice: true), now: t0 + 1)
        XCTAssertNotNil(engine.pendingLeave)
        XCTAssertEqual(engine.frontmostAppChanged(to: "x", status: status(), scenes: scenes, now: t0 + 20).count, 1)
    }

    func testAnotherRuleFiringCancelsTheRestore() {
        var engine = SceneAutomationEngine(rules: [
            appRule(calls),
            SceneRule(sceneID: relax.id, trigger: .schedule(ScheduleTime(hour: 18, minute: 0))),
        ])
        let start = date(2027, 6, 18, 17, 59)
        XCTAssertEqual(engine.frontmostAppChanged(to: Self.zoom, status: status(), scenes: scenes, now: start),
                       [calls])
        XCTAssertEqual(engine.clockAdvanced(from: start, to: start + 90, calendar: calendar, status: status(),
                                            scenes: scenes), [relax])
        XCTAssertEqual(engine.frontmostAppChanged(to: "x", status: status(.off), scenes: scenes, now: start + 120),
                       [])
    }

    func testDisconnectForgetsTheRestore() {
        var engine = SceneAutomationEngine(rules: [appRule(calls)])
        _ = engine.frontmostAppChanged(to: Self.zoom, status: status(), scenes: scenes, now: t0)
        engine.headsetDisconnected()
        XCTAssertEqual(engine.frontmostAppChanged(to: "x", status: status(), scenes: scenes, now: t0 + 1), [])
    }

    // MARK: Engine: schedule

    func testScheduleFiresOnceWhenItsTimeComesRound() {
        var engine = SceneAutomationEngine(rules: [
            SceneRule(sceneID: focus.id, trigger: .schedule(ScheduleTime(hour: 9, minute: 0,
                                                                         weekdays: ScheduleTime.workdays))),
        ])
        let friday = date(2027, 6, 18, 8, 59, 40)
        XCTAssertEqual(engine.clockAdvanced(from: friday, to: friday + 10, calendar: calendar, status: status(),
                                            scenes: scenes), [])
        XCTAssertEqual(engine.clockAdvanced(from: friday + 10, to: friday + 40, calendar: calendar,
                                            status: status(), scenes: scenes), [focus])
        XCTAssertEqual(engine.clockAdvanced(from: friday + 40, to: friday + 70, calendar: calendar,
                                            status: status(), scenes: scenes), [])
        // Not on Saturday.
        let saturday = date(2027, 6, 19, 8, 59, 50)
        XCTAssertEqual(engine.clockAdvanced(from: saturday, to: saturday + 30, calendar: calendar,
                                            status: status(), scenes: scenes), [])
    }

    func testScheduleMissedDuringSleepIsSkippedAfterTheGrace() {
        var engine = SceneAutomationEngine(rules: [
            SceneRule(sceneID: focus.id, trigger: .schedule(ScheduleTime(hour: 9, minute: 0))),
            SceneRule(sceneID: relax.id, trigger: .schedule(ScheduleTime(hour: 9, minute: 5))),
        ])
        let before = date(2027, 6, 18, 8, 0)
        // Woke at 9:08: both came round; the later one wins.
        XCTAssertEqual(engine.clockAdvanced(from: before, to: date(2027, 6, 18, 9, 8), calendar: calendar,
                                            status: status(), scenes: scenes), [relax])
        // Woke at 11:00: too late for either.
        XCTAssertEqual(engine.clockAdvanced(from: before, to: date(2027, 6, 18, 11, 0), calendar: calendar,
                                            status: status(), scenes: scenes), [])
        // No headset: nothing.
        XCTAssertEqual(engine.clockAdvanced(from: before, to: date(2027, 6, 18, 9, 1), calendar: calendar,
                                            status: nil, scenes: scenes), [])
    }

    // MARK: Cycling

    func testCyclingScenes() {
        let library = SceneLibrary(scenes: scenes)
        // In Noise Cancelling = Focus: next is Relax, then wraps to Calls.
        XCTAssertEqual(library.sceneToCycle(from: status(.noiseCancelling), lastCycled: nil), relax)
        XCTAssertEqual(library.sceneToCycle(from: status(.off), lastCycled: nil), calls)
        // Ambient 10 matches no scene: continue after the last one cycled to, else start at the top.
        XCTAssertEqual(library.sceneToCycle(from: status(.ambientSound, level: 10), lastCycled: calls.id), focus)
        XCTAssertEqual(library.sceneToCycle(from: status(.ambientSound, level: 10), lastCycled: nil), calls)
        // Scenes with nothing for this headset are skipped.
        var none = status()
        none.soundControl = .none
        XCTAssertNil(library.sceneToCycle(from: none, lastCycled: nil))
        XCTAssertNil(SceneLibrary().sceneToCycle(from: status(), lastCycled: nil))
    }

    func testFindingScenesByNameOrID() {
        let library = SceneLibrary(scenes: scenes)
        XCTAssertEqual(library.scene(named: " calls "), calls)
        XCTAssertEqual(library.scene(named: focus.id.uuidString), focus)
        XCTAssertNil(library.scene(named: "Gym"))
    }

    // MARK: URL scheme

    private func command(_ string: String) -> AutomationCommand? {
        guard let url = URL(string: string) else { return nil }
        return AutomationCommand(url: url, scheme: "opensoundlink")
    }

    func testURLCommands() {
        XCTAssertEqual(command("opensoundlink://scene/Calls"), .applyScene(name: "Calls"))
        XCTAssertEqual(command("opensoundlink://scene/Deep%20Focus/"), .applyScene(name: "Deep Focus"))
        XCTAssertEqual(command("opensoundlink://scene/AC%2FDC"), .applyScene(name: "AC/DC"))
        XCTAssertEqual(command("OpenSoundLink://Scene/next"), .nextScene)
        XCTAssertEqual(command("opensoundlink:scene/Calls"), .applyScene(name: "Calls"))
        XCTAssertEqual(command("opensoundlink://mode/noise-cancelling"), .setSoundMode(.noiseCancelling))
        XCTAssertEqual(command("opensoundlink://mode/ambient"), .setSoundMode(.ambientSound))
        XCTAssertEqual(command("opensoundlink://mode/off"), .setSoundMode(.off))
        XCTAssertEqual(command("opensoundlink://mode/next"), .nextSoundMode)
        XCTAssertEqual(command("opensoundlink://ambient/1"), .setAmbientLevel(1))
        XCTAssertEqual(command("opensoundlink://ambient/20"), .setAmbientLevel(20))
    }

    func testMalformedURLsAreIgnored() {
        for string in ["opensoundlink://", "opensoundlink://scene", "opensoundlink://scene/",
                       "opensoundlink://scene/a/b", "opensoundlink://mode/loud", "opensoundlink://ambient/0",
                       "opensoundlink://ambient/21", "opensoundlink://ambient/-3", "opensoundlink://ambient/12abc",
                       "opensoundlink://ambient/99999999999999999999999", "opensoundlink://volume/3",
                       "opensoundlink://scene/%20%20",
                       "https://scene/Calls", "otherapp://scene/Calls"] {
            XCTAssertNil(command(string), string)
        }
        let long = String(repeating: "a", count: 500)
        XCTAssertNil(command("opensoundlink://scene/\(long)"))
    }
}

private extension SonyDeviceStatus {
    func with(focusOnVoice: Bool) -> SonyDeviceStatus {
        var copy = self
        copy.focusOnVoice = focusOnVoice
        return copy
    }
}
