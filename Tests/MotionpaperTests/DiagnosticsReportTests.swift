import Foundation
import PlaybackCore
import Testing
import UpdateCore
@testable import Motionpaper

@Test @MainActor
func diagnosticsReportIncludesSystemAndErrorContext() {
    let manifest = UpdateManifest(
        commit: String(repeating: "a", count: 40),
        publishedAt: Date(),
        downloadURL: URL(string: "https://github.com/notCorwin/Motionpaper/releases/download/v1.1.0/Motionpaper-v1.1.0.dmg")!,
        sha256: String(repeating: "b", count: 64),
        size: 100,
        version: ReleaseVersion("1.1.0")
    )
    let report = DiagnosticsReport(
        appVersion: "1.1.0",
        channel: "stable",
        commit: manifest.commit,
        macOSVersion: "Version 15.8.1",
        architecture: "arm64",
        isLowPowerMode: true,
        playbackState: .retrying("WallpaperAgent unavailable"),
        updateStateDescription: "checkFailed (HTTP 503)"
    )

    let text = report.formattedText
    #expect(text.contains("Motionpaper Diagnostics"))
    #expect(text.contains("Version: 1.1.0 (stable)"))
    #expect(text.contains("Commit: \(manifest.commit)"))
    #expect(text.contains("macOS: Version 15.8.1"))
    #expect(text.contains("Architecture: arm64"))
    #expect(text.contains("Low Power Mode: On"))
    #expect(text.contains("Playback: retrying (WallpaperAgent unavailable)"))
    #expect(text.contains("Update: checkFailed (HTTP 503)"))
}
