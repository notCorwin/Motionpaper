import Foundation
import PlaybackCore
import Testing
import WallpaperCore
@testable import Motionpaper

@Test @MainActor
func diagnosticsReportIncludesStructuredSectionsMetricsAndEvents() {
    let commit = String(repeating: "a", count: 40)
    let generatedAt = Date(timeIntervalSince1970: 1_700_000_120)
    let eventAt = Date(timeIntervalSince1970: 1_700_000_060)
    let report = DiagnosticsReport(
        generatedAt: generatedAt,
        appVersion: "1.1.0",
        commit: commit,
        bundleIdentifier: "local.motionpaper.app",
        buildConfiguration: "release",
        installLocation: .applications,
        appUptimeSeconds: 125,
        macOSVersion: "Version 15.8.1",
        hardwareModel: "Mac15,6",
        architecture: "arm64",
        isTranslatedByRosetta: false,
        displays: [DisplaySummary(width: 1512, height: 982, scale: 2, isMain: true)],
        thermalState: .nominal,
        isLowPowerMode: false,
        systemLowPowerMode: false,
        reduceMotionEnabled: false,
        systemUptimeSeconds: 90_061,
        interfaceStatus: WallpaperInterfaceStatus(frameworkLoaded: true, missingSymbols: []),
        wallpaperServices: WallpaperServicesSnapshot(
            wallpaperAgentRunning: true,
            runningExtensions: ["WallpaperVideoExtension"]
        ),
        playback: PlaybackController.DiagnosticsSnapshot(
            state: .retrying("WallpaperAgent unavailable"),
            acquisitionAttempts: 3,
            successfulAcquisitions: 1,
            failureCount: 2,
            consecutiveFailures: 2,
            timeoutCount: 1,
            lastAttemptAt: eventAt,
            lastSuccessAt: eventAt,
            lastFailureAt: generatedAt,
            lastAcquisitionDurationMs: 48,
            lastError: "WallpaperAgent unavailable",
            lastErrorDetail: "domain=com.apple.wallpaper, code=4099"
        ),
        policy: PlaybackPolicyController.DiagnosticsSnapshot(
            isStarted: true,
            isLowPowerMode: false,
            wakeEventsReceived: 2,
            wakeRefreshesTriggered: 1,
            wakeRefreshesDebounced: 1,
            wakeEventsIgnoredLowPower: 0,
            lastWakeAt: eventAt
        ),
        launchAtLoginStatus: .enabled,
        launchAtLoginError: nil,
        recentEvents: [
            DiagnosticEvent(timestamp: eventAt, category: .app, message: "Launched Motionpaper 1.1.0"),
            DiagnosticEvent(timestamp: generatedAt, category: .playback, message: "State -> retrying"),
        ]
    )

    let text = report.formattedText
    #expect(text.contains("Motionpaper Diagnostics"))
    #expect(text.contains("Version: 1.1.0"))
    #expect(text.contains("Commit: \(commit)"))
    #expect(text.contains("Install Location: /Applications"))
    #expect(text.contains("App Uptime: 2m 5s"))
    #expect(text.contains("Hardware Model: Mac15,6"))
    #expect(text.contains("Architecture: arm64 (native)"))
    #expect(text.contains("Displays: 1 (1512x982 @2x)"))
    #expect(text.contains("System Uptime: 1d 1h 1m"))
    #expect(text.contains("WallpaperAgent: Running"))
    #expect(text.contains("Wallpaper Extensions: WallpaperVideoExtension"))
    #expect(text.contains("State: retrying (WallpaperAgent unavailable)"))
    #expect(text.contains("Attempts: 3 (succeeded: 1, failed: 2, consecutive failures: 2, timeouts: 1)"))
    #expect(text.contains("Last Error Detail: domain=com.apple.wallpaper, code=4099"))
    #expect(text.contains("Wake Events: 2 (refreshed: 1, debounced: 1, ignored low power: 0)"))
    #expect(text.contains("[Health Checks]"))
    #expect(text.contains("[WARN] Playback Session:"))
    #expect(text.contains("[Recent Events (2)]"))
    #expect(text.contains("[app] Launched Motionpaper 1.1.0"))
    #expect(text.contains("[playback] State -> retrying"))
    #expect(report.overallSeverity == .warning)
}

