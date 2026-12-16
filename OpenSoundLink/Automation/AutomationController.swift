//
//  AutomationController.swift
//  OpenSoundLink
//
//  Runs the scene rules and the other ways to drive the app from outside:
//  the scene shortcut, the URL scheme and the Shortcuts actions. It watches
//  the frontmost app, the clock, the headset's connection and its settings,
//  feeds them to SceneAutomationEngine (SceneAutomation.swift, where the
//  decisions are made and tested), and applies what it returns through
//  HeadsetController.applyScene(_:). Automatic changes show no HUD.
//
//  Main thread only.
//

import AppKit
import Combine

@MainActor
final class AutomationController: ObservableObject {

    /// For the Shortcuts actions, which the system creates on its own.
    private(set) static weak var shared: AutomationController?

    @Published private(set) var ruleList: SceneRuleList

    let state: HeadsetState
    let manager: HeadsetController
    let scenes: SceneStore

    private var engine: SceneAutomationEngine
    private let defaults: UserDefaults
    private var cancellables = Set<AnyCancellable>()
    private var lastClockCheck = Date()
    private var lastCycledSceneID: UUID?
    private var frontmostBundleID: String?
    private var isStarted = false

    init(state: HeadsetState, manager: HeadsetController, scenes: SceneStore,
         defaults: UserDefaults = .standard) {
        self.state = state
        self.manager = manager
        self.scenes = scenes
        self.defaults = defaults
        let list = SceneRuleList.load(from: defaults)
        ruleList = list
        engine = SceneAutomationEngine(rules: list.rules)
        Self.shared = self
    }

    var rules: [SceneRule] { ruleList.rules }

    // MARK: Editing

    func saveRule(_ rule: SceneRule) { edit { $0.save(rule) } }
    func setRule(_ id: UUID, enabled: Bool) { edit { $0.setEnabled(id, enabled) } }
    func deleteRule(_ id: UUID) { edit { $0.remove(id) } }

    private func edit(_ change: (inout SceneRuleList) -> Void) {
        var copy = ruleList
        change(&copy)
        guard copy != ruleList else { return }
        ruleList = copy
        engine.rules = copy.rules
        copy.save(to: defaults)
    }

    // MARK: Watching

    func start() {
        guard !isStarted else { return }
        isStarted = true
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                self?.frontmostAppChanged(to: app?.bundleIdentifier)
            }
            .store(in: &cancellables)

