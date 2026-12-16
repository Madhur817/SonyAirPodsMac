//
//  ConnectionHUDView.swift
//  OpenSoundLink
//
//  The floating AirPods-style banner shown on connect and on mode changes.
//  Hosted in a borderless, non-activating NSPanel by ConnectionHUDController
//  (AppDelegate.swift).
//

import SwiftUI

enum HUDReason: Equatable {
    case connected
    case modeChanged
    /// The scene shortcut applied this scene.
    case sceneApplied(String)

    var title: String {
        switch self {
        case .connected: return "Connected"
        case .modeChanged: return "Sound Mode"
        case .sceneApplied: return "Scene"
        }
    }
}

struct ConnectionHUDView: View {
    @ObservedObject var state: HeadsetState
    let reason: HUDReason

    static let size = CGSize(width: 340, height: 92)

    var body: some View {
        HStack(spacing: 14) {
            if state.deviceForm == .earbuds {
                Image(systemName: "earbuds")
                    .font(.system(size: 26))
                    .frame(width: 34)
            } else {
                BatteryRing(reading: state.primaryBattery,
                            symbolName: state.deviceForm.symbolName,
                            diameter: 56)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(reason.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(state.deviceName.isEmpty ? "Headphones" : state.deviceName)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if case .sceneApplied(let name) = reason {
                    Label(name, systemImage: "theatermasks")
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .foregroundStyle(Color.accentColor)
                } else if let mode = state.noiseModeDisplay {
                HStack(spacing: 5) {
                    Image(systemName: mode.symbolName)
                        .font(.system(size: 11, weight: .semibold))
                    Text(mode.title)
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(reason == .modeChanged ? Color.accentColor : Color.secondary)
                }
            }

            Spacer(minLength: 0)

            if state.deviceForm == .earbuds {
                HStack(spacing: 8) {
                    EarbudBatteryCell(label: "L", symbolName: nil, reading: state.leftBattery, diameter: 34)
                    EarbudBatteryCell(label: "R", symbolName: nil, reading: state.rightBattery, diameter: 34)
                    EarbudBatteryCell(label: "Case", symbolName: nil, reading: state.caseBattery, diameter: 34)
                }
            } else if let battery = state.primaryBattery {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(battery.level)%")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    if battery.isCharging {
                        Label("Charging", systemImage: "bolt.fill")
                            .labelStyle(.titleAndIcon)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.green)
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow, cornerRadius: 22))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    /// Sony's mode name as before (also on models without sound modes).
    private var modeName: String {
        state.isSony ? state.soundMode.displayName : (state.noiseModeDisplay?.title ?? "")
    }

    private var accessibilityText: String {
        var parts: [String]
        switch reason {
        case .connected: parts = [state.deviceName, "connected", modeName]
        case .modeChanged: parts = [state.deviceName, "sound mode changed", modeName]
        case .sceneApplied(let name): parts = [state.deviceName, "scene \(name) applied"]
        }
        if state.deviceForm == .earbuds {
            for (name, reading) in [("left", state.leftBattery), ("right", state.rightBattery),
                                    ("case", state.caseBattery)] {
                if let r = reading {
                    parts.append("\(name) \(r.level) percent" + (r.isCharging ? ", charging" : ""))
                }
            }
        } else if let battery = state.primaryBattery {
            parts.append("battery \(battery.level) percent" + (battery.isCharging ? ", charging" : ""))
        }
        return parts.joined(separator: ", ")
    }
}

/// Circular battery gauge with the device glyph in the middle.
struct BatteryRing: View {
    let reading: BatteryReading?
    let symbolName: String
    var diameter: CGFloat = 56
    var lineWidth: CGFloat = 5

    private var fraction: CGFloat {
        guard let level = reading?.level else { return 0 }
        return CGFloat(min(max(level, 0), 100)) / 100
    }

    private var ringColor: Color {
        guard let reading = reading else { return .secondary }
        if reading.isCharging { return .green }
        if reading.level <= 10 { return .red }
        if reading.level <= 20 { return .orange }
        return .green
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.12), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(ringColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.6), value: fraction)
            if !symbolName.isEmpty {
                Image(systemName: symbolName)
                    .font(.system(size: diameter * 0.36, weight: .regular))
                    .foregroundStyle(.primary)
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}

/// Small ring + label for one earbud or the case. Shows "–" with an empty
/// ring when there's no reading (bud out of range, or not reported yet).
struct EarbudBatteryCell: View {
    let label: String
    let symbolName: String?
    let reading: BatteryReading?
    var diameter: CGFloat = 26

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                BatteryRing(reading: reading, symbolName: symbolName ?? "", diameter: diameter,
                            lineWidth: max(2.5, diameter / 10))
                if symbolName == nil {
                    Text(reading.map { "\($0.level)" } ?? "–")
                        .font(.system(size: diameter * 0.32, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
            }
            HStack(spacing: 2) {
                if reading?.isCharging == true {
                    Image(systemName: "bolt.fill").foregroundStyle(.green)
                }
                Text(symbolName == nil ? label : "\(label) \(reading.map { "\($0.level)%" } ?? "–")")
                    .monospacedDigit()
            }
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(.secondary)
            .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) battery " + (reading.map { "\($0.level) percent" + ($0.isCharging ? ", charging" : "") } ?? "unavailable"))
    }
}