@Test
func installLocationClassifierRedactsPersonalPaths() {
    #expect(DiagnosticInstallLocation.classify(bundlePath: "/Applications/Motionpaper.app", homeDirectory: "/Users/alice") == .applications)
    #expect(DiagnosticInstallLocation.classify(bundlePath: "/Users/alice/Applications/Motionpaper.app", homeDirectory: "/Users/alice") == .userApplications)
    #expect(DiagnosticInstallLocation.classify(bundlePath: "/private/var/folders/xx/T/AppTranslocation/ABC/d/Motionpaper.app", homeDirectory: "/Users/alice") == .appTranslocation)
    #expect(DiagnosticInstallLocation.classify(bundlePath: "/Volumes/Motionpaper/Motionpaper.app", homeDirectory: "/Users/alice") == .diskImage)
    #expect(DiagnosticInstallLocation.classify(bundlePath: "/Users/alice/Downloads/Motionpaper.app", homeDirectory: "/Users/alice") == .other)
    #expect(!DiagnosticInstallLocation.other.rawValue.contains("alice"))
}

@Test @MainActor
func healthChecksDetectCommonMisconfigurationsAndErrors() {
    let report = DiagnosticsReport(
        appVersion: "1.1.0",
        commit: "abc",
        installLocation: .diskImage,
        macOSVersion: "Version 15.8.1",
        architecture: "arm64",
        displays: [DisplaySummary(width: 1920, height: 1080, scale: 2, isMain: true)],
        thermalState: .serious,
        isLowPowerMode: false,
        systemLowPowerMode: false,
        reduceMotionEnabled: true,
        interfaceStatus: WallpaperInterfaceStatus(
            frameworkLoaded: true,
            missingSymbols: ["$s9Wallpaper0A25PresentationModeAssertionC08takeIdleD0ACXDyYaKFZ"],
            errorDescription: "Missing symbol"
        ),
        wallpaperServices: WallpaperServicesSnapshot(
            wallpaperAgentRunning: true,
            runningExtensions: ["WallpaperImageExtension"]
        ),
        playback: PlaybackController.DiagnosticsSnapshot(state: .failed("Incompatible interface")),
        launchAtLoginStatus: .requiresApproval
    )

    let checksByID = Dictionary(uniqueKeysWithValues: report.checks.map { ($0.id, $0) })
    #expect(checksByID["interface"]?.severity == .error)
    #expect(checksByID["playback"]?.severity == .error)
    #expect(checksByID["wallpaperServices"]?.severity == .warning)
    #expect(checksByID["wallpaperServices"]?.action == .openWallpaperSettings)
    #expect(checksByID["power"]?.severity == .warning)
    #expect(checksByID["installAndLogin"]?.severity == .warning)
    #expect(checksByID["environment"]?.severity == .info)
    #expect(report.overallSeverity == .error)
    #expect(report.warningAndErrorCount == 5)
}

@Test @MainActor
func healthChecksReportAllOKWhenEnvironmentIsHealthy() {
    let report = DiagnosticsReport(
        appVersion: "1.1.0",
        commit: "abc",
        installLocation: .applications,
        macOSVersion: "Version 15.8.1",
        architecture: "arm64",
        displays: [DisplaySummary(width: 1512, height: 982, scale: 2, isMain: true)],
        thermalState: .nominal,
        isLowPowerMode: false,
        systemLowPowerMode: false,
        reduceMotionEnabled: false,
        interfaceStatus: WallpaperInterfaceStatus(frameworkLoaded: true, missingSymbols: []),
        wallpaperServices: WallpaperServicesSnapshot(
            wallpaperAgentRunning: true,
            runningExtensions: ["WallpaperVideoExtension"]
        ),
        playback: PlaybackController.DiagnosticsSnapshot(state: .enabled, acquisitionAttempts: 1, successfulAcquisitions: 1),
        launchAtLoginStatus: .enabled
    )

    #expect(report.checks.allSatisfy { $0.severity == .ok })
    #expect(report.overallSeverity == .ok)
    #expect(report.warningAndErrorCount == 0)
}

@Test @MainActor
func diagnosticEventLogKeepsMostRecentBoundedEntries() {
    let log = DiagnosticEventLog(maxEntries: 3)
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    log.record(.app, "e1", at: base)
    log.record(.playback, "e2", at: base.addingTimeInterval(1))
    log.record(.power, "e3", at: base.addingTimeInterval(2))
    log.record(.system, "e4", at: base.addingTimeInterval(3))

    #expect(log.events.map(\.message) == ["e2", "e3", "e4"])
    #expect(log.events.map(\.category) == [.playback, .power, .system])
}

@Test @MainActor
func diagnosticsExportFilenameUsesDeterministicUTCTimestamp() {
    let date = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14T22:13:20Z
    #expect(DiagnosticsWindowController.defaultExportFilename(for: date) == "motionpaper-diagnostics-20231114-221320.txt")
}
