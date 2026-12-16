//
//  UpdatesSettingsSection.swift
//  OpenSoundLink
//
//  Self-contained "Updates" section for a settings page: current version,
//  the automatic-check switch, Check Now with its status, and Install &
//  Relaunch with the release notes and a progress bar. macOS 13 APIs only.
//

import SwiftUI

struct UpdatesSettingsSection: View {
    @ObservedObject var controller: UpdateController
    /// The "Updates" title and the version. Turn off when the container has its
    /// own title (it can show `controller.versionDescription` instead).
    var showsHeader = true
    /// The rounded card the popover's sections use. Turn off inside a card, Form or GroupBox.
    var showsCardBackground = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsHeader {
                header
            }

            Toggle(isOn: $controller.automaticallyChecksForUpdates) {
                Label("Check for updates automatically", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .medium))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .disabled(!controller.isConfigured)

            statusRow

            switch controller.phase {
            case .available(let update):
                availableUpdate(update)
            case .downloading(let fraction):
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .accessibilityLabel("Downloading update")
            case .installing:
                ProgressView()
                    .progressViewStyle(.linear)
                    .accessibilityLabel("Installing update")
            case .failed:
                if let url = controller.releasesPageURL {
                    Link("Open the Releases page", destination: url)
                        .font(.system(size: 11))
                }
            case .idle, .checking, .upToDate:
                EmptyView()
            }
        }
        .padding(showsCardBackground ? 10 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    // MARK: Parts

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Updates")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Text(controller.versionDescription)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private var statusRow: some View {
        HStack(spacing: 6) {
            statusIcon
            Text(statusText)
                .font(.system(size: 11))
                .foregroundStyle(isFailure ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Check Now") {
                controller.checkForUpdates(userInitiated: true)
            }
            .controlSize(.small)
            .disabled(controller.phase.isBusy || !controller.isConfigured)
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch controller.phase {
        case .checking:
            ProgressView()
                .controlSize(.mini)
        case .upToDate:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityHidden(true)
        case .available:
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
        case .idle, .downloading, .installing:
            EmptyView()
        }
    }

    private func availableUpdate(_ update: AvailableUpdate) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(update.title)
                .font(.system(size: 12, weight: .semibold))
            if !update.notesSummary.isEmpty {
                Text(update.notesSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack {
                Link("Release Notes", destination: update.releasePageURL)
                    .font(.system(size: 11))
                Spacer()
                Button("Install & Relaunch") {
                    controller.installUpdate()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    @ViewBuilder
    private var cardBackground: some View {
        if showsCardBackground {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        }
    }

    // MARK: Text

    private var statusText: String {
        switch controller.phase {
        case .idle:
            if !controller.isConfigured { return "Updates aren't set up for this build." }
            if let lastCheck = controller.lastCheckDate {
                return "Last checked \(lastCheck.formatted(.relative(presentation: .named)))."
            }
            return controller.automaticallyChecksForUpdates ? "Checks for updates once a day." : "Not checked yet."
        case .checking:
            return "Checking for updates…"
        case .upToDate:
            return "You're up to date."
        case .available(let update):
            return "Version \(update.version) is available."
        case .downloading(let fraction):
            return "Downloading… \(Int((fraction * 100).rounded()))%"
        case .installing:
            return "Installing…"
        case .failed(let message):
            return message
        }
    }

    private var isFailure: Bool {
        if case .failed = controller.phase { return true }
        return false
    }
}
