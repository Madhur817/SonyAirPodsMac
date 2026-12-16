//
//  HotkeyManager.swift
//  SonyAirPodsMac
//
//  System-wide hotkey via Carbon's RegisterEventHotKey. Unlike NSEvent
//  global monitors, this needs no Accessibility permission and works while
//  any other app is frontmost.
//

import Foundation
import Carbon.HIToolbox

final class HotkeyManager {
    /// Four-char code 'SONY' identifying our hotkeys.
    private static let signature: OSType = 0x534F_4E59
    private static var nextID: UInt32 = 1

    private let keyCode: UInt32
    private let modifiers: UInt32
    private let handler: () -> Void
    private let hotKeyID: UInt32

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    /// - Parameters:
    ///   - keyCode: Virtual key code, e.g. `UInt32(kVK_ANSI_A)`.
    ///   - modifiers: Carbon modifier mask, e.g. `UInt32(optionKey | cmdKey)`.
    init(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.handler = handler
        self.hotKeyID = HotkeyManager.nextID
        HotkeyManager.nextID += 1
    }

    deinit {
        unregister()
    }

    /// Returns false if the shortcut is already taken by another app.
    @discardableResult
    func register() -> Bool {
        guard hotKeyRef == nil else { return true }

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()

        let installStatus = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event = event, let userData = userData else {
                return OSStatus(eventNotHandledErr)
            }
            var pressed = EventHotKeyID()
            let status = GetEventParameter(event,
                                           EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID),
                                           nil,
                                           MemoryLayout<EventHotKeyID>.size,
                                           nil,
                                           &pressed)
            guard status == noErr else { return status }

            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            guard pressed.signature == HotkeyManager.signature, pressed.id == manager.hotKeyID else {
                return OSStatus(eventNotHandledErr)
            }
            // Carbon dispatches application events on the main thread.
            manager.handler()
            return noErr
        }, 1, &eventType, context, &eventHandlerRef)

        guard installStatus == noErr else { return false }

        let id = EventHotKeyID(signature: HotkeyManager.signature, id: hotKeyID)
        let registerStatus = RegisterEventHotKey(keyCode, modifiers, id,
                                                 GetApplicationEventTarget(), 0, &hotKeyRef)
        if registerStatus != noErr {
            unregister()
            return false
        }
        return true
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }
}
