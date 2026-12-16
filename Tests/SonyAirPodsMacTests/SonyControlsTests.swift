//
//  SonyControlsTests.swift
//  SonyAirPodsMacTests
//
//  Button controls and multipoint (paired-device management) against the
//  simulated headset, plus the raw payloads.
//

import XCTest
#if canImport(SonyMDRCore)
@testable import SonyMDRCore
#else
@testable import SonyAirPodsMac
#endif

final class SonyControlsTests: XCTestCase {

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

    private func connect(name: String, model: FakeSonyHeadset.Model) {
        scheduler = ManualScheduler()
        headset = FakeSonyHeadset(model: model)
        session = SonyDeviceSession(deviceName: name, transport: headset, scheduler: scheduler)
        session.log = { [unowned self] in trace.append($0) }
        headset.session = session
        session.refreshStatus()
        headset.run()
    }

    private static let mac = "AA:BB:CC:DD:EE:01"
    private static let phone = "AA:BB:CC:DD:EE:02"
    private static let tablet = "AA:BB:CC:DD:EE:03"

    private static func multipointModel(_ kind: PairedDeviceListKind) -> FakeSonyHeadset.Model {
        var model = FakeSonyHeadset.Model(version: .v2, isEarbuds: true,
                                          ancLayout: .v2AmbientOnly(subcode: 0x22), dualBatteryCode: 0x01)
        model.pairedListKind = kind
        return model
    }

    private func seedDevices() {
        headset.pairedDevices = [
            PairedDevice(address: Self.mac, name: "MacBook Air", isConnected: true, isPlaying: true),
            PairedDevice(address: Self.phone, name: "Pixel 9", isConnected: true, isPlaying: false),
            PairedDevice(address: Self.tablet, name: "iPad", isConnected: false, isPlaying: false),
        ]
    }

    // MARK: Payloads

