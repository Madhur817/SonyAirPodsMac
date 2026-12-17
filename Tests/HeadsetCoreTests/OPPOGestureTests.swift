//
//  OPPOGestureTests.swift
//  HeadsetCoreTests
//
//  Touch controls on OPPO / OnePlus / realme earbuds (QuickBuds
//  docs/OPPO-PROTOCOL.md §15, §21.4 and models.json): the 0x0108 / 0x0401
//  payloads, the action bytes and support bits, every model entry, and the
//  session's read, write, read-back and refusal against FakeOPPOBuds. Also
//  low latency on OnePlus / OPPO models (switch 06, or 28 with 0x0423).
//

import XCTest
@testable import HeadsetCore

final class OPPOGestureTests: XCTestCase {

    // MARK: Payloads and decoders

    func testGesturePayloads() {
        XCTAssertTrue(OPPORequest.gestures() == (0x0108, []))
        let entries = [OPPOGestureEntry(device: 1, button: 1, action: 1, function: 1),
                       OPPOGestureEntry(device: 2, button: 6, action: 2, function: 0x1D)]
        // QuickBuds core test: `[2, 1, 1, 1, 1, 2, 6, 2, 0x1D]`.
        XCTAssertTrue(OPPORequest.setGestures(entries) == (0x0401, [2, 1, 1, 1, 1, 2, 6, 2, 0x1D]))
        // Holding both buds: one entry `04 01 04 <fn>`.
        let both = OPPOGestureEntry(device: 4, button: 1, action: 4, function: 0x11)
        XCTAssertTrue(OPPORequest.setGestures([both]) == (0x0401, [1, 4, 1, 4, 0x11]))
    }

    func testGestureCommandsAreGatedByBitmapBitThree() {
        XCTAssertTrue(OPPOCommandBitmap(bytes: [0x08]).allows(OPPOCommand.gestureQuery))
        XCTAssertTrue(OPPOCommandBitmap(bytes: [0x08]).allows(OPPOCommand.gestureSet))
        XCTAssertFalse(OPPOCommandBitmap(bytes: [0xF7, 0xFF]).allows(OPPOCommand.gestureQuery))
        XCTAssertFalse(OPPOCommandBitmap(bytes: [0xF7, 0xFF]).allows(OPPOCommand.gestureSet))
        // The T110's bitmap (report #151) has it.
        XCTAssertTrue(OPPOCommandBitmap(bytes: [0x8F, 0x0C]).allows(OPPOCommand.gestureSet))
        XCTAssertTrue(OPPODescribe.bitmap(OPPOCommandBitmap(bytes: [0x08])).contains("3 0108/0401 gestures"))
    }

    func testGestureTableDecoder() {
        // Buds 4 capture: 74 bytes = 2 + 18 × 4.
        let table = FakeOPPOBuds.budsFourGestures
        let payload: [UInt8] = [0x00, UInt8(table.count)] + table.flatMap { $0 }
        XCTAssertEqual(payload.count, 74)
        let decoded = OPPOReply.gestures(payload)
        XCTAssertEqual(decoded?.count, 18)
        XCTAssertEqual(decoded?[1], OPPOGestureEntry(device: 1, button: 1, action: 2, function: 0x11))
        XCTAssertEqual(decoded?.last, OPPOGestureEntry(device: 2, button: 6, action: 6, function: 0x00))
        XCTAssertNil(OPPOReply.gestures([0x00, 0x00]), "no entries: no table")
        XCTAssertNil(OPPOReply.gestures([0x01, 0x01, 1, 1, 1, 1]), "status must be 00")
        XCTAssertNil(OPPOReply.gestures([0x00]))
        XCTAssertEqual(OPPOReply.gestures([0x00, 0x03, 1, 1, 2, 1, 2, 1])?.count, 1, "only whole entries")
        XCTAssertEqual(OPPOReply.gestures([0x00, 0x01, 1, 1, 2, 1, 9, 9])?.count, 1, "count wins over extra bytes")
        XCTAssertEqual(OPPODescribe.gestures([OPPOGestureEntry(device: 4, button: 1, action: 4, function: 0x11),
                                              OPPOGestureEntry(device: 1, button: 6, action: 2, function: 0x1D)]),
                       "gesture table: both 01/04=11, left 06/02=1D")
    }

