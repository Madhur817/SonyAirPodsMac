//
//  Components.swift
//  OpenSoundLink
//
//  Small views shared by the popover and the main window. Everything uses
//  the system accent colour and standard controls so the app looks like
//  the rest of macOS.
//

import SwiftUI

// MARK: - Sound mode

/// The supported sound modes as Control Center–style pills.
struct SoundModePills: View {
    let modes: [SoundMode]
    let selection: SoundMode
    /// Automatic ambient sound on noise-adaptive headsets. nil = the headset
    /// doesn't have it, so there is no Adaptive pill.
    var adaptiveAmbient: Bool? = nil
    let onSelect: (SoundMode) -> Void
    /// The Ambient (false) and Adaptive (true) pills, when there is an Adaptive pill.
    var onSelectAmbient: ((Bool) -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            ForEach(modes) { mode in
                SoundModePill(mode: mode, isSelected: isSelected(mode)) { select(mode) }
                if mode == .ambientSound, adaptiveAmbient != nil {
                    SoundModePill(symbolName: "ear.and.waveform", title: "Adaptive",
                                  accessibilityName: "Adaptive Ambient Sound",
                                  isSelected: selection == .ambientSound && adaptiveAmbient == true) {
                        onSelectAmbient?(true)
                    }
                }
            }
        }
    }

    private func isSelected(_ mode: SoundMode) -> Bool {
        selection == mode && !(mode == .ambientSound && adaptiveAmbient == true)
    }

    private func select(_ mode: SoundMode) {
        if mode == .ambientSound, adaptiveAmbient != nil, let onSelectAmbient = onSelectAmbient {
            onSelectAmbient(false)
        } else {
            onSelect(mode)
        }
    }
}

/// A round, Control Center–style toggle with its name under it.
struct SoundModePill: View {
    let symbolName: String
    let title: String
    let accessibilityName: String
    let isSelected: Bool
    let action: () -> Void

    init(symbolName: String, title: String, accessibilityName: String,
         isSelected: Bool, action: @escaping () -> Void) {
        self.symbolName = symbolName
        self.title = title
        self.accessibilityName = accessibilityName
        self.isSelected = isSelected
        self.action = action
    }

    init(mode: SoundMode, isSelected: Bool, action: @escaping () -> Void) {
        self.init(symbolName: mode.symbolName, title: mode.shortName, accessibilityName: mode.displayName,
                  isSelected: isSelected, action: action)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.1))
                    Image(systemName: symbolName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                }
                .frame(width: 40, height: 40)
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(isSelected ? 0.08 : 0.04))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Now Playing

/// Previous, play/pause and next, sent to the playing device through the
/// headset. Used by My Device and, smaller, by the popover.
struct PlaybackTransportButtons: View {
    let isPlaying: Bool
    var compact = false
    let onControl: (HeadsetPlaybackControl) -> Void

    var body: some View {
        HStack(spacing: compact ? 6 : 18) {
            button("backward.fill", label: "Previous Track") { onControl(.previous) }
            button(isPlaying ? "pause.fill" : "play.fill", label: isPlaying ? "Pause" : "Play", large: true) {
                onControl(isPlaying ? .pause : .play)
            }
            button("forward.fill", label: "Next Track") { onControl(.next) }
        }
    }

    private func button(_ symbol: String, label: String, large: Bool = false,
                        action: @escaping () -> Void) -> some View {
        let size: CGFloat = compact ? (large ? 16 : 12) : (large ? 20 : 15)
        let width: CGFloat = compact ? (large ? 26 : 22) : (large ? 36 : 28)
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: width, height: compact ? 22 : 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The headset's volume between two speaker symbols. The value is sent when
/// the drag ends; while dragging, the slider keeps its own value.
struct HeadsetVolumeSlider: View {
    let level: HeadsetLevel
    /// A tick mark per step (My Device); off in the popover, like Control Center.
    var showsTicks = true
    let onSet: (Int) -> Void

    @State private var draft: Double = 0
    @State private var isDragging = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            slider
                .accessibilityLabel("Headphone volume")
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .onAppear { draft = Double(level.value) }
        .onChange(of: level.value) { value in
            if !isDragging { draft = Double(value) }
        }
    }

    @ViewBuilder
    private var slider: some View {
        let range = Double(level.range.lowerBound)...Double(level.range.upperBound)
        if showsTicks {
            Slider(value: $draft, in: range, step: 1, onEditingChanged: editingChanged)
        } else {
            Slider(value: $draft, in: range, onEditingChanged: editingChanged)
        }
    }

    private func editingChanged(_ editing: Bool) {
        isDragging = editing
        if !editing { onSet(Int(draft.rounded())) }
    }
}

// MARK: - Device and sidebar icons

/// A small, static picture of the device: its symbol on a grey disc, like a
/// contact's placeholder picture.
struct DeviceGlyph: View {
    let form: DeviceForm
    var size: CGFloat = 56

