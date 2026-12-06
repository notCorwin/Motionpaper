import AppKit
import Darwin
import Foundation
import PlaybackCore
import ServiceManagement
import WallpaperCore

enum DiagnosticInstallLocation: String, Equatable, Sendable {
    case applications = "/Applications"
    case userApplications = "~/Applications"
    case appTranslocation = "App Translocation (quarantined)"
    case diskImage = "/Volumes (disk image)"
    case other = "Other (redacted)"

    var needsRelocation: Bool {
        self == .appTranslocation || self == .diskImage
    }

    static func classify(bundlePath: String, homeDirectory: String = NSHomeDirectory()) -> DiagnosticInstallLocation {
        if bundlePath.contains("/AppTranslocation/") {
            return .appTranslocation
        }
        if bundlePath.hasPrefix("/Volumes/") {
            return .diskImage
        }
        if bundlePath.hasPrefix("/Applications/") || bundlePath == "/Applications" {
            return .applications
        }
        let trimmedHome = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        let userApps = trimmedHome + "/Applications"
        if !trimmedHome.isEmpty && (bundlePath.hasPrefix(userApps + "/") || bundlePath == userApps) {
            return .userApplications
        }
        return .other
    }
}

enum DiagnosticLaunchAtLoginStatus: String, Equatable, Sendable {
    case enabled
    case notRegistered
    case requiresApproval
    case notFound
    case unknown

    init(_ status: SMAppService.Status) {
        switch status {
        case .enabled: self = .enabled
        case .notRegistered: self = .notRegistered
        case .requiresApproval: self = .requiresApproval
        case .notFound: self = .notFound
        @unknown default: self = .unknown
        }
    }
}

enum DiagnosticThermalState: String, Equatable, Sendable {
    case nominal
    case fair
    case serious
    case critical
    case unknown

    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .unknown
        }
    }

    var isElevated: Bool {
        self == .serious || self == .critical
    }
}

struct DisplaySummary: Equatable, Sendable {
    let width: Int
    let height: Int
    let scale: Double
    let isMain: Bool

    var formatted: String {
        let scaleText = scale.rounded() == scale ? "\(Int(scale))x" : String(format: "%.2gx", scale)
        return "\(width)x\(height) @\(scaleText)"
    }
}

struct WallpaperServicesSnapshot: Equatable, Sendable {
    let wallpaperAgentRunning: Bool
    let runningExtensions: [String]

    var hasVideoExtension: Bool {
        runningExtensions.contains("WallpaperVideoExtension")
    }

    @MainActor
    static func current() -> WallpaperServicesSnapshot {
        var agentRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.apple.wallpaper.agent"
        }
        var extensions = Set<String>()

        let byteCount = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        if byteCount > 0 {
            let capacity = Int(byteCount) / MemoryLayout<pid_t>.size + 32
            var pids = [pid_t](repeating: 0, count: capacity)
            let actualBytes = proc_listpids(
                UInt32(PROC_ALL_PIDS),
                0,
                &pids,
                Int32(pids.count * MemoryLayout<pid_t>.size)
            )
            let count = max(0, Int(actualBytes) / MemoryLayout<pid_t>.size)
            var pathBuffer = [CChar](repeating: 0, count: 4096)
            for index in 0..<count {
                let pid = pids[index]
                guard pid > 0 else { continue }
                let length = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
                guard length > 0 else { continue }
                let path = String(decoding: pathBuffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                // Restrict strictly to Apple system wallpaper processes to avoid exposing user process names.
                guard path.hasPrefix("/System/Library/"), path.contains("Wallpaper") else { continue }
                let name = URL(fileURLWithPath: path).lastPathComponent
                if name == "WallpaperAgent" {
                    agentRunning = true
                } else if name.hasPrefix("Wallpaper"), name.hasSuffix("Extension") {
                    extensions.insert(name)
                }
            }
        }

        return WallpaperServicesSnapshot(
            wallpaperAgentRunning: agentRunning,
            runningExtensions: extensions.sorted()
        )
    }
}

struct DiagnosticCheck: Equatable, Sendable {
    enum Severity: Int, Comparable, Equatable, Sendable {
        case ok = 0
        case info = 1
        case warning = 2
        case error = 3