    func testActionBytesAndSupportBits() {
        let expected: [(OPPOGestureAction, UInt8, Int)] = [
            (.none, 0x00, 512), (.playPause, 0x01, 4), (.previousTrack, 0x05, 32), (.nextTrack, 0x06, 64),
            (.voiceAssistant, 0x03, 1), (.volumeUp, 0x0B, 8), (.volumeDown, 0x0C, 16), (.volume, 0x07, 1024),
            (.switchTrack, 0x0A, 2048), (.switchDevices, 0x0D, 4096), (.gameMode, 0x11, 8192)
        ]
        XCTAssertEqual(expected.map { $0.0 }, OPPOGestureAction.displayOrder)
        XCTAssertEqual(Set(OPPOGestureAction.displayOrder).count, OPPOGestureAction.allCases.count)
        for (action, function, bit) in expected {
            XCTAssertEqual(action.function(oldTrackBytes: false), function, "\(action)")
            XCTAssertEqual(action.supportBit, bit, "\(action)")
        }
        // "OnePlus Buds" / "Buds Z": previous 04, next 05.
        XCTAssertEqual(OPPOGestureAction.previousTrack.function(oldTrackBytes: true), 0x04)
        XCTAssertEqual(OPPOGestureAction.nextTrack.function(oldTrackBytes: true), 0x05)
        XCTAssertEqual(OPPOGestureAction.playPause.function(oldTrackBytes: true), 0x01)
        // T110 (637).
        XCTAssertEqual(OPPOGestureAction.allowed(by: 637),
                       [.none, .playPause, .previousTrack, .nextTrack, .voiceAssistant, .volumeUp, .volumeDown])
        // Buds 4 triple tap (8803 plus AI bits 1048576 and 2097152): the AI bits and bit 2 are not offered.
        XCTAssertEqual(OPPOGestureAction.allowed(by: 3_154_531),
                       [.none, .previousTrack, .nextTrack, .voiceAssistant, .gameMode])
        XCTAssertEqual(OPPOGestureAction.allowed(by: 128), [], "the noise cycle is not a single choice")
        XCTAssertEqual(OPPOGestureAction.playPause.title, "Play/Pause")
        XCTAssertEqual(OPPOGestureAction.none.title, "No action")
    }

    func testGestureCodes() {
        XCTAssertEqual((1...6).map { OPPOGestureRow.action(forGestureCode: $0) }, [1, 2, 3, 4, 5, 6])
        XCTAssertEqual((16...18).map { OPPOGestureRow.action(forGestureCode: $0) }, [1, 2, 3], "stem presses")
        for code in [7, 8, 11, 12, 13, 14, 15, 20, 27, 29, 31] {
            XCTAssertNil(OPPOGestureRow.action(forGestureCode: code), "\(code)")
        }
        // A noise-cycle hold row and a row with no allowed action are dropped.
        let layout = OPPOGestureLayout([(2, 581), (11, 0), (3, 128)])
        XCTAssertEqual(layout.rows.map { $0.action }, [2])
    }

    func testSettingIDs() {
        XCTAssertEqual(OPPOGestureSetting.id(device: 1, action: 2), "oppo.gesture.01.02")
        XCTAssertEqual(OPPOGestureSetting.parse("oppo.gesture.04.04")?.device, 4)
        XCTAssertEqual(OPPOGestureSetting.parse("oppo.gesture.02.03")?.action, 3)
        XCTAssertNil(OPPOGestureSetting.parse("oppo.lowLatency"))
        XCTAssertNil(OPPOGestureSetting.parse("oppo.gesture.zz.01"))
        XCTAssertEqual(OPPOGestureSetting.optionID(0x11), "11")
        XCTAssertEqual(OPPOGestureSetting.function(optionID: "0B"), 0x0B)
    }

