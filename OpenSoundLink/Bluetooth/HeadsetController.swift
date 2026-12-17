//
//  HeadsetController.swift
//  OpenSoundLink
//
//  The app's one way to the connected headset, for every brand. Discovery
//  (HeadsetDiscovery) picks the device and its brand; the controller starts
//  that brand's driver (SonyDeviceSession, OPPODeviceSession…) on an RFCOMM
//  transport, mirrors the driver's state into HeadsetState for the UI, and
//  forwards what the UI asks for. All protocol logic lives in the drivers,
//  testable without Bluetooth.
//
//  The Sony setters (DSEE, Speak-to-Chat, buttons, multipoint…) go straight
//  to the Sony session, as before; for other brands they do nothing. The
//  brand-neutral ones (noise control, EQ preset, extras, scenes) go to
//  whichever driver is running.
//
//  Main thread only.
//

import Foundation
import IOBluetooth

final class HeadsetController: NSObject {

    // MARK: Callbacks (main thread)

    /// A supported headset connected and its first status is in (or timed out):
    /// time to show the connection HUD.
    var onDeviceReady: (() -> Void)?
    /// The headset disconnected.
    var onDeviceDisconnected: (() -> Void)?

    // MARK: State

    let state: HeadsetState
    private let discovery = HeadsetDiscovery()

    private var device: IOBluetoothDevice?
    private var transport: RFCOMMTransport?
    /// The running driver, whatever its brand.
    private(set) var activeDriver: HeadsetDriver?
    /// The same driver when it's Sony's, for the Sony-only controls.
    private var session: SonyDeviceSession?
    private var detectionEvidence: HeadsetBrandDetector.Evidence?

    // MARK: Init

    init(state: HeadsetState) {
        self.state = state
        super.init()
        discovery.onConnect = { [weak self] device, match in
            guard let self = self else { return }
            // A Sony headset takes over from another brand's (the app's
            // first brand keeps working as it always has).
            if self.device == nil || (match.brand == .sony && self.state.brand != .sony) {
                self.attach(device, match: match)
            }
        }
        discovery.onDisconnect = { [weak self] device in
            guard let self = self, device == self.device else { return }
            self.log("device disconnected")
            self.detach()
            self.state.markDisconnected()
            self.onDeviceDisconnected?()
            // Another supported device may still be connected.
            self.attachToFirstConnectedHeadset()
        }
    }

    deinit {
        stop()
    }

    // MARK: Lifecycle

    func start() {
        discovery.start()
        // Pick up a headset that was already connected when the app launched.
        attachToFirstConnectedHeadset()
    }

    func stop() {
        discovery.stop()
        detach()
    }

    // MARK: Public API, every brand (main thread)

    /// Opens the control channel if the headset closed it while idle. Call
    /// when the popover opens or before any user-triggered command.
    func ensureControlChannel() {
        transport?.restartReconnectSeries()
        activeDriver?.ensureChannelOpen()
    }

    func refreshStatus() { activeDriver?.refreshStatus() }

    /// Any brand's noise-control mode (and level).
    func setNoiseControl(_ selection: HeadsetNoiseSelection) { activeDriver?.setNoiseControl(selection) }

    /// Advances to the next noise-control mode (levels skipped): Noise
    /// Cancelling → Ambient → Off on Sony. Returns the new mode, or nil if no
    /// supported headset is connected or it has no modes to switch.
    @discardableResult
    func cycleNoiseControl() -> HeadsetNoiseSelection? {
        guard state.isDeviceConnected, let driver = activeDriver else { return nil }
        if let session = session { return session.cycleSoundMode()?.headsetSelection }
        guard let control = driver.snapshot.noiseControl,
              let next = Self.nextSelection(after: control.current, in: control) else { return nil }
        driver.setNoiseControl(next)
        return next
    }

