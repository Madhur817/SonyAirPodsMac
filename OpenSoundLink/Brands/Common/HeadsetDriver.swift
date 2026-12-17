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
//  Sony (Brands/Sony), OPPO / OnePlus / realme (Brands/OPPO), Nothing / CMF
//  (Brands/Nothing), Soundcore (Brands/Soundcore), Bose (Brands/Bose) and
//  Samsung Galaxy Buds (Brands/Samsung), Xiaomi / Redmi (Brands/Xiaomi) and
//  Huawei / Honor (Brands/Huawei)
//  implement it; the app's
//  HeadsetController runs whichever the connected device needs.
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
    /// Bose (BMAP).
    case bose
    /// Samsung Galaxy Buds.
    case samsung
    /// Xiaomi and Redmi earbuds (the "MIWEAR" protocol).
    case xiaomi
    /// Huawei FreeBuds / FreeClip / FreeLace and Honor Earbuds.
    case huawei

    var displayName: String {
        switch self {
        case .sony: return "Sony"
        case .oppoFamily: return "OPPO, OnePlus, realme"
        case .soundcore: return "Soundcore"
        case .nothing: return "Nothing, CMF"
        case .bose: return "Bose"
        case .samsung: return "Samsung"
        case .xiaomi: return "Xiaomi, Redmi"
        case .huawei: return "Huawei, Honor"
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

    var title: String {
        switch self {
        case .off: return "Off"
        case .noiseCancelling: return "Noise Cancelling"
        case .transparency: return "Transparency"
        case .adaptive: return "Adaptive"
        }
    }

    /// SF Symbol for the mode's pill.
    var symbolName: String {
        switch self {
        case .off: return "circle.slash"
        case .noiseCancelling: return "person.wave.2.fill"
        case .transparency: return "ear.fill"
        case .adaptive: return "waveform.circle.fill"
        }
    }
}

/// A strength of noise cancelling, for brands that name levels.
enum HeadsetNoiseLevel: String, Equatable, CaseIterable {
    case light
    case medium
    case deep
    /// The buds choose the level (OnePlus "Smart", realme "Intelligent").
    case automatic

    var title: String {
        switch self {
        case .light: return "Light"
        case .medium: return "Medium"
        case .deep: return "Deep"
        case .automatic: return "Auto"
        }
    }
}

/// One choice the UI can offer: a mode, optionally at a level.
struct HeadsetNoiseSelection: Equatable, Hashable {
    var mode: HeadsetNoiseMode
    var level: HeadsetNoiseLevel?

    init(_ mode: HeadsetNoiseMode, level: HeadsetNoiseLevel? = nil) {
        self.mode = mode
        self.level = level
    }

    /// "Noise Cancelling (Deep)".
    var title: String {
        level.map { "\(mode.title) (\($0.title))" } ?? mode.title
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
    /// Band levels the user can set, for brands that have them (nil = none).
    var bands: HeadsetEqualizerBands? = nil

    var currentPreset: HeadsetEqualizerPreset? {
        presets.first { $0.id == currentID }
    }
}

/// An equalizer's adjustable bands: their labels, the range of each and the
/// current values (steps around 0).
struct HeadsetEqualizerBands: Equatable {
    var labels: [String]
    var range: ClosedRange<Int>
    var values: [Int]
}

/// Whether the headset is worn, for brands that report it: per earbud, or
/// on the head for over-ear headsets.
struct HeadsetWearState: Equatable {
    var leftInEar: Bool?
    var rightInEar: Bool?
    /// Over-ear headsets.
    var onHead: Bool? = nil
}

// MARK: - Playback

enum HeadsetPlaybackState: String, Equatable {
    case playing
    case paused
    case stopped
}

/// Media keys a headset can send to the device that is playing.
enum HeadsetPlaybackControl: String, Equatable, CaseIterable {
    case play
    case pause
    case next
    case previous
}

/// A value in a range, e.g. a volume of 0…30.
struct HeadsetLevel: Equatable {
    var value: Int
    var range: ClosedRange<Int>
}

// MARK: - Choices and brand-specific settings

/// One option of a choice (a listening mode, a room size…).
struct HeadsetChoiceOption: Equatable, Hashable, Identifiable {
    /// The brand's own id, stable across launches (scenes store it).
    var id: String
    var title: String
}

/// A pick-one setting, e.g. a listening mode: its options, the current one,
/// the ones that can't be chosen right now, and why the last change failed.
struct HeadsetChoice: Equatable {
    var options: [HeadsetChoiceOption]
    /// nil until reported.
    var currentID: String?
    var unavailableIDs: Set<String> = []
    var error: String? = nil
}

/// Where the main window shows a brand-specific setting.
enum HeadsetSettingsPage: String, Equatable {
    case sound
    case voice
    case controls
    case device
}

/// The value of a brand-specific setting, and how it is shown.
enum HeadsetSettingValue: Equatable {
    /// A switch.
    case toggle(Bool)
    /// A pick-one menu.
    case choice(id: String, options: [HeadsetChoiceOption])
    /// A slider.
    case level(Int, range: ClosedRange<Int>)
    /// A button that starts something (e.g. measuring the fit), with the
    /// progress while it runs (nil = idle).
    case action(progress: String?)
    /// A value to read, e.g. "72 dB".
    case reading(String)
}

/// A setting only one brand has (Sony DSEE, OnePlus game mode, Samsung
/// touch lock…), described generically so the UI can show it without
/// per-brand views. A driver lists the ones the headset reported.
struct HeadsetSetting: Equatable, Identifiable {
    /// Stable, prefixed by the brand ("sony.dsee"). Scenes store values by it.
    var id: String
    var title: String
    var page: HeadsetSettingsPage
    var value: HeadsetSettingValue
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

    /// What is playing on the device the headset listens to, for brands that
    /// have their own playback channel (nil = none: the row is hidden).
    var playback: HeadsetPlaybackState?
    var volume: HeadsetLevel?
    var playbackControls: Set<HeadsetPlaybackControl> = []
    /// A listening mode, spatial audio style or similar (nil = none).
    var soundStyle: HeadsetChoice?
    /// Settings only this brand has, the ones the headset reported.
    var extras: [HeadsetSetting] = []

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

/// A byte channel to the headset, as a driver sees it. The Sony code calls
/// it `SonyTransport` (a typealias).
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

/// Timers, injectable so tests run without waiting. The Sony code calls it
/// `MDRScheduler` (a typealias).
protocol HeadsetScheduler {
    func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> HeadsetCancellable
}

extension DispatchWorkItem: HeadsetCancellable {}

/// Runs timers on the main queue, where Bluetooth callbacks are delivered.
struct HeadsetMainQueueScheduler: HeadsetScheduler {
    func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> HeadsetCancellable {
        let item = DispatchWorkItem(block: block)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return item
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

    // Phase 2 additions. Each has a default below, so a driver that doesn't
    // have the feature needn't mention it.

    /// The adapter is about to open the channel on this SDP service (one of
    /// `transportKind`'s UUIDs). Sony learns a protocol hint from it.
    func transportWillOpen(serviceUUID: String)
    /// The link opened but the headset never sent a byte: the adapter should
    /// try the next service UUID.
    var onSilentLink: (() -> Void)? { get set }
    /// Changes one of `snapshot.extras` (ignored if the headset lacks it).
    func set(settingID: String, value: HeadsetSettingValue)
    func setVolume(_ value: Int)
    /// A media key for the device that is playing.
    func sendMediaKey(_ control: HeadsetPlaybackControl)
    func setSoundStyle(id: String)
}

extension HeadsetDriver {
    func transportWillOpen(serviceUUID: String) {}
    var onSilentLink: (() -> Void)? {
        get { nil }
        set {}
    }
    func set(settingID: String, value: HeadsetSettingValue) {}
    func setVolume(_ value: Int) {}
    func sendMediaKey(_ control: HeadsetPlaybackControl) {}
    func setSoundStyle(id: String) {}
}

// MARK: - Brand detection

/// What the app knows about a connected Bluetooth device before talking to it.
struct HeadsetDeviceInfo: Equatable {
    var name: String
    /// SDP service UUIDs (Classic), uppercase or lowercase.
    var serviceUUIDs: [String] = []
    /// BLE manufacturer-data company identifiers seen in its advertisements.
    var bleCompanyIdentifiers: [UInt16] = []
    /// The Bluetooth device class is Audio/Video (nil = not known).
    var isAudioDevice: Bool? = nil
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

    /// Sony MDR v2 and v1 (SonyServiceUUID).
    static let sonyServiceUUIDs = ["956C7B26-D49A-4BA8-B03F-B17D393CB6E2",
                                   "96CC203E-5068-46AD-B32D-E316F5E069BA"]

    /// Every control-service UUID a rule below looks for, so the app knows
    /// which cached SDP records to check. Add a new brand's here too.
    static var knownServiceUUIDs: [String] {
        sonyServiceUUIDs + OPPOProtocol.vendorServiceUUIDs + [NothingProtocol.serviceUUID]
            + [BoseProtocol.vendorServiceUUID, SamsungProtocol.serviceUUID, XiaomiProtocol.serviceUUID]
    }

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
        // Bose lists its vendor service on every model, though BMAP runs on SPP.
        if uuids.contains(BoseProtocol.vendorServiceUUID) {
            return Match(brand: .bose, evidence: .serviceUUID(BoseProtocol.vendorServiceUUID))
        }
        if let uuid = SamsungProtocol.detectionEvidence(in: uuids) {
            return Match(brand: .samsung, evidence: .serviceUUID(uuid))
        }
        if uuids.contains(XiaomiProtocol.serviceUUID) {
            return Match(brand: .xiaomi, evidence: .serviceUUID(XiaomiProtocol.serviceUUID))
        }
        for company in device.bleCompanyIdentifiers where OPPOProtocol.bleCompanyIdentifiers.contains(company) {
            return Match(brand: .oppoFamily, evidence: .bleCompanyIdentifier(company))
        }
        // Sony's names before the other brands', as before brand detection:
        // a renamed Sony without cached SDP records stays Sony.
        if sonyNameLooksLikeHeadset(device.name, isAudioDevice: device.isAudioDevice == true) {
            return Match(brand: .sony, evidence: .name)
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
        if BoseProtocol.nameLooksLikeBose(device.name) {
            return Match(brand: .bose, evidence: .name)
        }
        if SamsungProtocol.nameLooksLikeGalaxyBuds(device.name), !uuids.contains(SamsungProtocol.legacyServiceUUID) {
            return Match(brand: .samsung, evidence: .name)
        }
        if XiaomiProtocol.nameLooksLikeFamily(device.name) {
            return Match(brand: .xiaomi, evidence: .name)
        }
        // Huawei lists no service of its own (its protocol runs on plain
        // SPP), so its names count only for an audio device.
        if device.isAudioDevice == true, HuaweiProtocol.nameLooksLikeHuawei(device.name) {
            return Match(brand: .huawei, evidence: .name)
        }
        return nil
    }

    /// Sony's model names. The first list is the one the app used before
    /// brand detection (anywhere in the name, so "Anna's WF-C510" matches),
    /// unconditional so no Sony headset that connected before is missed now.
    /// The wider prefixes (older MDR- models, other WH- / WF- names) count
    /// only for an audio device.
    private static func sonyNameLooksLikeHeadset(_ name: String, isAudioDevice: Bool) -> Bool {
        let upper = name.uppercased()
        if ["WH-1000XM", "WF-1000XM", "WH-CH", "WF-C", "LINKBUDS"].contains(where: { upper.contains($0) }) {
            return true
        }
        return isAudioDevice && ["WH-", "WF-", "MDR-"].contains { upper.hasPrefix($0) }
    }
}
