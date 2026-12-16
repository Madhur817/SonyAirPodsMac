//
//  Theme.swift
//  SonyAirPodsMac
//
//  Shared look for the main window and the popover: accent colour, cards,
//  sound-mode buttons, setting rows, the equalizer curve and band sliders.
//

import SwiftUI

enum Theme {
    /// Soft lavender accent.
    static let accent = Color(red: 0.64, green: 0.62, blue: 0.98)
    static let accentText = Color(red: 0.10, green: 0.09, blue: 0.20)
    static let card = Color.primary.opacity(0.045)
    static let cardStroke = Color.primary.opacity(0.07)
    static let control = Color.primary.opacity(0.08)
    static let cornerRadius: CGFloat = 18
}

// MARK: - Card

struct Card<Content: View, Accessory: View>: View {
    let title: String?
    let subtitle: String?
    let accessory: Accessory
    let content: Content

    init(_ title: String? = nil, subtitle: String? = nil,
         @ViewBuilder accessory: () -> Accessory,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if title != nil || subtitle != nil {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let title = title {
                            Text(title).font(.system(size: 15, weight: .semibold))
                        }
                        if let subtitle = subtitle {
                            Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    accessory
                }
            }
            content
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).fill(Theme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.cardStroke)
        )
    }
}

extension Card where Accessory == EmptyView {
    init(_ title: String? = nil, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, subtitle: subtitle, accessory: { EmptyView() }, content: content)
    }
}

/// Small accent-coloured text button for card headers ("Edit", "All Settings").
struct CardLinkButton: View {
    let title: String
    var symbol: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol = symbol { Image(systemName: symbol) }
                Text(title)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.accent)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Sound mode

struct SoundModeButton: View {
    let mode: SoundMode
    let isSelected: Bool
    var diameter: CGFloat = 52
    var showsLabel = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    Circle().fill(isSelected ? Theme.accent : Theme.control)
                    Image(systemName: mode.symbolName)
                        .font(.system(size: diameter * 0.34, weight: .semibold))
                        .foregroundStyle(isSelected ? Theme.accentText : Color.primary)
                }
                .frame(width: diameter, height: diameter)
                .shadow(color: isSelected ? Theme.accent.opacity(0.45) : .clear, radius: 12)
                if showsLabel {
                    Text(mode.displayName)
                        .font(.system(size: diameter > 46 ? 12 : 11, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The supported modes as a row of round buttons joined by a thin line.
struct SoundModeRow: View {
    let modes: [SoundMode]
    let selection: SoundMode
    var diameter: CGFloat = 52
    let onSelect: (SoundMode) -> Void

    var body: some View {
        ZStack(alignment: .top) {
            if modes.count > 1 {
                GeometryReader { geo in
                    let inset = geo.size.width / CGFloat(modes.count) / 2
                    Rectangle()
                        .fill(Theme.control)
                        .frame(width: max(0, geo.size.width - inset * 2), height: 2)
                        .offset(x: inset, y: diameter / 2 - 1)
                }
                .frame(height: diameter)
            }
            HStack(alignment: .top, spacing: 0) {
                ForEach(modes) { mode in
                    SoundModeButton(mode: mode, isSelected: selection == mode, diameter: diameter) {
                        onSelect(mode)
                    }
                }
            }
        }
    }
}

// MARK: - Rows

struct SettingRow<Trailing: View>: View {
    let title: String
    var detail: String?
    let symbol: String
    let trailing: Trailing

    init(_ title: String, detail: String? = nil, symbol: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Theme.control)
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let detail = detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 6)
    }
}

struct ToggleSettingRow: View {
    let title: String
    var detail: String?
    let symbol: String
    @Binding var isOn: Bool

    var body: some View {
        SettingRow(title, detail: detail, symbol: symbol) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Theme.accent)
        }
    }
}

/// Rows separated by hairlines, indented past the row icon.
struct RowStack<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
    }
}

struct RowDivider: View {
    var body: some View {
        Divider().padding(.leading, 48).opacity(0.6)
    }
}

// MARK: - Chips

struct ChipButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Theme.accentText : Color.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(isSelected ? Theme.accent : Theme.control))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Wraps its children onto as many rows as needed.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width
            widest = max(widest, x)
            x += spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(widest, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Battery

struct BatteryLabel: View {
    let label: String?
    let reading: BatteryReading?
    var size: CGFloat = 13

    var body: some View {
        HStack(spacing: 5) {
            if let label = label {
                Text(label)
                    .font(.system(size: size - 1, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            Image(systemName: symbol)
                .font(.system(size: size))
                .foregroundStyle(color)
            Text(reading.map { "\($0.level)%" } ?? "–")
                .font(.system(size: size, weight: .semibold))
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        guard let reading = reading else { return "battery.0" }
        if reading.isCharging { return "battery.100.bolt" }
        switch reading.level {
        case 88...: return "battery.100"
        case 63..<88: return "battery.75"
        case 38..<63: return "battery.50"
        case 13..<38: return "battery.25"
        default: return "battery.0"
        }
    }

    private var color: Color {
        guard let reading = reading else { return .secondary }
        if reading.isCharging { return .green }
        return reading.level <= 15 ? .red : .primary
    }
}

/// "AAC", "LDAC"… as an outlined badge.
struct CodecBadge: View {
    let codec: AudioCodec

    var body: some View {
        Text(codec.title)
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.6)))
            .foregroundStyle(.secondary)
            .accessibilityLabel("Codec \(codec.title)")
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
                .stroke(Color.primary.opacity(0.08), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))

                Self.curve(points, closingTo: geo.size)
                    .fill(LinearGradient(colors: [Theme.accent.opacity(0.32), Theme.accent.opacity(0.0)],
                                         startPoint: .top, endPoint: .bottom))
                Self.curve(points, closingTo: nil)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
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
                    .fill(Theme.control)
                    .frame(width: 5, height: height)
                    .position(x: midX, y: height / 2)
                Rectangle()
                    .fill(Theme.accent)
                    .frame(width: 5, height: abs(zeroY - valueY))
                    .position(x: midX, y: (zeroY + valueY) / 2)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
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

// MARK: - Device glow

/// Concentric arcs behind the device render.
struct DeviceGlow: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Theme.accent.opacity(0.22), Theme.accent.opacity(0.0)],
                                     center: .center, startRadius: 10, endRadius: 190))
            Circle()
                .stroke(Theme.accent.opacity(0.35), lineWidth: 1.2)
                .padding(40)
            ForEach(0..<3) { index in
                Circle()
                    .trim(from: 0.05 + Double(index) * 0.03, to: 0.32 + Double(index) * 0.03)
                    .stroke(Color.primary.opacity(0.10 - Double(index) * 0.025),
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: index == 2 ? [6, 8] : []))
                    .rotationEffect(.degrees(-30))
                    .padding(CGFloat(10 - index * 18))
                Circle()
                    .trim(from: 0.55 + Double(index) * 0.03, to: 0.82 + Double(index) * 0.03)
                    .stroke(Color.primary.opacity(0.10 - Double(index) * 0.025),
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: index == 2 ? [6, 8] : []))
                    .rotationEffect(.degrees(-30))
                    .padding(CGFloat(10 - index * 18))
            }
        }
        .accessibilityHidden(true)
    }
}