    /// The mode after `current` in the driver's order, at the first level it
    /// offers for that mode. nil if there's nothing to switch to.
    static func nextSelection(after current: HeadsetNoiseSelection?,
                              in control: HeadsetNoiseControlState) -> HeadsetNoiseSelection? {
        let modes = control.modes
        guard modes.count > 1 || current == nil, !modes.isEmpty else { return nil }
        let index = current.flatMap { modes.firstIndex(of: $0.mode) }
        let mode = modes[index.map { ($0 + 1) % modes.count } ?? 0]
        return control.options.first { $0.mode == mode }
    }

    /// Any preset the headset reported, including ones `SonyEQPreset` lacks.
    func setEqualizerPreset(id: UInt8) { activeDriver?.setEqualizerPreset(id: id) }

    /// A brand-specific setting from `state.snapshot.extras`.
    func set(settingID: String, value: HeadsetSettingValue) { activeDriver?.set(settingID: settingID, value: value) }

    func setSoundStyle(id: String) { activeDriver?.setSoundStyle(id: id) }
    func sendMediaKey(_ control: HeadsetPlaybackControl) { activeDriver?.sendMediaKey(control) }

    /// Sends the settings of `scene` this headset has and skips the rest.
    /// Does nothing without a headset; while the control channel reconnects
    /// the changes wait in the driver's queue, like the setters.
    func applyScene(_ scene: SoundScene) {
        guard state.isDeviceConnected, let driver = activeDriver else { return }
        ensureControlChannel()
        if let session = session {
            session.apply(scene)
        } else {
            scene.apply(to: driver)
        }
    }

    // MARK: Sony (the Sony session's own setters; nothing on other brands)

    func setSoundMode(_ mode: SoundMode) { session?.setSoundMode(mode) }

    /// Advances Noise Cancelling -> Ambient -> Off. Returns the new mode, or
    /// nil if no supported Sony headset is connected.
    @discardableResult
    func cycleSoundMode() -> SoundMode? {
        guard state.isDeviceConnected, let session = session else { return nil }
        return session.cycleSoundMode()
    }

    func setAmbientLevel(_ level: Int) { session?.setAmbientLevel(level) }
    func setFocusOnVoice(_ enabled: Bool) { session?.setFocusOnVoice(enabled) }
    func setDSEE(_ enabled: Bool) { session?.setDSEE(enabled) }
    func setSpeakToChat(_ enabled: Bool) { session?.setSpeakToChat(enabled) }
    func setEqualizer(_ preset: SonyEQPreset) { session?.setEqualizer(preset) }

    func setEqualizerBands(_ bands: [Int], clearBass: Int?) { session?.setEqualizerBands(bands, clearBass: clearBass) }
    func setConnectionPriority(_ value: ConnectionPriority) { session?.setConnectionPriority(value) }
    func setSpeakToChatOptions(_ options: SpeakToChatOptions) { session?.setSpeakToChatOptions(options) }

    // Device settings
    func setAutoPowerOff(_ id: UInt8) { session?.setAutoPowerOff(id) }
    func setAutoPause(_ enabled: Bool) { session?.setAutoPause(enabled) }
    func setVoiceGuidance(_ enabled: Bool) { session?.setVoiceGuidance(enabled) }
    func setVoiceGuidanceVolume(_ value: Int) { session?.setVoiceGuidanceVolume(value) }
    func setGeneralSetting(slot: UInt8, value: Bool) { session?.setGeneralSetting(slot: slot, value: value) }
    func setPairingMode(_ enabled: Bool) { session?.setPairingMode(enabled) }
    func powerOff() { session?.powerOff() }
    func forgetPairedDevice(_ address: String) { session?.forgetPairedDevice(address) }

    /// Multipoint: switch audio back to this Mac when another device takes it.
    /// Persisted; applied to every session.
    var pinPlaybackToThisMac: Bool {
        get { UserDefaults.standard.bool(forKey: Self.pinKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.pinKey)
            session?.pinPlaybackToLocalDevice = newValue
        }
    }
    private static let pinKey = "pinPlaybackToThisMac"

    // Button controls
    func setButtonFunctions(_ assignment: ButtonAssignment) { session?.setButtonFunctions(assignment) }
    func setAmbientButtonCycle(_ cycle: AmbientButtonCycle) { session?.setAmbientButtonCycle(cycle) }
    func setTouchSensor(_ enabled: Bool) { session?.setTouchSensor(enabled) }