        static func < (lhs: Severity, rhs: Severity) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        var reportTag: String {
            switch self {
            case .ok: "OK"
            case .info: "INFO"
            case .warning: "WARN"
            case .error: "ERROR"
            }
        }
    }

    enum Action: Equatable, Sendable {
        case refreshPlayback
        case openWallpaperSettings
        case openBatterySettings
        case openLoginItemsSettings
    }

    let id: String
    let severity: Severity
    let title: String
    let summary: String
    let recommendation: String?
    let action: Action?
    let reportTitle: String
    let reportSummary: String
}

private enum SystemProbe {
    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func isTranslatedByRosetta() -> Bool {
        var translated: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0) == 0 else {
            return false
        }
        return translated == 1
    }
}

struct DiagnosticsReport: Equatable, Sendable {
    let generatedAt: Date
    let appVersion: String
    let commit: String
    let bundleIdentifier: String
    let buildConfiguration: String
    let installLocation: DiagnosticInstallLocation
    let appUptimeSeconds: TimeInterval
    let macOSVersion: String
    let hardwareModel: String
    let architecture: String
    let isTranslatedByRosetta: Bool
    let displays: [DisplaySummary]
    let thermalState: DiagnosticThermalState
    let isLowPowerMode: Bool
    let systemLowPowerMode: Bool
    let reduceMotionEnabled: Bool
    let systemUptimeSeconds: TimeInterval
    let interfaceStatus: WallpaperInterfaceStatus
    let wallpaperServices: WallpaperServicesSnapshot
    let playback: PlaybackController.DiagnosticsSnapshot
    let policy: PlaybackPolicyController.DiagnosticsSnapshot
    let launchAtLoginStatus: DiagnosticLaunchAtLoginStatus
    let launchAtLoginError: String?
    let recentEvents: [DiagnosticEvent]

    init(
        generatedAt: Date = Date(),
        appVersion: String,
        commit: String,
        bundleIdentifier: String = "local.motionpaper.app",
        buildConfiguration: String = "release",
        installLocation: DiagnosticInstallLocation = .applications,
        appUptimeSeconds: TimeInterval = 0,
        macOSVersion: String,
        hardwareModel: String = "unknown",
        architecture: String,
        isTranslatedByRosetta: Bool = false,
        displays: [DisplaySummary] = [],
        thermalState: DiagnosticThermalState = .nominal,
        isLowPowerMode: Bool,
        systemLowPowerMode: Bool? = nil,
        reduceMotionEnabled: Bool = false,
        systemUptimeSeconds: TimeInterval = 0,
        interfaceStatus: WallpaperInterfaceStatus = WallpaperInterfaceStatus(frameworkLoaded: true, missingSymbols: []),
        wallpaperServices: WallpaperServicesSnapshot = WallpaperServicesSnapshot(
            wallpaperAgentRunning: true,
            runningExtensions: ["WallpaperVideoExtension"]
        ),
        playback: PlaybackController.DiagnosticsSnapshot,
        policy: PlaybackPolicyController.DiagnosticsSnapshot = PlaybackPolicyController.DiagnosticsSnapshot(),
        launchAtLoginStatus: DiagnosticLaunchAtLoginStatus = .notRegistered,
        launchAtLoginError: String? = nil,
        recentEvents: [DiagnosticEvent] = []
    ) {
        self.generatedAt = generatedAt
        self.appVersion = appVersion
        self.commit = commit
        self.bundleIdentifier = bundleIdentifier
        self.buildConfiguration = buildConfiguration
        self.installLocation = installLocation
        self.appUptimeSeconds = appUptimeSeconds
        self.macOSVersion = macOSVersion
        self.hardwareModel = hardwareModel
        self.architecture = architecture
        self.isTranslatedByRosetta = isTranslatedByRosetta
        self.displays = displays
        self.thermalState = thermalState
        self.isLowPowerMode = isLowPowerMode
        self.systemLowPowerMode = systemLowPowerMode ?? isLowPowerMode
        self.reduceMotionEnabled = reduceMotionEnabled
        self.systemUptimeSeconds = systemUptimeSeconds
        self.interfaceStatus = interfaceStatus
        self.wallpaperServices = wallpaperServices
        self.playback = playback
        self.policy = policy
        self.launchAtLoginStatus = launchAtLoginStatus
        self.launchAtLoginError = launchAtLoginError
        self.recentEvents = recentEvents
    }