    var body: some View {
        Image(systemName: form.symbolName)
            .font(.system(size: size * 0.44, weight: .regular))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color.gray.gradient))
            .accessibilityHidden(true)
    }
}

/// A white symbol on a coloured rounded square, as in the System Settings sidebar.
struct SettingsIcon: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 20

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(tint.gradient)
            )
            .accessibilityHidden(true)
    }
}

// MARK: - Form rows

/// A form row's title with an optional explanation under it, as in System Settings.
struct RowLabel: View {
    let title: String
    var detail: String?

    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let detail = detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Equalizer

/// A smooth response curve through the band values (each −1…1).
struct EqualizerCurve: View {
    let values: [Double]

    var body: some View {
        GeometryReader { geo in
            let points = Self.points(values.isEmpty ? Array(repeating: 0, count: 6) : values, in: geo.size)
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: geo.size.height / 2))
                    path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height / 2))
                }
                .stroke(Color.primary.opacity(0.1), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))

                Self.curve(points, closingTo: geo.size)
                    .fill(LinearGradient(colors: [Color.accentColor.opacity(0.25), Color.accentColor.opacity(0.0)],
                                         startPoint: .top, endPoint: .bottom))
                Self.curve(points, closingTo: nil)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }

    private static func points(_ values: [Double], in size: CGSize) -> [CGPoint] {
        guard values.count > 1 else {
            return [CGPoint(x: 0, y: size.height / 2), CGPoint(x: size.width, y: size.height / 2)]
        }
        let step = size.width / CGFloat(values.count - 1)
        return values.enumerated().map { index, value in
            let clamped = min(max(value, -1), 1)
            return CGPoint(x: CGFloat(index) * step,
                           y: size.height / 2 - CGFloat(clamped) * size.height * 0.4)
        }
    }

    private static func curve(_ points: [CGPoint], closingTo size: CGSize?) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            for index in 1..<points.count {
                let previous = points[index - 1]
                let current = points[index]
                let midX = (previous.x + current.x) / 2
                path.addCurve(to: current,
                              control1: CGPoint(x: midX, y: previous.y),
                              control2: CGPoint(x: midX, y: current.y))
            }
            if let size = size, let last = points.last {
                path.addLine(to: CGPoint(x: last.x, y: size.height))
                path.addLine(to: CGPoint(x: first.x, y: size.height))
                path.closeSubpath()
            }
        }
    }

    /// An approximate shape for Sony's presets, used until the headset
    /// reports the real band levels.
    static func approximateShape(for presetID: UInt8) -> [Double] {
        switch SonyEQPreset(rawValue: presetID) {
        case .bright?: return [-0.1, -0.05, 0.0, 0.25, 0.5, 0.6]
        case .excited?: return [0.5, 0.25, -0.1, 0.0, 0.3, 0.5]
        case .mellow?: return [0.2, 0.15, 0.05, -0.1, -0.3, -0.45]
        case .relaxed?: return [0.12, 0.08, 0.02, -0.05, -0.15, -0.25]
        case .vocal?: return [-0.2, 0.0, 0.4, 0.45, 0.1, -0.1]
        case .trebleBoost?: return [0.0, 0.0, 0.0, 0.2, 0.5, 0.7]
        case .bassBoost?: return [0.7, 0.5, 0.15, 0.0, 0.0, 0.0]
        case .speech?: return [-0.4, -0.1, 0.35, 0.4, 0.15, -0.2]
        default: return Array(repeating: 0, count: 6)
        }
    }
}

/// A vertical band slider centred on zero.
struct VerticalBandSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var isDragging = false
    private let knob: CGFloat = 16

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            let span = max(range.upperBound - range.lowerBound, 1)
            let fraction = CGFloat((value - range.lowerBound) / span)
            let zeroFraction = CGFloat((0 - range.lowerBound) / span)
            let usable = height - knob
            let valueY = knob / 2 + usable * (1 - fraction)
            let zeroY = knob / 2 + usable * (1 - zeroFraction)
            let midX = geo.size.width / 2

            ZStack {
                Capsule()
                    .fill(Color.primary.opacity(0.1))
                    .frame(width: 4, height: height)
                    .position(x: midX, y: height / 2)
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: 4, height: abs(zeroY - valueY))
                    .position(x: midX, y: (zeroY + valueY) / 2)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                    .frame(width: knob, height: knob)
                    .position(x: midX, y: valueY)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let f = 1 - min(max((gesture.location.y - knob / 2) / max(usable, 1), 0), 1)
                        value = (range.lowerBound + Double(f) * span).rounded()
                    }
                    .onEnded { _ in
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
        }
        .accessibilityElement()
        .accessibilityValue("\(Int(value))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + 1, range.upperBound)
            case .decrement: value = max(value - 1, range.lowerBound)
            @unknown default: break
            }
            onEditingChanged(false)
        }
    }
}
