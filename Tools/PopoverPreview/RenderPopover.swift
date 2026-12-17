//
//  RenderPopover.swift
//  OpenSoundLink (CI tool, not part of the app)
//
//  Draws the menu bar popover for a few made-up headsets and writes PNGs,
//  so a change to the popover can be seen without a Mac and headphones.
//  render.sh compiles it together with the app's sources (all but the
//  app's entry point); build.yml uploads the pictures as an artifact.
//
//  Usage: RenderPopover <output directory>
//

import AppKit
import SwiftUI

@main
enum RenderPopover {

    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        let output = URL(fileURLWithPath: arguments.count > 1 ? arguments[1] : ".", isDirectory: true)
        NSApplication.shared.setActivationPolicy(.accessory)
        do {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            for sample in Sample.all {
                for dark in [false, true] {
                    let name = "popover-\(sample.name)-\(dark ? "dark" : "light").png"
                    try render(sample, dark: dark, to: output.appendingPathComponent(name))
                    print("wrote \(name)")
                }
            }
        } catch {
            FileHandle.standardError.write(Data("RenderPopover: \(error)\n".utf8))
            exit(1)
        }
    }

    // MARK: Samples

    struct Sample {
        let name: String
        let configure: (HeadsetState, SceneStore) -> Void

        static let all: [Sample] = [
            Sample(name: "sony-overear-playing") { state, scenes in
                var status = sonyStatus(form: .overEar)
                status.battery = BatteryReading(level: 80, isCharging: false)
                status.playbackState = .playing
                status.volume = 18
                connect(state, name: "WH-1000XM5", status: status)
                scenes.saveScene(named: "Commute", from: status)
            },
            Sample(name: "sony-earbuds-paused") { state, _ in
                var status = sonyStatus(form: .earbuds)
                status.leftBattery = BatteryReading(level: 70, isCharging: false)
                status.rightBattery = BatteryReading(level: 65, isCharging: false)
                status.caseBattery = BatteryReading(level: 40, isCharging: true)
                status.soundMode = .ambientSound
                status.ambientLevel = 12
                status.playbackState = .paused
                status.volume = 9
                connect(state, name: "WF-1000XM5", status: status)
            },
            Sample(name: "sony-earbuds-short-name") { state, _ in
                var status = sonyStatus(form: .earbuds)
                status.soundControl = .ambientOnly
                status.soundMode = .off
                status.leftBattery = BatteryReading(level: 100, isCharging: false)
                status.rightBattery = BatteryReading(level: 95, isCharging: false)
                status.caseBattery = BatteryReading(level: 100, isCharging: true)
                status.pairedDevices = nil
                connect(state, name: "WF-C510", status: status)
            },
            Sample(name: "oneplus-long-name") { state, _ in
                let name = "OnePlus Nord Buds 3 Pro"
                state.resetForNewDevice(name: name, address: "00:11:22:33:44:66", brand: .oppoFamily)
                state.isDeviceConnected = true
                var snapshot = HeadsetSnapshot(brand: .oppoFamily, deviceName: name)
                snapshot.isChannelOpen = true
                snapshot.isHandshakeComplete = true
                snapshot.batteries = HeadsetBatteries(left: HeadsetBattery(level: 80), right: HeadsetBattery(level: 75),
                                                      chargingCase: HeadsetBattery(level: 100, isCharging: true))
                snapshot.noiseControl = HeadsetNoiseControlState(
                    options: [.noiseCancelling, .transparency, .off], current: .noiseCancelling)
                snapshot.equalizer = HeadsetEqualizerState(presets: [HeadsetEqualizerPreset(id: 0, name: "Balanced"),
                                                                     HeadsetEqualizerPreset(id: 1, name: "Bass")],
                                                           currentID: 0)
                snapshot.extras = [HeadsetSetting(id: "oppo.gameMode", title: "Game Mode", page: .sound,
                                                  value: .toggle(false))]
                state.apply(snapshot)
            },
            Sample(name: "sony-no-playback") { state, _ in
                var status = sonyStatus(form: .overEar)
                status.battery = BatteryReading(level: 55, isCharging: false)
                connect(state, name: "WH-1000XM4", status: status)
            }
        ]

        static func sonyStatus(form: DeviceForm) -> SonyDeviceStatus {
            var status = SonyDeviceStatus()
            status.form = form
            status.protocolVersion = .v2
            status.isChannelOpen = true
            status.isHandshakeComplete = true
            status.supportsEqualizer = true
            status.supportsDSEE = true
            status.supportsSpeakToChat = true
            status.equalizerPreset = .bright
            status.dseeEnabled = true
            status.pairedDevices = [
                PairedDevice(address: "AA:BB:CC:DD:EE:01", name: "MacBook Pro", isConnected: true, isPlaying: true),
                PairedDevice(address: "AA:BB:CC:DD:EE:02", name: "iPhone", isConnected: true, isPlaying: false)
            ]
            return status
        }

        static func connect(_ state: HeadsetState, name: String, status: SonyDeviceStatus) {
            state.resetForNewDevice(name: name, address: "00:11:22:33:44:55")
            state.isDeviceConnected = true
            state.apply(status)
        }
    }

    // MARK: Drawing

    @MainActor
    static func render(_ sample: Sample, dark: Bool, to url: URL) throws {
        let state = HeadsetState()
        let defaults = UserDefaults(suiteName: "RenderPopover-\(UUID().uuidString)")!
        let scenes = SceneStore(defaults: defaults)
        sample.configure(state, scenes)
        let view = MenuBarPopoverView(state: state, manager: HeadsetController(state: state),
                                      updater: UpdateController(defaults: defaults), scenes: scenes)

        let hosting = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = hosting.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = hosting.appearance
        window.backgroundColor = .windowBackgroundColor
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        window.setFrameOrigin(NSPoint(x: 40, y: 40))
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        let scale: CGFloat = 2
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                            pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw CocoaError(.fileWriteUnknown)
        }
        bitmap.size = size
        // The window's background first: the popover's blur has nothing behind it here.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        hosting.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: size).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: url)
        window.close()
    }
}