    @MainActor
    static func current(
        bundle: Bundle = .main,
        appLaunchedAt: Date = Date(),
        playback: PlaybackController.DiagnosticsSnapshot,
        policy: PlaybackPolicyController.DiagnosticsSnapshot,
        interfaceStatus: WallpaperInterfaceStatus = NativeWallpaperSession.interfaceStatus(),
        wallpaperServices: WallpaperServicesSnapshot? = nil,
        launchAtLoginStatus: SMAppService.Status = SMAppService.mainApp.status,
        launchAtLoginError: String? = nil,
        recentEvents: [DiagnosticEvent] = [],
        now: Date = Date()
    ) -> DiagnosticsReport {
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        #if DEBUG
        let buildConfig = "debug"
        #else
        let buildConfig = "release"
        #endif
        let version = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "unknown"
        let commit = (bundle.object(forInfoDictionaryKey: "MotionpaperCommit") as? String) ?? "unknown"
        let bundleID = bundle.bundleIdentifier ?? "unknown"
        let installLocation = DiagnosticInstallLocation.classify(bundlePath: bundle.bundlePath)
        let processInfo = ProcessInfo.processInfo
        let mainScreen = NSScreen.main
        let displays = NSScreen.screens.map { screen in
            DisplaySummary(
                width: Int(screen.frame.width.rounded()),
                height: Int(screen.frame.height.rounded()),
                scale: Double(screen.backingScaleFactor),
                isMain: screen == mainScreen
            )
        }
        return DiagnosticsReport(
            generatedAt: now,
            appVersion: version,
            commit: commit,
            bundleIdentifier: bundleID,
            buildConfiguration: buildConfig,
            installLocation: installLocation,
            appUptimeSeconds: max(0, now.timeIntervalSince(appLaunchedAt)),
            macOSVersion: processInfo.operatingSystemVersionString,
            hardwareModel: SystemProbe.sysctlString("hw.model") ?? "unknown",
            architecture: arch,
            isTranslatedByRosetta: SystemProbe.isTranslatedByRosetta(),
            displays: displays,
            thermalState: DiagnosticThermalState(processInfo.thermalState),
            isLowPowerMode: policy.isLowPowerMode,
            systemLowPowerMode: processInfo.isLowPowerModeEnabled,
            reduceMotionEnabled: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            systemUptimeSeconds: max(0, processInfo.systemUptime),
            interfaceStatus: interfaceStatus,
            wallpaperServices: wallpaperServices ?? WallpaperServicesSnapshot.current(),
            playback: playback,
            policy: policy,
            launchAtLoginStatus: DiagnosticLaunchAtLoginStatus(launchAtLoginStatus),
            launchAtLoginError: launchAtLoginError,
            recentEvents: recentEvents
        )
    }

    var checks: [DiagnosticCheck] {
        [
            evaluateInterfaceCheck(),
            evaluatePlaybackCheck(),
            evaluateWallpaperServicesCheck(),
            evaluatePowerCheck(),
            evaluateInstallAndLoginCheck(),
            evaluateEnvironmentCheck(),
        ]
    }

    var overallSeverity: DiagnosticCheck.Severity {
        checks.map(\.severity).max() ?? .ok
    }

    var warningAndErrorCount: Int {
        checks.filter { $0.severity >= .warning }.count
    }

