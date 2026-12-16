//
//  HeadsetDriver.swift
//  OpenSoundLink
//
//  The brand-neutral side of a headset: what the UI needs to know about any
//  pair of headphones (batteries, noise control, EQ presets, identity), how a
//  brand's protocol session plugs in (`HeadsetDriver`), how it reaches the
//  bytes (`HeadsetTransport`), and how a connected device is matched to a
//  brand (`HeadsetBrandDetector`). docs/multi-brand.md explains the design.
//
//  Phase 1: the OPPO / OnePlus / realme, Nothing / CMF and Soundcore sessions implement this. The Sony
//  code keeps its own types until phase 2 moves it behind the same protocol.
//  Not wired into the app yet.
//
//  Foundation-only: built by the `HeadsetCore` SwiftPM target and tested on
//  Linux. Not thread-safe: use from the main thread, like the Sony session.
//

import Foundation

// MARK: - Brands

/// A protocol family. Several trade names can share one (OnePlus, OPPO and
/// realme all speak the same RFCOMM protocol).
enum HeadsetBrand: String, Equatable, CaseIterable {
    case sony
    /// OPPO, OnePlus and realme (the "HeyMelody" / "realme Link" protocol).
    case oppoFamily
    /// Anker Soundcore.
    case soundcore
    /// Nothing and its CMF sub-brand (the Nothing X protocol).
    case nothing

    var displayName: String {
        switch self {
        case .sony: return "Sony"
        case .oppoFamily: return "OPPO, OnePlus, realme"
        case .soundcore: return "Soundcore"
        case .nothing: return "Nothing, CMF"
        }
    }
}

// MARK: - Capability model

/// One battery: 0…100 and whether it is charging.
struct HeadsetBattery: Equatable {
    var level: Int
    var isCharging: Bool

    init(level: Int, isCharging: Bool = false) {
        self.level = min(max(level, 0), 100)
        self.isCharging = isCharging
    }
}

/// Every battery a headset can report. Over-ear headsets fill `single`,
/// earbuds fill `left`, `right` and `case`. nil = not reported (yet).
struct HeadsetBatteries: Equatable {
    var single: HeadsetBattery?
    var left: HeadsetBattery?
    var right: HeadsetBattery?
    var chargingCase: HeadsetBattery?

    var isEmpty: Bool { single == nil && left == nil && right == nil && chargingCase == nil }

    /// The lowest bud level, for a one-number display (menu bar, HUD).
    var lowestBud: HeadsetBattery? {
        if let single = single { return single }
        return [left, right].compactMap { $0 }.min { $0.level < $1.level }
    }
}

enum HeadsetForm: Equatable {
    case overEar
    case earbuds

    /// SF Symbol for the device glyph.
    var symbolName: String {
        switch self {
        case .overEar: return "headphones"
        case .earbuds: return "earbuds"
        }
    }
}

/// Brand-neutral noise-control modes. Each brand maps its own to these;
/// Sony's Noise Cancelling / Ambient Sound / Off are `.noiseCancelling`,
/// `.transparency` and `.off`.
enum HeadsetNoiseMode: String, Equatable, CaseIterable {
    case off
    case noiseCancelling
    case transparency
    /// The buds pick between noise cancelling and transparency themselves.
    case adaptive
}

/// A strength of noise cancelling, for brands that name levels.
enum HeadsetNoiseLevel: String, Equatable, CaseIterable {
    case light
    case medium
    case deep
    /// The buds choose the level (OnePlus "Smart", realme "Intelligent").
    case automatic
}

/// One choice the UI can offer: a mode, optionally at a level.
struct HeadsetNoiseSelection: Equatable, Hashable {
    var mode: HeadsetNoiseMode
    var level: HeadsetNoiseLevel?

    init(_ mode: HeadsetNoiseMode, level: HeadsetNoiseLevel? = nil) {
        self.mode = mode
        self.level = level
    }

    static let off = HeadsetNoiseSelection(.off)
    static let noiseCancelling = HeadsetNoiseSelection(.noiseCancelling)
    static let transparency = HeadsetNoiseSelection(.transparency)
    static let adaptive = HeadsetNoiseSelection(.adaptive)
}

