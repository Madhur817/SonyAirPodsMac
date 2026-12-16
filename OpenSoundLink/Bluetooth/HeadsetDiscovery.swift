//
//  HeadsetDiscovery.swift
//  OpenSoundLink
//
//  Watches Bluetooth connections and decides which connected device to
//  talk to, and in whose protocol: HeadsetBrandDetector reads the device's
//  cached SDP services and its name. A Sony headset is picked exactly as
//  before (its MDR service, or Sony's model names); another brand only when
//  the detector names it and the device is an audio device.
//
//  Main thread only. IOBluetooth notifications hop to main first.
//

import Foundation
import IOBluetooth

final class HeadsetDiscovery: NSObject {

    /// A supported headset connected (or was connected at launch).
    var onConnect: ((IOBluetoothDevice, HeadsetBrandDetector.Match) -> Void)?
    /// The device passed to `watchDisconnect(of:)` disconnected.
    var onDisconnect: ((IOBluetoothDevice) -> Void)?

    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotification: IOBluetoothUserNotification?
    private var watchedDevice: IOBluetoothDevice?

    func start() {
        guard connectNotification == nil else { return }
        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(bluetoothDeviceConnected(_:device:))
        )
    }

    func stop() {
        connectNotification?.unregister()
        connectNotification = nil
        watchDisconnect(of: nil)
    }

    /// Reports when `device` disconnects (nil: stop watching).
    func watchDisconnect(of device: IOBluetoothDevice?) {
        disconnectNotification?.unregister()
        disconnectNotification = nil
        watchedDevice = device
        disconnectNotification = device?.register(
            forDisconnectNotification: self,
            selector: #selector(bluetoothDeviceDisconnected(_:device:))
        )
    }

    /// The first connected device we support: a Sony headset if there is
    /// one (the brand this app has always served), else another brand.
    func firstConnectedHeadset() -> (device: IOBluetoothDevice, match: HeadsetBrandDetector.Match)? {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return nil }
        var other: (device: IOBluetoothDevice, match: HeadsetBrandDetector.Match)?
        for device in paired where device.isConnected() {
            guard let match = Self.match(device) else { continue }
            if match.brand == .sony { return (device, match) }
            if other == nil { other = (device, match) }
        }
        return other
    }

    /// Bluetooth major device class "Audio/Video" (headsets, earbuds, speakers).
    private static let audioVideoMajorClass: BluetoothDeviceClassMajor = 0x04

    /// The brands the app starts a driver for.
    static let enabledBrands: Set<HeadsetBrand> = [.sony, .oppoFamily, .nothing]

    /// Which protocol `device` speaks, or nil if it isn't a headset we support.
    static func match(_ device: IOBluetoothDevice) -> HeadsetBrandDetector.Match? {
        let info = HeadsetDeviceInfo(name: device.name ?? "", serviceUUIDs: cachedServiceUUIDs(of: device))
        guard let match = HeadsetBrandDetector.detect(info), enabledBrands.contains(match.brand) else { return nil }
        if match.brand == .sony { return match }
        // Other brands only for audio devices: a OnePlus phone or an OPPO
        // laptop has the brand's name but no earbuds' control service.
        guard device.deviceClassMajor == audioVideoMajorClass else { return nil }
        return match
    }

    /// The control-service UUIDs the detector knows that the device's cached
    /// SDP records list.
    private static func cachedServiceUUIDs(of device: IOBluetoothDevice) -> [String] {
        HeadsetBrandDetector.knownServiceUUIDs.filter { uuid in
            guard let sdp = RFCOMMTransport.sdpUUID(uuid) else { return false }
            return device.getServiceRecord(for: sdp) != nil
        }
    }

    // MARK: Notifications

    @objc private func bluetoothDeviceConnected(_ notification: IOBluetoothUserNotification,
                                                device: IOBluetoothDevice) {
        onMain { [weak self] in
            guard let self = self, let match = Self.match(device) else { return }
            self.onConnect?(device, match)
        }
    }

    @objc private func bluetoothDeviceDisconnected(_ notification: IOBluetoothUserNotification,
                                                   device: IOBluetoothDevice) {
        onMain { [weak self] in
            guard let self = self, device == self.watchedDevice else { return }
            self.onDisconnect?(device)
        }
    }

    /// Runs `body` on the main thread: inline if already there, else async.
    private func onMain(_ body: @escaping () -> Void) {
        if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
    }
}