    var formattedText: String {
        var lines: [String] = [
            "Motionpaper Diagnostics",
            "Generated: \(Self.formatISO8601(generatedAt))",
            "",
            "[App]",
            "Version: \(appVersion)",
            "Commit: \(commit)",
            "Bundle ID: \(bundleIdentifier)",
            "Build: \(buildConfiguration)",
            "Install Location: \(installLocation.rawValue)",
            "App Uptime: \(Self.formatDuration(appUptimeSeconds))",
            "",
            "[System]",
            "macOS: \(macOSVersion)",
            "Hardware Model: \(hardwareModel)",
            "Architecture: \(architecture) (\(isTranslatedByRosetta ? "Rosetta 2" : "native"))",
            "Displays: \(Self.describeDisplays(displays))",
            "Thermal State: \(thermalState.rawValue)",
            "Low Power Mode: \(isLowPowerMode ? "On" : "Off") (system: \(systemLowPowerMode ? "On" : "Off"))",
            "Reduce Motion: \(reduceMotionEnabled ? "On" : "Off")",
            "System Uptime: \(Self.formatDuration(systemUptimeSeconds))",
            "",
            "[Wallpaper Interface]",
            "Framework Loaded: \(interfaceStatus.frameworkLoaded ? "Yes" : "No")",
            "Compatible: \(interfaceStatus.isCompatible ? "Yes" : "No")",
            "Resolved Symbols: \(interfaceStatus.resolvedSymbolCount)/\(interfaceStatus.requiredSymbols.count)",
        ]
        if !interfaceStatus.missingSymbols.isEmpty {
            lines.append("Missing Symbols: \(interfaceStatus.missingSymbols.joined(separator: ", "))")
        }
        if let interfaceError = interfaceStatus.errorDescription {
            lines.append("Interface Error: \(interfaceError)")
        }
        lines.append("WallpaperAgent: \(wallpaperServices.wallpaperAgentRunning ? "Running" : "Not detected")")
        let extensionList = wallpaperServices.runningExtensions.isEmpty
            ? "None"
            : wallpaperServices.runningExtensions.joined(separator: ", ")
        lines.append("Wallpaper Extensions: \(extensionList)")

        lines.append("")
        lines.append("[Playback]")
        lines.append("State: \(Self.describe(playback.state))")
        lines.append(
            "Attempts: \(playback.acquisitionAttempts) (succeeded: \(playback.successfulAcquisitions), failed: \(playback.failureCount), consecutive failures: \(playback.consecutiveFailures), timeouts: \(playback.timeoutCount))"
        )
        if let lastSuccessAt = playback.lastSuccessAt {
            let durationSuffix = playback.lastAcquisitionDurationMs.map { " (\($0) ms)" } ?? ""
            lines.append("Last Acquisition: \(Self.formatISO8601(lastSuccessAt))\(durationSuffix)")
        } else {
            lines.append("Last Acquisition: Never")
        }
        lines.append(
            "Wake Events: \(policy.wakeEventsReceived) (refreshed: \(policy.wakeRefreshesTriggered), debounced: \(policy.wakeRefreshesDebounced), ignored low power: \(policy.wakeEventsIgnoredLowPower))"
        )
        if let lastWakeAt = policy.lastWakeAt {
            lines.append("Last Wake: \(Self.formatISO8601(lastWakeAt))")
        }
        if let lastError = playback.lastError {
            let atSuffix = playback.lastFailureAt.map { " (at \(Self.formatISO8601($0)))" } ?? ""
            lines.append("Last Error: \(lastError)\(atSuffix)")
        } else {
            lines.append("Last Error: None")
        }
        if let lastErrorDetail = playback.lastErrorDetail {
            lines.append("Last Error Detail: \(lastErrorDetail)")
        }

        lines.append("")
        lines.append("[Launch at Login]")
        lines.append("Status: \(launchAtLoginStatus.rawValue)")
        lines.append("Last Error: \(launchAtLoginError ?? "None")")

        lines.append("")
        lines.append("[Health Checks]")
        for check in checks {
            lines.append("- [\(check.severity.reportTag)] \(check.reportTitle): \(check.reportSummary)")
        }

        lines.append("")
        lines.append("[Recent Events (\(recentEvents.count))]")
        if recentEvents.isEmpty {
            lines.append("None recorded")
        } else {
            for event in recentEvents {
                lines.append("\(Self.formatISO8601(event.timestamp)) [\(event.category.rawValue)] \(event.message)")
            }
        }

        return lines.joined(separator: "\n")
    }

