import PlaybackCore
import Testing
@testable import Motionpaper

@Test @MainActor
func diagnosticsReportIncludesSystemAndErrorContext() {
    let commit = String(repeating: "a", count: 40)
    let report = DiagnosticsReport(
        appVersion: "1.1.0",
        commit: commit,
        macOSVersion: "Version 15.8.1",
        architecture: "arm64",
        isLowPowerMode: true,
        playbackState: .retrying("WallpaperAgent unavailable")
    )

    #expect(report.formattedText == """
        Motionpaper Diagnostics
        Version: 1.1.0
        Commit: \(commit)
        macOS: Version 15.8.1
        Architecture: arm64
        Low Power Mode: On
        Playback: retrying (WallpaperAgent unavailable)
        """)
}
