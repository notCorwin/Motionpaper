import Foundation
import PlaybackCore

struct DiagnosticsReport: Equatable, Sendable {
    let appVersion: String
    let commit: String
    let macOSVersion: String
    let architecture: String
    let isLowPowerMode: Bool
    let playbackState: PlaybackController.State

    @MainActor
    static func current(
        bundle: Bundle = .main,
        isLowPowerMode: Bool,
        playbackState: PlaybackController.State
    ) -> DiagnosticsReport {
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        let version = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "unknown"
        let commit = (bundle.object(forInfoDictionaryKey: "MotionpaperCommit") as? String) ?? "unknown"
        return DiagnosticsReport(
            appVersion: version,
            commit: commit,
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: arch,
            isLowPowerMode: isLowPowerMode,
            playbackState: playbackState
        )
    }

    var formattedText: String {
        [
            "Motionpaper Diagnostics",
            "Version: \(appVersion)",
            "Commit: \(commit)",
            "macOS: \(macOSVersion)",
            "Architecture: \(architecture)",
            "Low Power Mode: \(isLowPowerMode ? "On" : "Off")",
            "Playback: \(Self.describe(playbackState))",
        ].joined(separator: "\n")
    }

    private static func describe(_ state: PlaybackController.State) -> String {
        switch state {
        case .disabled: "disabled"
        case .starting: "starting"
        case .enabled: "enabled"
        case .retrying(let message): "retrying (\(message))"
        case .failed(let message): "failed (\(message))"
        }
    }
}