    private func evaluateInterfaceCheck() -> DiagnosticCheck {
        let title = AppStrings.diagnosticsCheckInterfaceTitle
        if interfaceStatus.isCompatible {
            return DiagnosticCheck(
                id: "interface",
                severity: .ok,
                title: title,
                summary: AppStrings.diagnosticsCheckInterfaceOK(
                    interfaceStatus.resolvedSymbolCount,
                    interfaceStatus.requiredSymbols.count
                ),
                recommendation: nil,
                action: nil,
                reportTitle: "Wallpaper Interface",
                reportSummary: "Available (\(interfaceStatus.resolvedSymbolCount)/\(interfaceStatus.requiredSymbols.count) symbols)"
            )
        }
        let summary = interfaceStatus.frameworkLoaded
            ? AppStrings.diagnosticsCheckInterfaceMissingSymbols(interfaceStatus.missingSymbols.count)
            : AppStrings.diagnosticsCheckInterfaceMissingFramework
        let reportSummary = interfaceStatus.frameworkLoaded
            ? "Missing \(interfaceStatus.missingSymbols.count) symbol(s): \(interfaceStatus.missingSymbols.joined(separator: ", "))"
            : "Wallpaper.framework not loaded"
        return DiagnosticCheck(
            id: "interface",
            severity: .error,
            title: title,
            summary: summary,
            recommendation: AppStrings.diagnosticsCheckInterfaceRecommendation,
            action: nil,
            reportTitle: "Wallpaper Interface",
            reportSummary: reportSummary
        )
    }

    private func evaluatePlaybackCheck() -> DiagnosticCheck {
        let title = AppStrings.diagnosticsCheckPlaybackTitle
        switch playback.state {
        case .enabled:
            return DiagnosticCheck(
                id: "playback",
                severity: .ok,
                title: title,
                summary: AppStrings.diagnosticsCheckPlaybackActive(max(1, playback.successfulAcquisitions)),
                recommendation: nil,
                action: nil,
                reportTitle: "Playback Session",
                reportSummary: "Active (acquisitions: \(playback.successfulAcquisitions))"
            )
        case .disabled where isLowPowerMode:
            return DiagnosticCheck(
                id: "playback",
                severity: .info,
                title: title,
                summary: AppStrings.diagnosticsCheckPlaybackLowPower,
                recommendation: AppStrings.diagnosticsCheckPlaybackLowPowerRecommendation,
                action: .openBatterySettings,
                reportTitle: "Playback Session",
                reportSummary: "Paused for Low Power Mode"
            )
        case .disabled where !policy.isStarted:
            return DiagnosticCheck(
                id: "playback",
                severity: .info,
                title: title,
                summary: AppStrings.diagnosticsCheckPlaybackNotStarted,
                recommendation: nil,
                action: nil,
                reportTitle: "Playback Session",
                reportSummary: "Not started (offline check)"
            )
        case .disabled:
            return DiagnosticCheck(
                id: "playback",
                severity: .warning,
                title: title,
                summary: AppStrings.diagnosticsCheckPlaybackStopped,
                recommendation: AppStrings.diagnosticsCheckPlaybackStoppedRecommendation,
                action: .refreshPlayback,
                reportTitle: "Playback Session",
                reportSummary: "Stopped"
            )
        case .starting:
            return DiagnosticCheck(
                id: "playback",
                severity: .info,
                title: title,
                summary: AppStrings.diagnosticsCheckPlaybackStarting,
                recommendation: nil,
                action: nil,
                reportTitle: "Playback Session",
                reportSummary: "Starting"
            )
        case .retrying(let message):
            return DiagnosticCheck(
                id: "playback",
                severity: .warning,
                title: title,
                summary: AppStrings.diagnosticsCheckPlaybackRetrying(max(1, playback.consecutiveFailures), message),
                recommendation: AppStrings.diagnosticsCheckPlaybackRetryingRecommendation,
                action: .refreshPlayback,
                reportTitle: "Playback Session",
                reportSummary: "Retrying (consecutive failures: \(playback.consecutiveFailures)): \(message)"
            )
        case .failed(let message):
            return DiagnosticCheck(
                id: "playback",
                severity: .error,
                title: title,
                summary: AppStrings.diagnosticsCheckPlaybackFailed(message),
                recommendation: AppStrings.diagnosticsCheckPlaybackFailedRecommendation,
                action: nil,
                reportTitle: "Playback Session",
                reportSummary: "Failed: \(message)"
            )
        }
    }