    /// Every model entry against QuickBuds' models.json (checked 2026-12-17):
    /// rows (act, options mask), `bothHold`, `oneButton`, `oldTrackBytes`.
    func testModelEntriesMatchQuickBuds() {
        typealias Rows = [(Int, Int)]
        let realmeWide: Rows = [(2, 581), (3, 8825)]
        let realmeSwitch: Rows = [(2, 581), (3, 12921)]
        let realmeNarrow: Rows = [(2, 581), (3, 8801)]
        let tapsAndHold: Rows = [(2, 637), (3, 637), (4, 637)]
        let neckband: Rows = [(1, 8805), (2, 8805), (3, 8805), (4, 8805)]
        let expected: [String: (rows: Rows, both: Bool, one: Bool, old: Bool)] = [
            "065414": ([(1, 516), (2, 8807), (3, 3_154_531), (5, 3584)], false, false, false),
            "064414": ([(1, 516), (2, 8807), (3, 8803), (6, 536)], false, false, false),
            "060C14": ([(3, 33)], false, false, false),
            "061014": ([(1, 612), (2, 613), (3, 613), (6, 4608)], false, false, false),
            "060414": ([(2, 101)], false, false, true),
            "060814": ([(2, 101)], false, false, true),
            "061410": ([(2, 612), (3, 515), (5, 3584), (6, 4608)], false, false, false),
            "064810": ([(1, 516), (2, 8805), (3, 8801), (4, 536)], false, false, false),
            "064C12": (realmeNarrow, false, false, false), "066C12": (realmeNarrow, false, false, false),
            "061C12": (realmeWide, false, false, false), "063C12": (realmeWide, false, false, false),
            "065452": (realmeWide, false, false, false), "067052": (realmeWide, false, false, false),
            "066452": (realmeWide, false, false, false), "067452": (realmeWide, false, false, false),
            "067852": (realmeWide, false, false, false), "063012": (realmeWide, false, false, false),
            "064812": (realmeWide, false, false, false), "066812": (realmeWide, false, false, false),
            "064012": (realmeWide, false, false, false), "065C12": (realmeWide, false, false, false),
            "066012": (realmeWide, false, false, false),
            "062412": (realmeSwitch, false, false, false), "062012": (realmeSwitch, false, false, false),
            "063412": (realmeSwitch, false, false, false), "063812": (realmeSwitch, false, false, false),
            "065852": ([(2, 637), (3, 8829)], true, false, false),
            "065052": (tapsAndHold, true, false, false), "061012": (tapsAndHold, true, false, false),
            "062812": (tapsAndHold, true, false, false),
            "050C12": (neckband, false, true, false), "051412": (neckband, false, true, false),
            "051812": (neckband, false, true, false), "051C52": (neckband, false, true, false),
            "052052": (neckband, false, true, false)
        ]
        for model in OPPOModelCatalog.models {
            guard let want = expected[model.productID] else {
                // Wireless 3, T100 (both ids), Q2s: no rows in the list; Air Pro: sparse table, not here.
                XCTAssertNil(model.gestures, model.name)
                continue
            }
            let layout = model.gestures
            XCTAssertEqual(layout?.rows.map { Int($0.action) }, want.rows.map { $0.0 }, model.name)
            XCTAssertEqual(layout?.rows.map { $0.options }, want.rows.map { OPPOGestureAction.allowed(by: $0.1) },
                           model.name)
            XCTAssertEqual(layout?.bothHold, want.both, model.name)
            XCTAssertEqual(layout?.oneButton, want.one, model.name)
            XCTAssertEqual(layout?.oldTrackBytes, want.old, model.name)
        }
        XCTAssertEqual(OPPOModelCatalog.models.filter { $0.gestures != nil }.count, expected.count)
        for id in ["050812", "060020", "061412", "200006", "060C12"] {
            XCTAssertNil(OPPOModelCatalog.model(name: nil, productID: id)?.gestures, id)
        }
        // The T110's hold offers what 637 allows: no game mode there; holding both buds does.
        let t110 = OPPOModelCatalog.model(name: "realme Buds T110", productID: "062812")!.gestures!
        XCTAssertEqual(t110.options(device: 1, action: 4)?.contains(.gameMode), false)
        XCTAssertEqual(t110.options(device: 4, action: 4), [.none, .gameMode])
        XCTAssertNil(t110.options(device: 4, action: 2))
        XCTAssertNil(t110.options(device: 1, action: 1), "no single tap row")
        let neck = OPPOModelCatalog.model(name: nil, productID: "051C52")!.gestures!
        XCTAssertEqual(neck.devices, [1])
        XCTAssertNil(neck.options(device: 2, action: 1), "one button, written as the left bud")
    }

