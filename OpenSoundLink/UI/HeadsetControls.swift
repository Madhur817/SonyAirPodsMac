//
//  HeadsetControls.swift
//  OpenSoundLink
//
//  Controls built from the brand-neutral snapshot, for headsets other than
//  Sony's (which keep their own views): noise-control pills with a level
//  picker, the EQ preset menu, the listening style, and the brand's extras
//  as standard toggles, menus and sliders. Each shows only what the headset
//  reported.
//

import SwiftUI

extension HeadsetNoiseMode {
    /// Fits under a pill.
    var shortTitle: String {
        switch self {
        case .off: return "Off"
        case .noiseCancelling: return "Noise Cancel"
        case .transparency: return "Transparency"
        case .adaptive: return "Adaptive"
        }
    }
}

/// One pill per noise-control mode, in the driver's order. Choosing a mode
/// picks its first option (its level is chosen below the pills).
struct NoiseControlPills: View {
    let control: HeadsetNoiseControlState
    let onSelect: (HeadsetNoiseSelection) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(control.modes, id: \.self) { mode in
                SoundModePill(symbolName: mode.symbolName, title: mode.shortTitle, accessibilityName: mode.title,
                              isSelected: control.current?.mode == mode) { select(mode) }
            }
        }
    }

    private func select(_ mode: HeadsetNoiseMode) {
        guard control.current?.mode != mode,
              let option = control.options.first(where: { $0.mode == mode }) else { return }
        onSelect(option)
    }
}

/// The noise-cancelling levels as a segmented control, while noise
/// cancelling is on and the headset offers more than one.
struct NoiseLevelPicker: View {
    let control: HeadsetNoiseControlState
    let onSelect: (HeadsetNoiseSelection) -> Void

    private var options: [HeadsetNoiseSelection] {
        control.options.filter { $0.mode == .noiseCancelling }
    }

    var body: some View {
        if options.count > 1, let current = control.current, current.mode == .noiseCancelling,
           options.contains(current) {
            Picker("Noise Cancelling Level", selection: Binding(get: { current }, set: onSelect)) {
                ForEach(options, id: \.self) { option in
                    Text(option.level?.title ?? "Standard").tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Noise cancelling level")
        }
    }
}

/// The headset's EQ presets; a preset it reports but doesn't list (made in
/// the vendor's app) shows as "Custom".
struct HeadsetEqualizerPicker: View {
    let equalizer: HeadsetEqualizerState
    let onSelect: (UInt8) -> Void
    var title = "Equalizer"

    private var presets: [HeadsetEqualizerPreset] {
        var list = equalizer.presets
        if let id = equalizer.currentID, !list.contains(where: { $0.id == id }) {
            list.append(HeadsetEqualizerPreset(id: id, name: "Custom"))
        }
        return list
    }

    var body: some View {
        Picker(title, selection: Binding(get: { equalizer.currentID ?? presets.first?.id ?? 0 }, set: onSelect)) {
            ForEach(presets) { preset in
                Text(preset.name).tag(preset.id)
            }
        }
    }
}

/// A listening mode or similar pick-one style.
struct HeadsetChoicePicker: View {
    let title: String
    let choice: HeadsetChoice
    let onSelect: (String) -> Void

    var body: some View {
        Picker(title, selection: Binding(get: { choice.currentID ?? "" }, set: onSelect)) {
            if choice.currentID == nil { Text("—").tag("") }
            ForEach(choice.options) { option in
                Text(choice.unavailableIDs.contains(option.id) ? "\(option.title) (Unavailable)" : option.title)
                    .tag(option.id)
            }
        }
    }
}

/// One brand-specific setting as a standard control.
struct HeadsetSettingRow: View {
    let setting: HeadsetSetting
    let onChange: (HeadsetSettingValue) -> Void

    @State private var draft: Double = 0
    @State private var isDragging = false

    var body: some View {
        switch setting.value {
        case .toggle(let on):
            Toggle(setting.title, isOn: Binding(get: { on }, set: { onChange(.toggle($0)) }))
        case .choice(let id, let options):
            Picker(setting.title, selection: Binding(get: { id },
                                                     set: { onChange(.choice(id: $0, options: options)) })) {
                ForEach(options) { option in
                    Text(option.title).tag(option.id)
                }
            }
        case .level(let value, let range):
            LabeledContent(setting.title) {
                HStack(spacing: 8) {
                    Slider(value: $draft, in: Double(range.lowerBound)...Double(max(range.upperBound, range.lowerBound + 1)),
                           step: 1, onEditingChanged: { editing in
                               isDragging = editing
                               if !editing { onChange(.level(Int(draft.rounded()), range: range)) }
                           })
                    .accessibilityLabel(setting.title)
                    Text("\(Int(draft.rounded()))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 26, alignment: .trailing)
                }
                .frame(maxWidth: 260)
            }
            .onAppear { draft = Double(value) }
            .onChange(of: value) { newValue in
                if !isDragging { draft = Double(newValue) }
            }
        case .action(let progress):
            LabeledContent(setting.title) {
                HStack(spacing: 8) {
                    if let progress = progress {
                        ProgressView().controlSize(.small)
                        Text(progress).foregroundStyle(.secondary)
                        Button("Cancel") { onChange(.action(progress: progress)) }
                    } else {
                        Button("Start") { onChange(.action(progress: nil)) }
                    }
                }
            }
        case .reading(let text):
            LabeledContent(setting.title) {
                Text(text).monospacedDigit()
            }
        }
    }
}

/// The extras the driver puts on `page`, as a form section.
struct HeadsetExtrasSection: View {
    @ObservedObject var state: HeadsetState
    let manager: HeadsetController
    let page: HeadsetSettingsPage
    var title: String?

    var body: some View {
        let settings = state.snapshot.extras.filter { $0.page == page }
        if !settings.isEmpty {
            Section {
                ForEach(settings) { setting in
                    HeadsetSettingRow(setting: setting) { manager.set(settingID: setting.id, value: $0) }
                }
            } header: {
                if let title = title { Text(title) }
            }
        }
    }
}
