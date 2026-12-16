//
//  HeadsetDetectionTests.swift
//  HeadsetCoreTests
//
//  Which driver a connected device gets. Every Sony headset the app found
//  before brand detection must still be found as Sony.
//

import XCTest
@testable import HeadsetCore

final class HeadsetDetectionTests: XCTestCase {

    private func brand(_ name: String, _ uuids: [String] = []) -> HeadsetBrand? {
        HeadsetBrandDetector.detect(HeadsetDeviceInfo(name: name, serviceUUIDs: uuids))?.brand
    }

    func testSonyNamesTheAppAlwaysMatched() {
        for name in ["WH-1000XM4", "WF-1000XM5", "WH-CH720N", "WF-C510", "WF-C700N", "LinkBuds S",
                     "Anna's WF-C510", "LE_WF-C500", "My WH-1000XM6"] {
            XCTAssertEqual(brand(name), .sony, name)
        }
    }

    func testSonyServiceWinsOverEverythingElse() {
        let match = HeadsetBrandDetector.detect(HeadsetDeviceInfo(
            name: "OnePlus Buds", serviceUUIDs: [OPPOProtocol.vendorServiceUUIDs[0], SonyServiceUUID.mdrV1.lowercased()]))
        XCTAssertEqual(match, .init(brand: .sony, evidence: .serviceUUID(SonyServiceUUID.mdrV1)))
    }

    func testOtherBrandsNeedEvidence() {
        XCTAssertEqual(brand("Buds", [OPPOProtocol.vendorServiceUUIDs[1]]), .oppoFamily)
        XCTAssertEqual(brand("OnePlus Buds 4"), .oppoFamily)
        XCTAssertEqual(brand("Buds", [NothingProtocol.serviceUUID.lowercased()]), .nothing)
        XCTAssertEqual(brand("Nothing Ear (2)"), .nothing)
        XCTAssertEqual(brand("Buds", ["0cf12d31-fac3-4553-bd80-d6832e7b3936"]), .soundcore)
        XCTAssertEqual(brand("Soundcore Liberty 4 NC"), .soundcore)
        XCTAssertNil(brand("Buds", [OPPOProtocol.serialPortServiceUUID]), "plain SPP is never evidence")
        XCTAssertNil(brand("Magic Keyboard"))
        XCTAssertNil(brand("AirPods Pro"))
    }

    func testKnownServicesListEveryRule() {
        let known = Set(HeadsetBrandDetector.knownServiceUUIDs)
        XCTAssertTrue(known.isSuperset(of: HeadsetBrandDetector.sonyServiceUUIDs))
        XCTAssertTrue(known.isSuperset(of: OPPOProtocol.vendorServiceUUIDs))
        XCTAssertTrue(known.contains(NothingProtocol.serviceUUID))
        XCTAssertFalse(known.contains(OPPOProtocol.serialPortServiceUUID))
        XCTAssertEqual(SonyServiceUUID.mdrV2, HeadsetBrandDetector.sonyServiceUUIDs[0])
        XCTAssertEqual(SonyServiceUUID.mdrV1, HeadsetBrandDetector.sonyServiceUUIDs[1])
    }

    func testCyclingNoiseModes() {
        // The rule HeadsetController's ⌥⌘A uses for brands other than Sony
        // lives in the app target; this pins the data it relies on.
        let control = HeadsetNoiseControlState(
            options: [.noiseCancelling, HeadsetNoiseSelection(.noiseCancelling, level: .deep), .transparency, .off],
            current: HeadsetNoiseSelection(.noiseCancelling, level: .deep))
        XCTAssertEqual(control.modes, [.noiseCancelling, .transparency, .off])
        XCTAssertEqual(control.noiseCancellingLevels, [.deep])
    }
}