    // MARK: Session

    private var scheduler: HeadsetManualScheduler!
    private var buds: FakeOPPOBuds!
    private var session: OPPODeviceSession!
    private var logLines: [String] = []

    private func makeSession(name: String, config: FakeOPPOBuds.Config) {
        scheduler = HeadsetManualScheduler()
        buds = FakeOPPOBuds(config)
        session = OPPODeviceSession(deviceName: name, transport: buds, scheduler: scheduler, timing: .init(),
                                    now: { Date(timeIntervalSince1970: 1_800_000_000) })
        buds.session = session
        logLines = []
        session.log = { [unowned self] in self.logLines.append($0) }
    }

    private func connect() {
        buds.connect()
        buds.run()
    }

    private func t110() {
        makeSession(name: "realme Buds T110", config: FakeOPPOBuds.t110Config())
        connect()
    }

    private func gestures() -> [HeadsetSetting] {
        session.snapshot.extras.filter { $0.id.hasPrefix(OPPOGestureSetting.prefix) }
    }

    private func value(_ device: UInt8, _ action: UInt8) -> String? {
        let id = OPPOGestureSetting.id(device: device, action: action)
        guard let setting = session.snapshot.extras.first(where: { $0.id == id }),
              case .choice(let current, _) = setting.value else { return nil }
        return current
    }

    private func choose(_ device: UInt8, _ action: UInt8, _ function: UInt8) {
        let id = OPPOGestureSetting.id(device: device, action: action)
        guard let setting = session.snapshot.extras.first(where: { $0.id == id }),
              case .choice(_, let options) = setting.value else {
            session.set(settingID: id, value: .choice(id: OPPOGestureSetting.optionID(function), options: []))
            return
        }
        session.set(settingID: id, value: .choice(id: OPPOGestureSetting.optionID(function), options: options))
    }

    /// Reads back after the 600 ms delay.
    private func readBack() {
        scheduler.fire(delay: 0.6)
        buds.run()
    }

    func testT110ShowsItsTouchControlsOnTheControlsPage() {
        t110()
        XCTAssertEqual(buds.sent(0x0108).count, 1)
        let rows = gestures()
        XCTAssertEqual(rows.map { $0.title }, ["Left Double Tap", "Left Triple Tap", "Left Hold",
                                               "Right Double Tap", "Right Triple Tap", "Right Hold",
                                               "Hold Both Earbuds"])
        XCTAssertTrue(rows.allSatisfy { $0.page == .controls })
        guard case .choice(let current, let options) = rows[0].value else { return XCTFail("not a choice") }
        XCTAssertEqual(current, "01")
        XCTAssertEqual(options.map { $0.title }, ["No action", "Play/Pause", "Previous track", "Next track",
                                                  "Voice assistant", "Volume up", "Volume down"])
        XCTAssertEqual(options.map { $0.id }, ["00", "01", "05", "06", "03", "0B", "0C"])
        XCTAssertEqual(value(1, 3), "06")
        XCTAssertEqual(value(2, 4), "0C")
        guard case .choice(let both, let bothOptions) = rows[6].value else { return XCTFail("not a choice") }
        XCTAssertEqual(both, "00")
        XCTAssertEqual(bothOptions.map { $0.title }, ["No action", "Game mode"])
        XCTAssertTrue(logLines.contains { $0.hasPrefix("gesture table: left 01/02=01") }, logLines.joined(separator: "\n"))
        // Low latency from 1.3.0 still there, on switch 06 (no 0x0423 in the T110's bitmap).
        XCTAssertEqual(buds.sent(0x010D).first?.payload, [0x02, 0x05, 0x06])
        XCTAssertTrue(session.snapshot.extras.contains { $0.id == OPPOSetting.lowLatency })
    }

