//
//  UpdatesSettingsSection.swift
//  OpenSoundLink
//
//  The rows of the "Updates" section in Settings: the automatic-check
//  switch, the installed version with Check Now and its status, and, when
//  there's a new version, its notes with Install & Relaunch or a progress
//  bar (or, for a release with nothing the updater can install, Download…,
//  which opens the release page). Put it inside a Section of a grouped Form. macOS 13 APIs only.
//

import SwiftUI

struct UpdatesSettingsSection: View {
    @ObservedObject var controller: UpdateController

    var body: some View {
        Toggle("Check for Updates Automatically", isOn: $controller.automaticallyChecksForUpdates)
            .disabled(!controller.isConfigured)

        LabeledContent {
            Button("Check Now") {
                controller.checkForUpdates(userInitiated: true)
            }
            .disabled(controller.phase.isBusy || !controller.isConfigured)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                statusIcon
                VStack(alignment: .leading, spacing: 2) {
                    Text(controller.versionDescription)
                        .textSelection(.enabled)
                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(isFailure ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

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
                Link("Open the Releases Page", destination: url)
            }
        case .idle, .checking, .upToDate:
            EmptyView()
        }
    }

    // MARK: Parts

    @ViewBuilder
    private var statusIcon: some View {
        switch controller.phase {
        case .checking:
            ProgressView()
                .controlSize(.small)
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

    @ViewBuilder
    private func availableUpdate(_ update: AvailableUpdate) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(update.title)
                .font(.headline)
            if !update.notesSummary.isEmpty {
                Text(update.notesSummary)
                    .foregroundStyle(.secondary)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
        HStack {
            if update.canInstall {
                Link("Release Notes", destination: update.releasePageURL)
                Spacer()
                Button("Install & Relaunch") {
                    controller.installUpdate()
                }
                .buttonStyle(.borderedProminent)
            } else {
                // Nothing the updater can install: the release page has the download.
                Text("Download it from the release page.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Download…") {
                    controller.openReleasePage(for: update)
                }
                .buttonStyle(.borderedProminent)
                .help(update.releasePageURL.absoluteString)
            }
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
