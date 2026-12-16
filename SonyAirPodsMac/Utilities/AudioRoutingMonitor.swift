//
//  AudioRoutingMonitor.swift
//  SonyAirPodsMac
//
//  Watches CoreAudio's default output device and records whether it is the
//  connected Sony headset (state.isActiveAudioOutput).
//

import Foundation
import CoreAudio
import Combine

final class AudioRoutingMonitor {
    private let state: SonyHeadphoneState
    private var listener: AudioObjectPropertyListenerBlock?
    private var cancellables = Set<AnyCancellable>()

    private var defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    init(state: SonyHeadphoneState) {
        self.state = state
    }

    deinit {
        stop()
    }

    func start() {
        guard listener == nil else { return }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refresh()
        }
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                         &defaultOutputAddress,
                                                         DispatchQueue.main,
                                                         block)
        if status == noErr {
            listener = block
        } else {
            NSLog("[AudioRoutingMonitor] couldn't observe default output (\(status))")
        }

        // Re-evaluate when the headset connects, disconnects or changes.
        Publishers.CombineLatest3(state.$isDeviceConnected, state.$deviceName, state.$deviceAddress)
            .removeDuplicates { $0 == $1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        refresh()
    }

    func stop() {
        cancellables.removeAll()
        if let block = listener {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                   &defaultOutputAddress,
                                                   DispatchQueue.main,
                                                   block)
            listener = nil
        }
    }

    // MARK: Private

    private func refresh() {
        let isSony = state.isDeviceConnected && defaultOutputIsSonyHeadset()
        if state.isActiveAudioOutput != isSony {
            state.isActiveAudioOutput = isSony
        }
    }

    private func defaultOutputIsSonyHeadset() -> Bool {
        guard let deviceID = defaultOutputDevice() else { return false }

        let transport = uint32Property(deviceID, kAudioDevicePropertyTransportType)
        guard transport == kAudioDeviceTransportTypeBluetooth ||
              transport == kAudioDeviceTransportTypeBluetoothLE else { return false }

        // Bluetooth device UIDs embed the MAC address ("AC-80-0A-…:output").
        if let uid = stringProperty(deviceID, kAudioDevicePropertyDeviceUID), !state.deviceAddress.isEmpty {
            let normalize: (String) -> String = {
                $0.uppercased().filter { $0.isHexDigit }
            }
            if normalize(uid).contains(normalize(state.deviceAddress)) { return true }
        }

        if let name = stringProperty(deviceID, kAudioObjectPropertyName), !state.deviceName.isEmpty {
            return name.caseInsensitiveCompare(state.deviceName) == .orderedSame
        }
        return false
    }

    private func defaultOutputDevice() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                                &defaultOutputAddress, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private func uint32Property(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private func stringProperty(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
        guard status == noErr, let string = value?.takeRetainedValue() else { return nil }
        return string as String
    }
}