    func testT110WriteSendsTheWholeTableAndReadsItBack() {
        t110()
        choose(1, 2, 0x06)
        XCTAssertEqual(value(1, 2), "06", "shown at once")
        buds.run()
        var expected = FakeOPPOBuds.realmeGestures
        expected[0][3] = 0x06
        XCTAssertEqual(buds.sent(0x0401).last?.payload, [UInt8(expected.count)] + expected.flatMap { $0 })
        XCTAssertEqual(buds.sent(0x0108).count, 1, "read back only after the delay")
        readBack()
        XCTAssertEqual(buds.sent(0x0108).count, 2)
        XCTAssertEqual(buds.gestureFunction(device: 1, action: 2), 0x06)
        XCTAssertEqual(value(1, 2), "06")
        XCTAssertNil(session.snapshot.lastError)

        // A second change builds on the first.
        choose(2, 4, 0x0B)
        buds.run()
        let table = OPPOReply.gestures([0x00] + (buds.sent(0x0401).last?.payload ?? []))
        XCTAssertEqual(table?.first { $0.device == 1 && $0.action == 2 }?.function, 0x06)
        XCTAssertEqual(table?.first { $0.device == 2 && $0.action == 4 }?.function, 0x0B)
        readBack()
        XCTAssertEqual(value(2, 4), "0B")
    }

    func testHoldingBothBudsIsOneEntry() {
        t110()
        choose(4, 4, 0x11)
        buds.run()
        XCTAssertEqual(buds.sent(0x0401).last?.payload, [0x01, 0x04, 0x01, 0x04, 0x11])
        readBack()
        XCTAssertEqual(value(4, 4), "11")
        XCTAssertEqual(buds.gestureFunction(device: 4, action: 4), 0x11)
        XCTAssertEqual(value(1, 4), "0B", "a bud's own hold is a different entry")
    }

    func testRefusedWriteRevertsAndExplains() {
        var config = FakeOPPOBuds.t110Config()
        config.gestureWriteStatus = 0x02
        makeSession(name: "realme Buds T110", config: config)
        connect()
        choose(1, 3, 0x01)
        XCTAssertEqual(value(1, 3), "01")
        buds.run()
        XCTAssertEqual(value(1, 3), "06", "back to what the buds reported")
        XCTAssertEqual(session.snapshot.lastError, "The earbuds refused the touch control change.")
        readBack()
        XCTAssertEqual(buds.sent(0x0108).count, 2, "still read back")
        XCTAssertEqual(value(1, 3), "06")

        // The next change, built from the read table, not the refused one.
        buds.config.gestureWriteStatus = 0x00
        choose(2, 2, 0x00)
        buds.run()
        let table = OPPOReply.gestures([0x00] + (buds.sent(0x0401).last?.payload ?? []))
        XCTAssertEqual(table?.first { $0.device == 1 && $0.action == 3 }?.function, 0x06)
        XCTAssertNil(session.snapshot.lastError)
    }