struct HeadsetNoiseControlState: Equatable {
    /// What this model offers, in display order. Levels are offered as
    /// `.noiseCancelling` selections with a level.
    var options: [HeadsetNoiseSelection]
    /// nil until the headset reports its mode.
    var current: HeadsetNoiseSelection?

    /// The modes for the sound-mode pills (levels folded into their mode).
    var modes: [HeadsetNoiseMode] {
        var seen: [HeadsetNoiseMode] = []
        for option in options where !seen.contains(option.mode) { seen.append(option.mode) }
        return seen
    }

    /// The levels offered for noise cancelling, in display order.
    var noiseCancellingLevels: [HeadsetNoiseLevel] {
        options.compactMap { $0.mode == .noiseCancelling ? $0.level : nil }
    }
}

struct HeadsetEqualizerPreset: Equatable, Identifiable {
    /// The brand's own preset id, sent back unchanged.
    var id: UInt8
    var name: String
}

struct HeadsetEqualizerState: Equatable {
    var presets: [HeadsetEqualizerPreset]
    /// nil until reported. May be an id missing from `presets` (a custom
    /// preset made in the vendor app): show it as "Custom".
    var currentID: UInt8?

    var currentPreset: HeadsetEqualizerPreset? {
        presets.first { $0.id == currentID }
    }
}

/// Which earbud is in an ear, for brands that report it.
struct HeadsetWearState: Equatable {
    var leftInEar: Bool?
    var rightInEar: Bool?
}

/// Everything the UI shows about any headset. A nil feature is hidden, so a
/// control appears only when the headset reported that setting (CLAUDE.md
/// section 1).
struct HeadsetSnapshot: Equatable {
    var brand: HeadsetBrand
    /// The Bluetooth name.
    var deviceName: String
    /// The model, once the headset identified itself (nil = not known).
    var modelName: String?
    var form: HeadsetForm = .earbuds

    var isChannelOpen = false
    var isHandshakeComplete = false
    var isConnecting = false

    var batteries = HeadsetBatteries()
    var noiseControl: HeadsetNoiseControlState?
    var equalizer: HeadsetEqualizerState?
    var wear: HeadsetWearState?
    var firmwareVersion: String?

    var lastError: String?

    init(brand: HeadsetBrand, deviceName: String) {
        self.brand = brand
        self.deviceName = deviceName
    }

    /// The name to show: the model when known, else the Bluetooth name.
    var displayName: String { deviceName.isEmpty ? (modelName ?? "Headphones") : deviceName }
}

// MARK: - Transport

/// How a brand's protocol reaches the headset. The app's IOBluetooth /
/// CoreBluetooth adapters implement `HeadsetTransport` for one of these.
enum HeadsetTransportKind: Equatable {
    /// Bluetooth Classic RFCOMM. Try the SDP service UUIDs in order.
    case rfcomm(serviceUUIDs: [String])
    /// Bluetooth LE GATT: write to one characteristic, get notified on another.
    case gatt(service: String, write: String, notify: String)
}

/// A byte channel to the headset, as a driver sees it. Same shape as
/// `SonyTransport`, so phase 2 can merge them.
protocol HeadsetTransport: AnyObject {
    var isOpen: Bool { get }
    /// Writes one encoded frame. Returns false if the write failed.
    func write(_ bytes: [UInt8]) -> Bool
    /// Starts opening the channel. Report the outcome to the driver with
    /// `transportDidOpen()` / `transportDidFailToOpen(_:)`.
    func openChannel()
}

// MARK: - Timers

protocol HeadsetCancellable {
    func cancel()
}

/// Timers, injectable so tests run without waiting. Same shape as
/// `MDRScheduler`; phase 2 makes one of them a typealias of the other.
protocol HeadsetScheduler {
    func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> HeadsetCancellable
}

private final class HeadsetWorkItem: HeadsetCancellable {
    let item: DispatchWorkItem
    init(_ item: DispatchWorkItem) { self.item = item }
    func cancel() { item.cancel() }
}

/// Runs timers on the main queue, where Bluetooth callbacks are delivered.
struct HeadsetMainQueueScheduler: HeadsetScheduler {
    func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> HeadsetCancellable {
        let item = DispatchWorkItem(block: block)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return HeadsetWorkItem(item)
    }
}

// MARK: - Driver

