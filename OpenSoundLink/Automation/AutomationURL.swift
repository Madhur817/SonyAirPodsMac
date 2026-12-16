//
//  AutomationURL.swift
//  OpenSoundLink
//
//  The app's URL scheme, for launchers (Raycast, Alfred) and Shortcuts'
//  Open URL action. The scheme is the app's name in lowercase:
//
//    opensoundlink://scene/<name or id>     apply a saved scene
//    opensoundlink://scene/next             the next saved scene
//    opensoundlink://mode/noise-cancelling  also ambient, off, next
//    opensoundlink://ambient/<1-20>         Ambient Sound at that level
//
//  Foundation-only: parsed here and unit-tested in SwiftPM; acted on by
//  AutomationController. Anything else is ignored.
//

import Foundation

/// Something a URL (or a Shortcuts action) asks for.
enum AutomationCommand: Equatable {
    case applyScene(name: String)
    case nextScene
    case setSoundMode(SoundMode)
    case nextSoundMode
    case setAmbientLevel(Int)

    /// Parses `url` if its scheme is `scheme` (case-insensitive). Accepts
    /// `scheme://scene/Calls` and `scheme:scene/Calls`, and a trailing slash.
    /// nil for anything unknown or malformed.
    init?(url: URL, scheme: String) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let urlScheme = components.scheme,
              urlScheme.caseInsensitiveCompare(scheme) == .orderedSame else { return nil }
        // percentEncodedPath, split before decoding, so "AC%2FDC" stays one part.
        var parts = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        if let host = components.percentEncodedHost, !host.isEmpty { parts.insert(host, at: 0) }
        let decoded = parts.compactMap { $0.removingPercentEncoding }
        guard decoded.count == parts.count, decoded.count == 2 else { return nil }
        self.init(action: decoded[0], argument: decoded[1])
    }

    private init?(action: String, argument: String) {
        let value = argument.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 200 else { return nil }
        switch action.lowercased() {
        case "scene":
            self = value.lowercased() == "next" ? .nextScene : .applyScene(name: value)
        case "mode":
            switch value.lowercased() {
            case "noise-cancelling", "noisecancelling", "nc", "anc": self = .setSoundMode(.noiseCancelling)
            case "ambient", "ambient-sound", "ambientsound": self = .setSoundMode(.ambientSound)
            case "off": self = .setSoundMode(.off)
            case "next", "cycle": self = .nextSoundMode
            default: return nil
            }
        case "ambient":
            guard value.allSatisfy({ $0.isASCII && $0.isNumber }), let level = Int(value),
                  SonyCommand.ambientLevelRange.contains(level) else { return nil }
            self = .setAmbientLevel(level)
        default:
            return nil
        }
    }
}