    func testAcceptedButNotKeptShowsWhatTheBudsHave() {
        var config = FakeOPPOBuds.t110Config()
        config.unsupportedGestureFunctions = [0x03]  // stored as none, ack 00 (§15)
        makeSession(name: "realme Buds T110", config: config)
        connect()
        choose(2, 3, 0x03)
        buds.run()
        XCTAssertNil(session.snapshot.lastError)
        readBack()
        XCTAssertEqual(value(2, 3), "00")
        XCTAssertEqual(session.snapshot.lastError, "The earbuds didn't keep the touch control change.")
    }

    func testOptionTheModelDoesNotOfferIsNotSent() {
        t110()
        choose(1, 2, 0x11)  // game mode: not in 637
        choose(1, 1, 0x01)  // no single tap row on the T110
        choose(4, 4, 0x01)  // holding both buds: game mode or nothing
        buds.run()
        XCTAssertTrue(buds.sent(0x0401).isEmpty)
        XCTAssertEqual(value(1, 2), "01")
    }

    func testAFunctionSetElsewhereShowsAsOther() {
        var config = FakeOPPOBuds.t110Config()
        config.gestureTable?[0][3] = 0x09  // favourite music, from the phone app
        makeSession(name: "realme Buds T110", config: config)
        connect()
        guard case .choice(let current, let options)? = gestures().first?.value else { return XCTFail("no row") }
        XCTAssertEqual(current, "09")
        XCTAssertEqual(options.last, HeadsetChoiceOption(id: "09", title: "Other"))
        choose(1, 2, 0x09)
        buds.run()
        XCTAssertTrue(buds.sent(0x0401).isEmpty, "Other is shown, never written")
    }

    func testWithoutBitmapBitThreeNothingIsReadOrWritten() {
        var config = FakeOPPOBuds.t110Config()
        config.bitmap = [0x87, 0x0C]
        makeSession(name: "realme Buds T110", config: config)
        connect()
        XCTAssertTrue(buds.sent(0x0108).isEmpty)
        XCTAssertTrue(gestures().isEmpty)
        choose(1, 2, 0x06)
        buds.run()
        XCTAssertTrue(buds.sent(0x0401).isEmpty)
    }

    func testARowTheTableLacksIsHidden() {
        var config = FakeOPPOBuds.t110Config()
        config.gestureTable = [[1, 1, 2, 0x01], [2, 1, 2, 0x01]]
        makeSession(name: "realme Buds T110", config: config)
        connect()
        XCTAssertEqual(gestures().map { $0.title }, ["Left Double Tap", "Right Double Tap"])
        XCTAssertTrue(logLines.contains("gestures not in the buds' table (hidden): 01/03, 01/04, 02/03, 02/04"),
                      logLines.joined(separator: "\n"))
    }

    func testChangeMadeWhileClosedIsSentAfterTheTableIsRead() {
        makeSession(name: "realme Buds T110", config: FakeOPPOBuds.t110Config())
        choose(2, 2, 0x05)
        XCTAssertEqual(session.queuedIntents, [.setGesture(device: 2, action: 2, function: 0x05)])
        buds.run()
        let commands = buds.sentCommands()
        guard let read = commands.firstIndex(of: 0x0108), let write = commands.firstIndex(of: 0x0401) else {
            return XCTFail("\(commands)")
        }
        XCTAssertLessThan(read, write)
        readBack()
        XCTAssertEqual(value(2, 2), "05")
        XCTAssertEqual(buds.gestureFunction(device: 2, action: 2), 0x05)
    }

    func testUnconfirmedWriteIsSentAgainAfterReconnect() {
        t110()
        choose(1, 4, 0x00)
        buds.close()  // the reply never arrives
        connect()
        XCTAssertEqual(buds.sent(0x0401).count, 2)
        readBack()
        XCTAssertEqual(value(1, 4), "00")
    }

    func testAChangeMadeOnThePhoneShowsOnTheNextRead() {
        t110()
        buds.rebindGesture(device: 2, action: 3, function: 0x01)
        session.refreshStatus()
        buds.run()
        XCTAssertEqual(value(2, 3), "01")
    }