    func testButtonPayloads() {
        let assignment = ButtonAssignment(left: .ambientSoundControl, right: .volume)
        XCTAssertEqual(SonyCommand.buttonFunctionsRequest(version: .v2), [0xF6, 0x03])
        XCTAssertEqual(SonyCommand.buttonFunctionsRequest(version: .v1), [0xF6, 0x06])
        XCTAssertEqual(SonyCommand.setButtonFunctions(assignment, ambientCode: 0x00, version: .v2),
                       [0xF8, 0x03, 0x02, 0x00, 0x10])
        XCTAssertEqual(SonyCommand.setButtonFunctions(assignment, ambientCode: 0x35, version: .v1),
                       [0xF8, 0x06, 0x02, 0x35, 0x10])
        XCTAssertEqual(SonyCommand.setButtonFunctions(ButtonAssignment(left: .off, right: .playback),
                                                      ambientCode: 0x00, version: .v2),
                       [0xF8, 0x03, 0x02, 0xFF, 0x20])
        XCTAssertEqual(SonyCommand.setAmbientButtonCycle(.ambientOff, variant: 0x00),
                       [0xFC, 0x03, 0x01, 0x00, 0x01, 0x00, 0x04])
        XCTAssertEqual(SonyCommand.setTouchSensor(false), [0xD8, 0xD2, 0x01, 0x00])

        XCTAssertEqual(SonyPayloadDecoder.decode([0xF7, 0x03, 0x02, 0x35, 0x20], version: .v2),
                       .buttonFunctions(ButtonAssignment(left: .ambientSoundControl, right: .playback),
                                        ambientCode: 0x35))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xF9, 0x03, 0x02, 0x10, 0x20], version: .v2),
                       .buttonFunctions(ButtonAssignment(left: .volume, right: .playback), ambientCode: nil))
        // v2 sub-command 0x03 is not button functions on v1.
        XCTAssertNil(SonyPayloadDecoder.decode([0xF7, 0x03, 0x02, 0x00, 0x20], version: .v1))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xFB, 0x03, 0x01, 0x35, 0x01, 0x00, 0x02], version: .v2),
                       .ambientButtonCycle(.noiseCancellingAmbient, variant: 0x35))
        XCTAssertNil(SonyPayloadDecoder.decode([0xFB, 0x03, 0x01, 0x35, 0x01, 0x00, 0x02], version: .v1))
        XCTAssertEqual(SonyPayloadDecoder.decode([0xD9, 0xD2, 0x01, 0x01], version: .v1), .touchSensor(true))
    }

    func testMultipointPayloads() {
        XCTAssertEqual(SonyCommand.pairedDevicesRequest(.classic), [0x36, 0x00])
        XCTAssertEqual(SonyCommand.peripheralAction(.connect, address: "aa-bb-cc-dd-ee-02", kind: .classic),
                       [0x3C, 0x00, 0x01] + Array("AA:BB:CC:DD:EE:02".utf8))
        XCTAssertEqual(SonyCommand.switchPlaybackSource(to: Self.phone),
                       [0x3C, 0x01] + Array(Self.phone.utf8))
        XCTAssertNil(SonyCommand.switchPlaybackSource(to: "not an address"))

        // Two devices, the second one playing; classic form (no Class of Device).
        var list: [UInt8] = [0x37, 0x00, 0x02]
        list += Array(Self.mac.utf8) + [0x01, 0x03] + Array("Mac".utf8)
        list += Array(Self.phone.utf8) + [0x02, 0x05] + Array("Phone".utf8)
        list += [0x02]
        XCTAssertEqual(SonyPayloadDecoder.decode(list, version: .v2, dataType: 0x0E),
                       .pairedDevices([
                           PairedDevice(address: Self.mac, name: "Mac", isConnected: true, isPlaying: false),
                           PairedDevice(address: Self.phone, name: "Phone", isConnected: true, isPlaying: true),
                       ], kind: .classic))
        // The same bytes on command table 1 mean something else.
        XCTAssertNil(SonyPayloadDecoder.decode(list, version: .v2, dataType: 0x0C))
        // Truncated lists are rejected rather than half-parsed.
        XCTAssertNil(SonyPayloadDecoder.decode(Array(list.dropLast(3)), version: .v2, dataType: 0x0E))

        XCTAssertEqual(SonyPayloadDecoder.decode([0x3D, 0x01, 0x02] + Array(Self.phone.utf8),
                                                 version: .v2, dataType: 0x0E),
                       .peripheralResult(.failed("Can't switch during a call.")))
        XCTAssertEqual(SonyPayloadDecoder.decode([0x3D, 0x00, 0x01, 0x10] + Array(Self.phone.utf8),
                                                 version: .v2, dataType: 0x0E),
                       .peripheralResult(.succeeded(address: Self.phone)))
    }

    // MARK: Button controls

    func testButtonFunctionsAreHiddenWhenNotAnswered() {
        connect(name: "WF-C510", model: FakeSonyHeadset.Model(version: .v2, isEarbuds: true,
                                                               ancLayout: .v2AmbientOnly(subcode: 0x22)))
        XCTAssertNil(session.status.buttonFunctions)
        XCTAssertNil(session.status.ambientButtonCycle)
        XCTAssertNil(session.status.touchSensorEnabled)
        XCTAssertNil(session.status.pairedDevices)

        session.setButtonFunctions(ButtonAssignment(left: .volume, right: .volume)) // ignored
        headset.run()
        XCTAssertFalse(headset.commands.contains { $0.first == MDRPayload.systemSet })
    }

    func testEarbudButtonAssignment() {
        var model = FakeSonyHeadset.Model(version: .v2, isEarbuds: true,
                                          ancLayout: .v2AmbientOnly(subcode: 0x22), dualBatteryCode: 0x01)
        model.hasButtonFunctions = true
        connect(name: "WF-C510", model: model)
        XCTAssertEqual(session.status.buttonFunctions,
                       ButtonAssignment(left: .ambientSoundControl, right: .playback))

        session.setButtonFunctions(ButtonAssignment(left: .volume, right: .ambientSoundControl))
        headset.run()
        XCTAssertEqual(headset.buttons, ButtonAssignment(left: .volume, right: .ambientSoundControl))
        XCTAssertEqual(session.status.buttonFunctions, headset.buttons)
    }

    func testWindModelsUseTheirOwnAmbientCode() {
        var model = FakeSonyHeadset.Model(version: .v2, isEarbuds: true,
                                          ancLayout: .v2(subcode: 0x17, hasWindByte: true))
        model.hasButtonFunctions = true
        model.buttonAmbientCode = 0x35
        connect(name: "WF-1000XM5", model: model)

        session.setButtonFunctions(ButtonAssignment(left: .playback, right: .ambientSoundControl))
        headset.run()
        XCTAssertEqual(headset.commands.last { $0.first == MDRPayload.systemSet }, [0xF8, 0x03, 0x02, 0x20, 0x35])
        XCTAssertEqual(headset.buttons.right, .ambientSoundControl)
    }

    func testAmbientCodeIsInferredWhenNoSideUsesIt() {
        var model = FakeSonyHeadset.Model(version: .v2, isEarbuds: true,
                                          ancLayout: .v2(subcode: 0x17, hasWindByte: true))
        model.hasButtonFunctions = true
        model.buttonAmbientCode = 0x35
        connect(name: "WF-1000XM5", model: model)
        headset.buttons = ButtonAssignment(left: .playback, right: .volume)
        session.refreshStatus()
        headset.run()
        XCTAssertEqual(session.status.buttonFunctions, ButtonAssignment(left: .playback, right: .volume))

        session.setButtonFunctions(ButtonAssignment(left: .ambientSoundControl, right: .volume))
        headset.run()
        XCTAssertEqual(headset.buttons.left, .ambientSoundControl, "used the wrong ambient code")
    }

    func testAmbientButtonCycle() {
        var model = FakeSonyHeadset.Model(version: .v2, isEarbuds: false,
                                          ancLayout: .v2(subcode: 0x17, hasWindByte: false))
        model.hasAmbientButtonCycle = true
        model.ambientButtonVariant = 0x00
        connect(name: "WH-1000XM5", model: model)
        XCTAssertEqual(session.status.ambientButtonCycle, .noiseCancellingAmbientOff)

        session.setAmbientButtonCycle(.noiseCancellingAmbient)
        headset.run()
        XCTAssertEqual(headset.ambientButtonCycle, .noiseCancellingAmbient)
        XCTAssertEqual(session.status.ambientButtonCycle, .noiseCancellingAmbient)
    }

    func testV1TouchSensor() {
        var model = FakeSonyHeadset.Model(version: .v1, isEarbuds: false, ancLayout: .v1(windNoiseVariant: false))
        model.hasTouchSensor = true
        connect(name: "WH-1000XM4", model: model)
        XCTAssertEqual(session.status.touchSensorEnabled, true)

        session.setTouchSensor(false)
        headset.run()
        XCTAssertFalse(headset.touchSensor)
        XCTAssertEqual(session.status.touchSensorEnabled, false)
    }

    func testButtonChangeAfterIdleCloseIsDelivered() {
        var model = FakeSonyHeadset.Model(version: .v2, isEarbuds: true,
                                          ancLayout: .v2AmbientOnly(subcode: 0x22), dualBatteryCode: 0x01)
        model.hasButtonFunctions = true
        connect(name: "WF-C510", model: model)
        headset.closeChannel()

        session.setButtonFunctions(ButtonAssignment(left: .off, right: .off))
        headset.run()
        XCTAssertEqual(headset.openCount, 2)
        XCTAssertEqual(headset.buttons, ButtonAssignment(left: .off, right: .off))
    }

    // MARK: Multipoint

    func testPairedDevicesAreListed() {
        for kind in [PairedDeviceListKind.classic, .withClassOfDevice] {
            connect(name: "WF-C510", model: Self.multipointModel(kind))
            seedDevices()
            session.refreshStatus()
            headset.run()

            let devices = session.status.pairedDevices
            XCTAssertEqual(devices?.map(\.name), ["MacBook Air", "Pixel 9", "iPad"], "\(kind)")
            XCTAssertEqual(devices?.map(\.isConnected), [true, true, false], "\(kind)")
            XCTAssertEqual(devices?.map(\.isPlaying), [true, false, false], "\(kind)")
            // T2 commands travel in 0x0E frames.
            XCTAssertTrue(headset.table2Commands.contains([0x36, kind.rawValue]))
        }
    }

    func testSwitchPlaybackSource() {
        connect(name: "WF-C510", model: Self.multipointModel(.classic))
        seedDevices()
        session.refreshStatus()
        headset.run()

        session.switchPlaybackSource(to: Self.phone)
        XCTAssertTrue(session.status.isChangingConnection)
        headset.run()
        XCTAssertFalse(session.status.isChangingConnection)
        XCTAssertNil(session.status.connectionError)
        XCTAssertEqual(session.status.pairedDevices?.first { $0.isPlaying }?.address, Self.phone)
    }

    func testSwitchToDisconnectedDeviceReportsError() {
        connect(name: "WF-C510", model: Self.multipointModel(.classic))
        seedDevices()
        session.refreshStatus()
        headset.run()

        session.switchPlaybackSource(to: Self.tablet)
        headset.run()
        XCTAssertFalse(session.status.isChangingConnection)
        XCTAssertNotNil(session.status.connectionError)
        XCTAssertEqual(session.status.pairedDevices?.first { $0.isPlaying }?.address, Self.mac)
    }

    func testConnectDisconnectAndForget() {
        connect(name: "WF-C510", model: Self.multipointModel(.withClassOfDevice))
        seedDevices()
        session.refreshStatus()
        headset.run()

        session.connectPairedDevice(Self.tablet)
        headset.run()
        XCTAssertEqual(session.status.pairedDevices?.first { $0.address == Self.tablet }?.isConnected, true)
        // Uses the list form the headset answered.
        XCTAssertTrue(headset.table2Commands.contains([0x3C, 0x02, 0x01] + Array(Self.tablet.utf8)))

        session.disconnectPairedDevice(Self.phone)
        headset.run()
        XCTAssertEqual(session.status.pairedDevices?.first { $0.address == Self.phone }?.isConnected, false)

        session.forgetPairedDevice(Self.phone)
        headset.run()
        XCTAssertEqual(session.status.pairedDevices?.map(\.address), [Self.mac, Self.tablet])
        XCTAssertFalse(session.status.isChangingConnection)
    }

    func testBusyHeadsetReportsError() {
        connect(name: "WF-C510", model: Self.multipointModel(.classic))
        seedDevices()
        session.refreshStatus()
        headset.run()

        headset.nextPeripheralResult = 0x13 // CONNECTION_BUSY
        session.connectPairedDevice(Self.tablet)
        headset.run()
        XCTAssertEqual(session.status.connectionError, "The headset is busy. Try again in a moment.")
        XCTAssertFalse(session.status.isChangingConnection)
    }

    func testUnansweredConnectionRequestTimesOut() {
        connect(name: "WF-C510", model: Self.multipointModel(.classic))
        seedDevices()
        session.refreshStatus()
        headset.run()

        session.connectPairedDevice("AA:BB:CC:DD:EE:99") // unknown: headset stays silent
        headset.run()
        XCTAssertTrue(session.status.isChangingConnection)
        scheduler.fireAll()
        XCTAssertFalse(session.status.isChangingConnection)
    }

    func testLocalDeviceIsRecognised() {
        connect(name: "WF-C510", model: Self.multipointModel(.classic))
        session.localAddress = "aa-bb-cc-dd-ee-01"
        XCTAssertTrue(session.isLocalDevice(PairedDevice(address: Self.mac, name: "", isConnected: true,
                                                          isPlaying: true)))
        XCTAssertFalse(session.isLocalDevice(PairedDevice(address: Self.phone, name: "", isConnected: true,
                                                           isPlaying: false)))
    }
}