    // Adaptive sound, NC Optimizer, listening mode, playback
    func selectAmbientSound(adaptive: Bool) { session?.selectAmbientSound(adaptive: adaptive) }
    func setAdaptiveSensitivity(_ sensitivity: AdaptiveSensitivity) { session?.setAdaptiveSensitivity(sensitivity) }
    func startNCOptimizer() { session?.startNCOptimizer() }
    func cancelNCOptimizer() { session?.cancelNCOptimizer() }
    func setListeningMode(_ mode: ListeningMode) { session?.setListeningMode(mode) }
    func setBackgroundMusicRoom(_ room: BGMRoomSize) { session?.setBackgroundMusicRoom(room) }
    func setVolume(_ volume: Int) { activeDriver?.setVolume(volume) }
    func sendPlaybackControl(_ control: PlaybackControl) { session?.sendPlaybackControl(control) }
    /// Sound pressure, playback and volume, while a page showing them is open.
    func refreshLiveReadings() { session?.refreshLiveReadings() }

    // Multipoint
    func switchPlaybackSource(to address: String) { session?.switchPlaybackSource(to: address) }
    func connectPairedDevice(_ address: String) { session?.connectPairedDevice(address) }
    func disconnectPairedDevice(_ address: String) { session?.disconnectPairedDevice(address) }

    // MARK: Diagnostics