    func testBudsFourSlideWritesEverySlotAndLeavesOnCallAlone() {
        makeSession(name: "OnePlus Buds 4", config: FakeOPPOBuds.Config())
        connect()
        XCTAssertEqual(gestures().map { $0.title }, ["Left Single Tap", "Left Double Tap", "Left Triple Tap", "Left Slide",
                                                     "Right Single Tap", "Right Double Tap", "Right Triple Tap",
                                                     "Right Slide"], "the noise-cycle hold is left out")
        XCTAssertEqual(value(1, 2), "11", "left double tap: game mode")
        guard case .choice(_, let slide)? = gestures().first(where: { $0.title == "Left Slide" })?.value else {
            return XCTFail("no slide")
        }
        XCTAssertEqual(slide.map { $0.title }, ["No action", "Volume control", "Switch track"])
        choose(1, 5, 0x0A)
        buds.run()
        let sent = OPPOReply.gestures([0x00] + (buds.sent(0x0401).last?.payload ?? []))
        XCTAssertEqual(sent?.count, 18, "the whole table")
        XCTAssertEqual(sent?.filter { $0.device == 1 && $0.action == 5 }.map { $0.function }, [0x0A])
        XCTAssertEqual(sent?.filter { $0.device == 2 && $0.action == 5 }.map { $0.function }, [0x07])
        XCTAssertEqual(sent?.filter { $0.button == 6 }.map { $0.function }, [0, 0, 0, 0, 0, 0], "on-call untouched")
        XCTAssertEqual(sent?.filter { $0.action == 4 }.map { $0.function }, [0x08, 0x08], "hold untouched")
        readBack()
        XCTAssertEqual(value(1, 5), "0A")
    }

    func testNeckbandHasOneButtonWrittenAsTheLeftBud() {
        var config = FakeOPPOBuds.Config()
        config.productIDBytes = [0x52, 0x1C, 0x05]
        config.gestureTable = [[1, 1, 1, 0x01], [1, 1, 2, 0x06], [1, 1, 3, 0x05], [1, 1, 4, 0x03]]
        makeSession(name: "realme Buds Wireless 6", config: config)
        connect()
        XCTAssertEqual(gestures().map { $0.title }, ["Button: Single Tap", "Button: Double Tap",
                                                     "Button: Triple Tap", "Button: Hold"])
        choose(1, 4, 0x11)
        buds.run()
        XCTAssertEqual(buds.sent(0x0401).last?.payload, [4, 1, 1, 1, 0x01, 1, 1, 2, 0x06, 1, 1, 3, 0x05, 1, 1, 4, 0x11])
    }

    func testOldTrackBytesOnTheFirstOnePlusBuds() {
        var config = FakeOPPOBuds.Config()
        config.productIDBytes = [0x14, 0x04, 0x06]
        config.gestureTable = [[1, 1, 2, 0x01], [2, 1, 2, 0x01]]
        makeSession(name: "OnePlus Buds", config: config)
        connect()
        guard case .choice(_, let options)? = gestures().first?.value else { return XCTFail("no row") }
        XCTAssertEqual(options.map { $0.id }, ["01", "04", "05", "03"])
        XCTAssertEqual(options.map { $0.title }, ["Play/Pause", "Previous track", "Next track", "Voice assistant"])
        choose(2, 2, 0x05)
        buds.run()
        XCTAssertEqual(buds.sent(0x0401).last?.payload, [2, 1, 1, 2, 0x01, 2, 1, 2, 0x05])
    }

    func testModelWithoutRowsNeverReadsTheTable() {
        var config = FakeOPPOBuds.Config()
        config.productIDBytes = [0x20, 0x00, 0x06]  // realme Buds T100: no rows in the list
        config.seqless = true
        makeSession(name: "realme Buds T100", config: config)
        connect()
        XCTAssertTrue(buds.sent(0x0108).isEmpty)
        XCTAssertTrue(gestures().isEmpty)
    }