    private func evaluateWallpaperServicesCheck() -> DiagnosticCheck {
        let title = AppStrings.diagnosticsCheckServicesTitle
        if !wallpaperServices.wallpaperAgentRunning {
            return DiagnosticCheck(
                id: "wallpaperServices",
                severity: .warning,
                title: title,
                summary: AppStrings.diagnosticsCheckServicesAgentMissing,
                recommendation: AppStrings.diagnosticsCheckServicesAgentMissingRecommendation,
                action: .openWallpaperSettings,
                reportTitle: "Wallpaper Services",
                reportSummary: "WallpaperAgent not detected"
            )
        }
        if wallpaperServices.hasVideoExtension {
            return DiagnosticCheck(
                id: "wallpaperServices",
                severity: .ok,
                title: title,
                summary: AppStrings.diagnosticsCheckServicesVideoActive,
                recommendation: nil,
                action: nil,
                reportTitle: "Wallpaper Services",
                reportSummary: "WallpaperAgent + WallpaperVideoExtension running"
            )
        }
        let summary = wallpaperServices.runningExtensions.isEmpty
            ? AppStrings.diagnosticsCheckServicesNoVideoExtensionNone
            : AppStrings.diagnosticsCheckServicesNoVideoExtension(
                wallpaperServices.runningExtensions.joined(separator: ", ")
            )
        let reportSummary = wallpaperServices.runningExtensions.isEmpty
            ? "WallpaperAgent running; WallpaperVideoExtension not detected"
            : "WallpaperAgent running; WallpaperVideoExtension not detected (active: \(wallpaperServices.runningExtensions.joined(separator: ", ")))"
        return DiagnosticCheck(
            id: "wallpaperServices",
            severity: .warning,
            title: title,
            summary: summary,
            recommendation: AppStrings.diagnosticsCheckServicesNoVideoRecommendation,
            action: .openWallpaperSettings,
            reportTitle: "Wallpaper Services",
            reportSummary: reportSummary
        )
    }

    private func evaluatePowerCheck() -> DiagnosticCheck {
        let title = AppStrings.diagnosticsCheckPowerTitle
        if isLowPowerMode != systemLowPowerMode {
            return DiagnosticCheck(
                id: "power",
                severity: .warning,
                title: title,
                summary: AppStrings.diagnosticsCheckPowerMismatch,
                recommendation: AppStrings.diagnosticsCheckPowerMismatchRecommendation,
                action: nil,
                reportTitle: "Power & Thermal",
                reportSummary: "Low Power Mode mismatch (app: \(isLowPowerMode ? "On" : "Off"), system: \(systemLowPowerMode ? "On" : "Off"))"
            )
        }
        if thermalState.isElevated {
            return DiagnosticCheck(
                id: "power",
                severity: .warning,
                title: title,
                summary: AppStrings.diagnosticsCheckPowerThermalWarning(thermalState.rawValue),
                recommendation: AppStrings.diagnosticsCheckPowerThermalRecommendation,
                action: nil,
                reportTitle: "Power & Thermal",
                reportSummary: "Elevated thermal state (\(thermalState.rawValue)), Low Power Mode \(isLowPowerMode ? "On" : "Off")"
            )
        }
        if isLowPowerMode {
            return DiagnosticCheck(
                id: "power",
                severity: .info,
                title: title,
                summary: AppStrings.diagnosticsCheckPowerLowPowerOn,
                recommendation: nil,
                action: .openBatterySettings,
                reportTitle: "Power & Thermal",
                reportSummary: "Low Power Mode On, thermal \(thermalState.rawValue)"
            )
        }
        return DiagnosticCheck(
            id: "power",
            severity: .ok,
            title: title,
            summary: AppStrings.diagnosticsCheckPowerOK,
            recommendation: nil,
            action: nil,
            reportTitle: "Power & Thermal",
            reportSummary: "Low Power Mode Off, thermal \(thermalState.rawValue)"
        )
    }