        // Schedules: a tick every 30 s, and right after the Mac wakes.
        Timer.publish(every: 30, tolerance: 5, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.checkClock() }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.checkClock() }
            .store(in: &cancellables)

        state.$isDeviceConnected
            .removeDuplicates()
            .filter { !$0 }
            .sink { [weak self] _ in self?.engine.headsetDisconnected() }
            .store(in: &cancellables)
        // A Sony headset's settings come from its full status, other brands'
        // from the brand-neutral snapshot (HeadsetState.sceneHeadset).
        state.$status
            .sink { [weak self] status in
                guard let self = self, self.state.isSony else { return }
                self.engine.statusChanged(status, now: Date())
            }
            .store(in: &cancellables)
        state.$snapshot
            .sink { [weak self] snapshot in
                guard let self = self, !self.state.isSony else { return }
                self.engine.statusChanged(snapshot, now: Date())
            }
            .store(in: &cancellables)
    }

    /// The headset finished connecting (the moment the "Connected" HUD is due).
    func headsetReady() {
        guard let status = currentStatus else { return }
        let toApply = engine.headsetReady(address: state.deviceAddress, name: state.deviceName, status: status,
                                          scenes: scenes.scenes, frontmostApp: frontmostBundleID, now: Date())
        apply(toApply, reason: "headphones connected")
    }

    private func frontmostAppChanged(to bundleID: String?) {
        // Opening the popover or the window brings this app to the front;
        // that isn't leaving the app the rule is about.
        if let bundleID = bundleID, bundleID == Bundle.main.bundleIdentifier { return }
        frontmostBundleID = bundleID
        let toApply = engine.frontmostAppChanged(to: bundleID, status: currentStatus, scenes: scenes.scenes,
                                                 now: Date())
        apply(toApply, reason: "\(bundleID ?? "no app") in front")
    }

    private func checkClock() {
        let now = Date()
        defer { lastClockCheck = now }
        let toApply = engine.clockAdvanced(from: lastClockCheck, to: now, calendar: .current,
                                           status: currentStatus, scenes: scenes.scenes)
        apply(toApply, reason: "schedule")
    }

    /// The headset's settings, once it has reported them; nil without one.
    private var currentStatus: SceneHeadset? {
        guard state.isDeviceConnected, state.hasReportedSettings else { return nil }
        return state.sceneHeadset
    }

    private func apply(_ toApply: [SoundScene], reason: String) {
        for scene in toApply {
            DiagnosticLog.shared.log("automation (\(reason)): scene \"\(scene.name)\"")
            manager.applyScene(scene)
        }
    }

    // MARK: Commands (shortcut, URL scheme, Shortcuts)

    /// The scene shortcut: applies the next saved scene. Returns it, or nil
    /// if no headset is connected or no scene applies to it.
    @discardableResult
    func cycleScene() -> SoundScene? {
        guard let status = currentStatus,
              let scene = scenes.library.sceneToCycle(from: status, lastCycled: lastCycledSceneID) else { return nil }
        lastCycledSceneID = scene.id
        engine.manualChange()
        manager.applyScene(scene)
        return scene
    }

    /// Handles a URL in the app's scheme. Returns false if it isn't one.
    @discardableResult
    func handle(url: URL) -> Bool {
        guard let command = Self.schemes.lazy.compactMap({ AutomationCommand(url: url, scheme: $0) }).first else {
            DiagnosticLog.shared.log("url: ignored \(url.absoluteString.prefix(200))")
            return false
        }
        switch perform(command) {
        case .success(let message):
            DiagnosticLog.shared.log("url: \(message)")
        case .failure(let error):
            DiagnosticLog.shared.log("url: \(error.message)")
            NSSound.beep()
        }
        return true
    }

    /// The lowercased app name, plus whatever Info.plist registers.
    static var schemes: [String] {
        var list = [AppInfo.name.lowercased()]
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        for type in types {
            for scheme in type["CFBundleURLSchemes"] as? [String] ?? [] where !list.contains(scheme.lowercased()) {
                list.append(scheme.lowercased())
            }
        }
        return list
    }

    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Carries out a command from a URL or a Shortcuts action. Changes go
    /// through the session, so they wait while the control channel reopens.
    func perform(_ command: AutomationCommand) -> Result<String, Failure> {
        guard let status = currentStatus else {
            return .failure(Failure(message: state.isDeviceConnected
                ? "The headphones are still connecting. Try again in a moment."
                : "No headphones are connected."))
        }
        switch command {
        case .applyScene(let name):
            guard let scene = scenes.library.scene(named: name) else {
                return .failure(Failure(message: "There's no scene named “\(name)”."))
            }
            guard status.canApply(scene) else {
                return .failure(Failure(message: "Nothing in “\(scene.name)” applies to these headphones."))
            }
            engine.manualChange()
            manager.applyScene(scene)
            lastCycledSceneID = scene.id
            return .success("Applied “\(scene.name)”.")
        case .nextScene:
            guard let scene = cycleScene() else {
                return .failure(Failure(message: "No saved scene applies to these headphones."))
            }
            return .success("Applied “\(scene.name)”.")
        case .setSoundMode(let mode) where !state.isSony:
            // Other brands: the same mode in brand-neutral terms (Ambient
            // Sound is transparency), at the first level the headset offers.
            let wanted = mode.headsetSelection
            guard let target = state.snapshot.noiseControl?.options.first(where: { $0.mode == wanted.mode }) else {
                return .failure(Failure(message: "These headphones don't have \(wanted.mode.title)."))
            }
            engine.manualChange()
            manager.ensureControlChannel()
            manager.setNoiseControl(target)
            return .success("Sound mode: \(target.mode.title).")
        case .setSoundMode(let mode):
            guard state.status.soundControl.supportedModes.contains(mode) else {
                return .failure(Failure(message: "These headphones don't have \(mode.displayName)."))
            }
            engine.manualChange()
            manager.ensureControlChannel()
            manager.setSoundMode(mode)
            return .success("Sound mode: \(mode.displayName).")
        case .nextSoundMode where !state.isSony:
            manager.ensureControlChannel()
            guard let selection = manager.cycleNoiseControl() else {
                return .failure(Failure(message: "These headphones have no sound modes to switch."))
            }
            engine.manualChange()
            return .success("Sound mode: \(selection.mode.title).")
        case .nextSoundMode:
            manager.ensureControlChannel()
            guard let mode = manager.cycleSoundMode() else {
                return .failure(Failure(message: "These headphones have no sound modes to switch."))
            }
            engine.manualChange()
            return .success("Sound mode: \(mode.displayName).")
        case .setAmbientLevel(let level):
            let status = state.status
            guard state.isSony, status.soundControl.supportedModes.contains(.ambientSound) else {
                return .failure(Failure(message: "These headphones don't have Ambient Sound."))
            }
            engine.manualChange()
            manager.ensureControlChannel()
            manager.setAmbientLevel(level)
            if status.soundMode != .ambientSound { manager.setSoundMode(.ambientSound) }
            return .success("Ambient Sound, level \(level).")
        }
    }

    /// For Shortcuts, which may launch the app: waits up to `timeout` for a
    /// headset to connect and report its settings.
    func waitForHeadset(timeout: TimeInterval = 6) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while currentStatus == nil && Date() < deadline {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return currentStatus != nil
    }
}