    // MARK: Low latency on OnePlus / OPPO

    private var lowLatency: Bool? {
        guard let setting = session.snapshot.extras.first(where: { $0.id == OPPOSetting.lowLatency }),
              case .toggle(let on) = setting.value else { return nil }
        return on
    }

    func testBudsFourLowLatencyUsesSwitchSix() {
        makeSession(name: "OnePlus Buds 4", config: FakeOPPOBuds.Config())
        connect()
        XCTAssertEqual(buds.sent(0x010D).first?.payload, [0x02, 0x05, 0x06])
        XCTAssertEqual(lowLatency, false)
        session.set(settingID: OPPOSetting.lowLatency, value: .toggle(true))
        buds.run()
        XCTAssertEqual(buds.sent(0x0403).last?.payload, [0x06, 0x01])
        scheduler.fire(delay: 1.0)
        buds.run()
        XCTAssertEqual(lowLatency, true)
    }

    func testBitmapWithGameSoundUsesSwitchTwentyEight() {
        var config = FakeOPPOBuds.Config()
        config.productIDBytes = [0x14, 0x44, 0x06]  // Nord Buds 3 Pro
        config.bitmap = [0xFF, 0x77, 0x5A, 0xEA, 0x67, 0x0E, 0x22, 0x07]  // + bit 49 (0x0423)
        config.features = [0x05: 0x00, 0x06: 0x00, 0x28: 0x00]
        makeSession(name: "OnePlus Nord Buds 3 Pro", config: config)
        connect()
        XCTAssertEqual(session.lowLatencyID, 0x28)
        XCTAssertEqual(buds.sent(0x010D).first?.payload, [0x02, 0x05, 0x28])
        session.set(settingID: OPPOSetting.lowLatency, value: .toggle(true))
        buds.run()
        XCTAssertEqual(buds.sent(0x0403).last?.payload, [0x28, 0x01])
        scheduler.fire(delay: 1.0)
        buds.run()
        XCTAssertEqual(lowLatency, true)
        buds.pushFeatures([(0x28, 0x00)])
        buds.run()
        XCTAssertEqual(lowLatency, false)
        buds.pushGameMode(true)
        buds.run()
        XCTAssertEqual(lowLatency, true, "push 05 follows the id in use")
        buds.pushFeatures([(0x06, 0x00)])
        buds.run()
        XCTAssertEqual(lowLatency, true, "06 is not this model's switch")
    }

    func testLowLatencyQueuedBeforeTheBitmapTakesTheBitmapsSwitch() {
        var config = FakeOPPOBuds.Config()
        config.productIDBytes = [0x14, 0x44, 0x06]
        config.bitmap = [0xFF, 0x77, 0x5A, 0xEA, 0x67, 0x0E, 0x22, 0x07]
        config.features = [0x05: 0x00, 0x28: 0x00]
        makeSession(name: "OnePlus Nord Buds 3 Pro", config: config)
        session.set(settingID: OPPOSetting.lowLatency, value: .toggle(true))
        XCTAssertEqual(session.queuedIntents, [.setFeature(id: 0x06, on: true)], "no bitmap yet")
        buds.run()
        XCTAssertEqual(buds.sent(0x0403).map { $0.payload }, [[0x28, 0x01]])
        scheduler.fire(delay: 1.0)
        buds.run()
        XCTAssertEqual(lowLatency, true)
    }

    func testLowLatencyHiddenWhenTheBudsListNeitherSwitch() {
        var config = FakeOPPOBuds.Config()
        config.productIDBytes = [0x14, 0x10, 0x06]  // Buds Z2
        config.features = [0x05: 0x00]
        makeSession(name: "OnePlus Buds Z2", config: config)
        connect()
        XCTAssertEqual(buds.sent(0x010D).first?.payload, [0x02, 0x05, 0x06])
        XCTAssertNil(lowLatency)
    }
}