    private func evaluateInstallAndLoginCheck() -> DiagnosticCheck {
        let title = AppStrings.diagnosticsCheckInstallTitle
        if installLocation.needsRelocation {
            return DiagnosticCheck(
                id: "installAndLogin",
                severity: .warning,
                title: title,
                summary: AppStrings.diagnosticsCheckInstallTranslocated,
                recommendation: AppStrings.diagnosticsCheckInstallTranslocatedRecommendation,
                action: nil,
                reportTitle: "Install & Login Item",
                reportSummary: "Running from \(installLocation.rawValue); Launch at Login: \(launchAtLoginStatus.rawValue)"
            )
        }
        if let launchAtLoginError {
            return DiagnosticCheck(
                id: "installAndLogin",
                severity: .warning,
                title: title,
                summary: AppStrings.diagnosticsCheckInstallLoginError(launchAtLoginError),
                recommendation: AppStrings.loginApprovalTooltip,
                action: .openLoginItemsSettings,
                reportTitle: "Install & Login Item",
                reportSummary: "\(installLocation.rawValue); Launch at Login error: \(launchAtLoginError)"
            )
        }
        if launchAtLoginStatus == .requiresApproval {
            return DiagnosticCheck(
                id: "installAndLogin",
                severity: .warning,
                title: title,
                summary: AppStrings.diagnosticsCheckInstallNeedsApproval,
                recommendation: AppStrings.loginApprovalTooltip,
                action: .openLoginItemsSettings,
                reportTitle: "Install & Login Item",
                reportSummary: "\(installLocation.rawValue); Launch at Login requires approval"
            )
        }
        return DiagnosticCheck(
            id: "installAndLogin",
            severity: .ok,
            title: title,
            summary: AppStrings.diagnosticsCheckInstallOK(installLocation.rawValue, launchAtLoginStatus.rawValue),
            recommendation: nil,
            action: nil,
            reportTitle: "Install & Login Item",
            reportSummary: "\(installLocation.rawValue), Launch at Login: \(launchAtLoginStatus.rawValue)"
        )
    }

    private func evaluateEnvironmentCheck() -> DiagnosticCheck {
        let title = AppStrings.diagnosticsCheckEnvironmentTitle
        if displays.isEmpty {
            return DiagnosticCheck(
                id: "environment",
                severity: .warning,
                title: title,
                summary: AppStrings.diagnosticsCheckEnvironmentNoDisplays,
                recommendation: nil,
                action: nil,
                reportTitle: "Displays & Accessibility",
                reportSummary: "0 displays detected, Reduce Motion \(reduceMotionEnabled ? "On" : "Off")"
            )
        }
        if reduceMotionEnabled {
            return DiagnosticCheck(
                id: "environment",
                severity: .info,
                title: title,
                summary: AppStrings.diagnosticsCheckEnvironmentReduceMotion(displays.count),
                recommendation: AppStrings.diagnosticsCheckEnvironmentReduceMotionRecommendation,
                action: nil,
                reportTitle: "Displays & Accessibility",
                reportSummary: "\(displays.count) display(s), Reduce Motion On"
            )
        }
        return DiagnosticCheck(
            id: "environment",
            severity: .ok,
            title: title,
            summary: AppStrings.diagnosticsCheckEnvironmentOK(displays.count),
            recommendation: nil,
            action: nil,
            reportTitle: "Displays & Accessibility",
            reportSummary: "\(displays.count) display(s), Reduce Motion Off"
        )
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

    private static func describeDisplays(_ displays: [DisplaySummary]) -> String {
        guard !displays.isEmpty else { return "0" }
        let details = displays.map(\.formatted).joined(separator: ", ")
        return "\(displays.count) (\(details))"
    }

    static func formatISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        let secs = total % 60
        if days > 0 {
            return "\(days)d \(hours)h \(minutes)m"
        }
        if hours > 0 {
            return "\(hours)h \(minutes)m \(secs)s"
        }
        if minutes > 0 {
            return "\(minutes)m \(secs)s"
        }
        return "\(secs)s"
    }
}