    /// Snapshot of the connection plus the recent packet trace, for bug reports.
    func diagnosticsReport() -> String {
        let info = Bundle.main.infoDictionary
        let appVersion = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        let device = state.deviceName.isEmpty ? "none" : state.deviceName
        let battery = "Battery: single=\(describe(state.battery)) L=\(describe(state.leftBattery)) "
            + "R=\(describe(state.rightBattery)) case=\(describe(state.caseBattery))"
        var header: [String] = []
        header.append("\(AppInfo.name) \(appVersion) on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        header.append("Device: \(device)  connected: \(state.isDeviceConnected)")
        if activeDriver != nil {
            header.append("Brand: \(state.brand.displayName)" + (detectionEvidence.map { "  detected by: \($0)" } ?? "")
                          + (state.snapshot.modelName.map { "  model: \($0)" } ?? ""))
        }
        if let session = session {
            header.append(session.diagnosticsSummary)
            header.append("UI state: mode=\(state.soundMode.rawValue) ambient=\(state.ambientLevel) voice=\(state.focusOnVoice)")
        } else if activeDriver != nil {
            let snapshot = state.snapshot
            let noise = snapshot.noiseControl?.current.map { $0.mode.rawValue + ($0.level.map { "/\($0.rawValue)" } ?? "") }
            header.append("Channel open: \(snapshot.isChannelOpen)  handshake: \(snapshot.isHandshakeComplete)"
                          + "  firmware: \(snapshot.firmwareVersion ?? "?")")
            header.append("UI state: noise=\(noise ?? "-") eq=\(snapshot.equalizer?.currentID.map { String($0) } ?? "-")")
        } else {
            header.append("No session")
        }
        header.append(battery)
        if session != nil { header.append(controlsSummary()) }
        header.append("RFCOMM candidates: " + (transport?.candidatesDescription ?? ""))
        if let error = state.lastError { header.append("Last error: \(error)") }
        return header.joined(separator: "\n") + "\n\n--- trace (TX = Mac to headset, RX = headset to Mac) ---\n"
            + DiagnosticLog.shared.text
    }

    private func controlsSummary() -> String {
        var buttons = "-"
        if let b = state.buttonFunctions { buttons = b.left.rawValue + "/" + b.right.rawValue }
        var ambient = "-"
        if let c = state.ambientButtonCycle { ambient = String(describing: c) }
        var touch = "-"
        if let t = state.touchSensorEnabled { touch = String(t) }
        var paired = "-"
        if let d = state.pairedDevices { paired = String(d.count) }
        return "Controls: buttons=" + buttons + " ambientButton=" + ambient
            + " touch=" + touch + " pairedDevices=" + paired
    }

    private func describe(_ reading: BatteryReading?) -> String {
        guard let r = reading else { return "-" }
        return "\(r.level)%\(r.isCharging ? "+" : "")"
    }

    // MARK: Attaching

    private func attachToFirstConnectedHeadset() {
        guard device == nil, let found = discovery.firstConnectedHeadset() else { return }
        attach(found.device, match: found.match)
    }

    private func attach(_ newDevice: IOBluetoothDevice, match: HeadsetBrandDetector.Match) {
        detach()
        device = newDevice
        discovery.watchDisconnect(of: newDevice)
        detectionEvidence = match.evidence

        let name = newDevice.name ?? "Headphones"
        state.resetForNewDevice(name: name, address: newDevice.addressString ?? "", brand: match.brand)
        state.isDeviceConnected = true
        log("attached \(name)" + (match.brand == .sony ? "" : " (\(match.brand.displayName), by \(match.evidence))"))

        switch match.brand {
        case .sony:
            attachSony(newDevice, name: name)
        case .oppoFamily:
            let transport = makeTransport(newDevice, service: RFCOMMTransport.Service(
                uuids: OPPOProtocol.vendorServiceUUIDs + [OPPOProtocol.serialPortServiceUUID],
                name: "OPPO",
                missingMessage: "These earbuds don't expose the HeyMelody control service.",
                noAnswerMessage: "The earbuds didn't answer. If HeyMelody or realme Link is open on your phone, close it."))
            let driver = OPPODeviceSession(deviceName: name, transport: transport, timing: .live)
            driver.onSilentLink = { [weak transport] in transport?.tryNextService() }
            startDriver(driver, transport: transport)
        case .nothing:
            let transport = makeTransport(newDevice, service: RFCOMMTransport.Service(
                uuids: [NothingProtocol.serviceUUID],
                name: "Nothing",
                missingMessage: "These earbuds don't expose the Nothing X control service.",
                noAnswerMessage: "The earbuds didn't answer. If Nothing X is open on your phone, close it."))
            startDriver(NothingDeviceSession(deviceName: name, transport: transport, timing: .live), transport: transport)
        case .samsung:
            // Buds2 and later: Samsung's service; Buds+, Live and Pro: plain SPP.
            let transport = makeTransport(newDevice, service: RFCOMMTransport.Service(
                uuids: SamsungProtocol.serviceCandidates,
                name: "Samsung",
                missingMessage: "These earbuds don't expose the Galaxy Buds control service.",
                noAnswerMessage: "The earbuds didn't answer. If Galaxy Wearable is open on your phone, close it."))
            let driver = SamsungDeviceSession(deviceName: name,
                                              serviceUUIDs: HeadsetDiscovery.cachedServiceUUIDs(of: newDevice),
                                              transport: transport, timing: .live)
            driver.onSilentLink = { [weak transport] in transport?.tryNextService() }
            startDriver(driver, transport: transport)
        case .soundcore:
            // The vendor service's UUID ends in a model suffix, so it's read
            // from the device's SDP records (again after a query).
            let listed = HeadsetDiscovery.soundcoreServiceUUIDs(of: newDevice)
            let transport = makeTransport(newDevice, service: RFCOMMTransport.Service(
                uuids: listed,
                resolveUUIDs: { HeadsetDiscovery.soundcoreServiceUUIDs(of: $0) },
                name: "Soundcore",
                missingMessage: "These earbuds don't expose the Soundcore control service.",
                noAnswerMessage: "The earbuds didn't answer. If the Soundcore app is open on your phone, close it."))
            let driver = SoundcoreDeviceSession(deviceName: name,
                                                serviceUUIDs: HeadsetDiscovery.cachedServiceUUIDs(of: newDevice),
                                                transport: transport, timing: .live)
            startDriver(driver, transport: transport)
        case .bose:
            // BMAP runs on the SPP service, not on Bose's vendor service.
            let transport = makeTransport(newDevice, service: RFCOMMTransport.Service(
                uuids: [BoseProtocol.serialPortServiceUUID],
                name: "BMAP",
                missingMessage: "These headphones don't expose Bose's control service.",
                noAnswerMessage: "The headphones didn't answer. If the Bose app is open on your phone, close it."))
            let driver = BoseDeviceSession(deviceName: name, transport: transport, timing: .live)
            driver.onSilentLink = { [weak transport] in transport?.tryNextService() }
            startDriver(driver, transport: transport)
        case .xiaomi:
            // The MIWEAR service's RFCOMM channel differs by model, so it's
            // found through SDP.
            let transport = makeTransport(newDevice, service: RFCOMMTransport.Service(
                uuids: [XiaomiProtocol.serviceUUID],
                name: "Xiaomi",
                missingMessage: "These earbuds don't expose Xiaomi's control service.",
                noAnswerMessage: "The earbuds didn't answer. If the Xiaomi Earbuds app is open on your phone, close it."))
            startDriver(XiaomiDeviceSession(deviceName: name, transport: transport, timing: .live), transport: transport)
        case .huawei:
            // Huawei and Honor buds answer on their SPP service; there is no vendor service.
            let transport = makeTransport(newDevice, service: RFCOMMTransport.Service(
                uuids: [HuaweiProtocol.serialPortServiceUUID],
                name: "Huawei",
                missingMessage: "These earbuds don't expose a serial port control service.",
                noAnswerMessage: "The earbuds didn't answer. If AI Life or Honor's app is open on your phone, close it."))
            let driver = HuaweiDeviceSession(deviceName: name, transport: transport, timing: .live)
            driver.onSilentLink = { [weak transport] in transport?.tryNextService() }
            startDriver(driver, transport: transport)
        }
    }

    /// Sony, exactly as before the brand-neutral split: the session's full
    /// status goes into the Sony fields of `state`.
    private func attachSony(_ device: IOBluetoothDevice, name: String) {
        let transport = makeTransport(device, service: RFCOMMTransport.Service(
            uuids: [SonyServiceUUID.mdrV2, SonyServiceUUID.mdrV1],
            name: "MDR",
            missingMessage: "This device doesn't expose Sony's control service.",
            noAnswerMessage: "The headset didn't answer. If the Sony app is open on your phone, close it."))
        let session = SonyDeviceSession(deviceName: name, transport: transport, timing: .live)
        transport.driver = session
        session.localAddress = IOBluetoothHostController.default()?.addressAsString()
        state.localDeviceAddress = session.localAddress
        session.log = { DiagnosticLog.shared.log($0) }
        session.onStatusChange = { [weak self] status in self?.state.apply(status) }
        session.onReady = { [weak self] in self?.driverReady() }
        session.pinPlaybackToLocalDevice = pinPlaybackToThisMac
        self.session = session
        activeDriver = session
        state.apply(session.status)

        session.refreshStatus()
    }

    /// Any other brand: the brand-neutral snapshot fills `state`.
    private func startDriver(_ driver: HeadsetDriver, transport: RFCOMMTransport) {
        transport.driver = driver
        driver.log = { DiagnosticLog.shared.log($0) }
        driver.onSnapshotChange = { [weak self] snapshot in self?.state.apply(snapshot) }
        driver.onReady = { [weak self] in self?.driverReady() }
        activeDriver = driver
        state.apply(driver.snapshot)

        driver.refreshStatus()
    }

    private func makeTransport(_ device: IOBluetoothDevice, service: RFCOMMTransport.Service) -> RFCOMMTransport {
        let transport = RFCOMMTransport(device: device, service: service)
        transport.onChannelClosed = { [weak self] stillConnected in
            self?.state.isDeviceConnected = stillConnected
        }
        self.transport = transport
        return transport
    }

    private func driverReady() {
        guard state.isDeviceConnected, state.isHandshakeComplete else { return }
        onDeviceReady?()
    }

    private func detach() {
        discovery.watchDisconnect(of: nil)
        transport?.close()
        transport = nil
        device = nil
        session = nil
        activeDriver = nil
        detectionEvidence = nil
    }

    private func log(_ message: String) {
        DiagnosticLog.shared.log(message)
    }
}
