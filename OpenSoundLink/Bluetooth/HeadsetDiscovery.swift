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
    static let enabledBrands: Set<HeadsetBrand> = [.sony, .oppoFamily, .nothing, .soundcore, .bose, .samsung,
                                                     .xiaomi, .huawei]

    /// Which protocol `device` speaks, or nil if it isn't a headset we support.
    static func match(_ device: IOBluetoothDevice) -> HeadsetBrandDetector.Match? {
        let isAudio = device.deviceClassMajor == audioVideoMajorClass
        let info = HeadsetDeviceInfo(name: device.name ?? "", serviceUUIDs: cachedServiceUUIDs(of: device),
                                     isAudioDevice: isAudio)
        guard let match = HeadsetBrandDetector.detect(info), enabledBrands.contains(match.brand) else { return nil }
        if match.brand == .sony { return match }
        // Other brands only for audio devices: a OnePlus phone or an OPPO
        // laptop has the brand's name but no earbuds' control service.
        guard isAudio else { return nil }
        return match
    }

    /// The control-service UUIDs the detector knows that the device's cached
    /// SDP records list, plus Soundcore's model-specific ones and Samsung's
    /// device-id (and legacy) services.
    static func cachedServiceUUIDs(of device: IOBluetoothDevice) -> [String] {
        let known = HeadsetBrandDetector.knownServiceUUIDs.filter { uuid in
            guard let sdp = RFCOMMTransport.sdpUUID(uuid) else { return false }
            return device.getServiceRecord(for: sdp) != nil
        }
        return known + serviceClassUUIDs(of: device).filter {
            SoundcoreProtocol.isVendorServiceUUID($0) || SamsungProtocol.isDetectionUUID($0)
        }
    }

    /// What a Soundcore driver should try: its vendor services in the cached
    /// SDP records, else plain SPP if listed (SoundcoreProtocol's rule).
    static func soundcoreServiceUUIDs(of device: IOBluetoothDevice) -> [String] {
        var listed = serviceClassUUIDs(of: device)
        if let spp = RFCOMMTransport.sdpUUID(SoundcoreProtocol.serialPortServiceUUID),
           device.getServiceRecord(for: spp) != nil {
            listed.append(SoundcoreProtocol.serialPortServiceUUID)
        }
        return SoundcoreProtocol.serviceCandidates(listed: listed)
    }

    /// Every 128-bit service class UUID (attribute 0x0001) in the device's
    /// cached SDP records, as uppercase strings.
    private static func serviceClassUUIDs(of device: IOBluetoothDevice) -> [String] {
        guard let records = device.services as? [IOBluetoothSDPServiceRecord] else { return [] }
        var result: [String] = []
        for record in records {
            guard let element = record.getAttributeDataElement(serviceClassIDListAttribute),
                  let list = element.getArrayValue() as? [IOBluetoothSDPDataElement] else { continue }
            for item in list {
                // 16- and 32-bit UUIDs are Bluetooth SIG ones, never a vendor's.
                guard let value = item.getUUIDValue() else { continue }
                let bytes = [UInt8](value as Data)
                guard bytes.count == 16 else { continue }
                let uuid = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                                       bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14],
                                       bytes[15])).uuidString
                if !result.contains(uuid) { result.append(uuid) }
            }
        }
        return result
    }

    private static let serviceClassIDListAttribute: BluetoothSDPServiceAttributeID = 0x0001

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