/// One brand's protocol session for one connected headset. The app's
/// Bluetooth adapter feeds it transport events and bytes; the UI reads
/// `snapshot` and calls the setters. Setters made while the channel is closed
/// are queued (one per kind, newest wins) and sent after the next handshake.
protocol HeadsetDriver: AnyObject {
    var brand: HeadsetBrand { get }
    var transportKind: HeadsetTransportKind { get }
    var snapshot: HeadsetSnapshot { get }

    /// Called after every change to `snapshot`.
    var onSnapshotChange: ((HeadsetSnapshot) -> Void)? { get set }
    /// Called once per Bluetooth connection, when the headset is ready to
    /// announce (the "Connected" HUD).
    var onReady: (() -> Void)? { get set }
    /// Diagnostic trace lines (the Activity page).
    var log: ((String) -> Void)? { get set }

    func transportDidOpen()
    func transportDidFailToOpen(_ message: String)
    func transportDidClose()
    func receive(_ bytes: [UInt8])

    /// Opens the control channel if it's closed. Safe to call repeatedly.
    func ensureChannelOpen()
    func refreshStatus()
    func setNoiseControl(_ selection: HeadsetNoiseSelection)
    func setEqualizerPreset(id: UInt8)
}

// MARK: - Brand detection

/// What the app knows about a connected Bluetooth device before talking to it.
struct HeadsetDeviceInfo: Equatable {
    var name: String
    /// SDP service UUIDs (Classic), uppercase or lowercase.
    var serviceUUIDs: [String] = []
    /// BLE manufacturer-data company identifiers seen in its advertisements.
    var bleCompanyIdentifiers: [UInt16] = []
}

/// Matches a device to a protocol family. SDP UUIDs are the strongest clue
/// (they name the control service itself); BLE company ids come next; the
/// name is the fallback for devices with no cached SDP record.
enum HeadsetBrandDetector {

    enum Evidence: Equatable {
        case serviceUUID(String)
        case bleCompanyIdentifier(UInt16)
        case name
    }

    struct Match: Equatable {
        var brand: HeadsetBrand
        var evidence: Evidence
    }

    /// Sony MDR v2 and v1 (see SonyBluetoothManager).
    static let sonyServiceUUIDs = ["956C7B26-D49A-4BA8-B03F-B17D393CB6E2",
                                   "96CC203E-5068-46AD-B32D-E316F5E069BA"]

    static func detect(_ device: HeadsetDeviceInfo) -> Match? {
        let uuids = Set(device.serviceUUIDs.map { $0.uppercased() })
        for uuid in sonyServiceUUIDs where uuids.contains(uuid) {
            return Match(brand: .sony, evidence: .serviceUUID(uuid))
        }
        // The plain SPP UUID is shared by many brands: never a clue on its own.
        for uuid in OPPOProtocol.vendorServiceUUIDs where uuids.contains(uuid) {
            return Match(brand: .oppoFamily, evidence: .serviceUUID(uuid))
        }
        // Soundcore's vendor service ends in a per-model suffix.
        if let uuid = uuids.sorted().first(where: SoundcoreProtocol.isVendorServiceUUID) {
            return Match(brand: .soundcore, evidence: .serviceUUID(uuid))
        }
        if uuids.contains(NothingProtocol.serviceUUID) {
            return Match(brand: .nothing, evidence: .serviceUUID(NothingProtocol.serviceUUID))
        }
        for company in device.bleCompanyIdentifiers where OPPOProtocol.bleCompanyIdentifiers.contains(company) {
            return Match(brand: .oppoFamily, evidence: .bleCompanyIdentifier(company))
        }
        if OPPOProtocol.nameLooksLikeFamily(device.name) {
            return Match(brand: .oppoFamily, evidence: .name)
        }
        if SoundcoreProtocol.nameLooksLikeSoundcore(device.name) {
            return Match(brand: .soundcore, evidence: .name)
        }
        if NothingProtocol.nameLooksLikeFamily(device.name) {
            return Match(brand: .nothing, evidence: .name)
        }
        if sonyNameLooksLikeHeadset(device.name) {
            return Match(brand: .sony, evidence: .name)
        }
        return nil
    }

    private static func sonyNameLooksLikeHeadset(_ name: String) -> Bool {
        let upper = name.uppercased()
        return ["WH-", "WF-", "LINKBUDS", "MDR-"].contains { upper.hasPrefix($0) }
    }
}
