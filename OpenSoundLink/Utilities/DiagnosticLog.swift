//
//  DiagnosticLog.swift
//  OpenSoundLink
//
//  In-memory ring buffer of recent Bluetooth activity (every MDR frame sent
//  and received, connection events, decoded state), mirrored to the unified
//  log. Settings → Diagnostics and the Activity page copy it to the clipboard
//  so a misbehaving model can be debugged from an exact byte trace.
//
//  Nothing leaves the Mac unless the user pastes it somewhere.
//

import Foundation
import os
import Combine

final class DiagnosticLog: ObservableObject {
    static let shared = DiagnosticLog()

    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? AppInfo.name, category: "MDR")
    private let capacity = 400
    /// Recent lines, oldest first. Published for the Activity page.
    @Published private(set) var lines: [String] = []
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    /// Main thread only, like the rest of the Bluetooth stack.
    func log(_ message: String) {
        logger.info("\(message, privacy: .public)")
        lines.append("\(formatter.string(from: Date())) \(message)")
        if lines.count > capacity { lines.removeFirst(lines.count - capacity) }
    }

    func clear() {
        lines.removeAll()
    }

    var text: String { lines.joined(separator: "\n") }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}
