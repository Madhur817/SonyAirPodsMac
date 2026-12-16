//
//  SceneStore.swift
//  OpenSoundLink
//
//  The saved scenes, shared by the main window's Scenes page and the menu
//  bar popover, and kept in UserDefaults. The editing and storage rules are
//  in SceneLibrary (SoundScene.swift); applying a scene goes through
//  SonyBluetoothManager.applyScene(_:).
//
//  Main thread only, like SonyHeadphoneState.
//

import Foundation
import Combine

final class SceneStore: ObservableObject {

    @Published private(set) var library: SceneLibrary
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        library = SceneLibrary.load(from: defaults)
    }

    var scenes: [SoundScene] { library.scenes }
    var suggestedName: String { library.suggestedName }

    /// Saves what the headset reports as a new scene. nil if the name is
    /// blank or there's nothing to save.
    @discardableResult
    func saveScene(named name: String, from status: SonyDeviceStatus) -> SoundScene? {
        edit { $0.add(named: name, capturing: status) }
    }

    func updateScene(_ id: UUID, from status: SonyDeviceStatus) {
        edit { $0.update(id, capturing: status) }
    }

    func renameScene(_ id: UUID, to name: String) {
        edit { $0.rename(id, to: name) }
    }

    func deleteScene(_ id: UUID) {
        edit { $0.remove(id) }
    }

    /// Changes the library and stores it if anything changed.
    @discardableResult
    private func edit<Value>(_ change: (inout SceneLibrary) -> Value) -> Value {
        var copy = library
        let result = change(&copy)
        if copy != library {
            library = copy
            copy.save(to: defaults)
        }
        return result
    }
}
