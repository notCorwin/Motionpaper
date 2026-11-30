import Foundation
import PlaybackCore
import UpdateCore

struct DiagnosticsReport: Equatable, Sendable {
    let appVersion: String
    let channel: String
    let commit: String
    let macOSVersion: String
    let architecture: String
    let isLowPowerMode: Bool
    let playbackState: PlaybackController.State
    let updateStateDescription: String

    @MainActor
    static func current(
        bundle: Bundle = .main,
        isLowPowerMode: Bool,
        playbackState: PlaybackController.State,
        updateState: UpdateController.State
    ) -> DiagnosticsReport {
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        let version = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "unknown"
        let channel = (bundle.object(forInfoDictionaryKey: "MotionpaperReleaseChannel") as? String) ?? "autobuild"
        let commit = (bundle.object(forInfoDictionaryKey: "MotionpaperCommit") as? String) ?? "unknown"
        return DiagnosticsReport(
            appVersion: version,
            channel: channel,
            commit: commit,
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: arch,
            isLowPowerMode: isLowPowerMode,
            playbackState: playbackState,
            updateStateDescription: Self.describe(updateState)
        )
    }

    var formattedText: String {
        [
            "Motionpaper Diagnostics",
            "Version: \(appVersion) (\(channel))",
            "Commit: \(commit)",
            "macOS: \(macOSVersion)",
            "Architecture: \(architecture)",
            "Low Power Mode: \(isLowPowerMode ? "On" : "Off")",
            "Playback: \(Self.describe(playbackState))",
            "Update: \(updateStateDescription)",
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

    @MainActor
    private static func describe(_ state: UpdateController.State) -> String {
        switch state {
        case .idle: "idle"
        case .checking: "checking"
        case .upToDate: "upToDate"
        case .available(let manifest): "available (\(manifest.version?.description ?? manifest.shortCommit))"
        case .downloading(let manifest, let progress):
            if let progress {
                "downloading (\(manifest.version?.description ?? manifest.shortCommit), \(progress.percentage)%)"
            } else {
                "downloading (\(manifest.version?.description ?? manifest.shortCommit))"
            }
        case .installing: "installing"
        case .checkFailed(let message): "checkFailed (\(message))"
        case .installFailed(let message): "installFailed (\(message))"
        }
    }
}
