#if DEBUG
import AppKit
import Foundation
import PlaybackCore
import ServiceManagement

extension AppDelegate {
    private var verificationOutput: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["MOTIONPAPER_VERIFICATION_DIRECTORY"] ?? "/tmp/motionpaper-verification")
    }

    func verifyPlaybackLaunch() async {
        do {
            var deadline = ContinuousClock.now + .seconds(10)
            while playback.state == .starting, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            if CommandLine.arguments.contains("--verify-playback-retry") {
                guard case let .retrying(message) = playback.state,
                      !message.isEmpty,
                      statusItem.symbolView.warningEnabled,
                      statusItem.symbolView.toolTip == "Motionpaper\n\(AppStrings.playbackRetrying)\n\(message)",
                      statusItem.menuItem(StatusItemController.MenuItemID.copyDiagnostics)?.isHidden == false else {
                    throw NSError(domain: "MotionpaperVerification", code: 6,
                                  userInfo: [NSLocalizedDescriptionKey: "Playback failure did not schedule the first automatic retry"])
                }
                deadline = ContinuousClock.now + .seconds(10)
                while playback.state != .enabled, ContinuousClock.now < deadline {
                    if case .failed = playback.state { break }
                    if playback.state == .disabled { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                guard playback.state == .enabled,
                      statusItem.symbolView.playbackEnabled,
                      !statusItem.symbolView.warningEnabled,
                      !statusItem.symbolView.warningAnimationEnabled,
                      statusItem.menuItem(StatusItemController.MenuItemID.copyDiagnostics)?.isHidden == true,
                      statusItem.symbolView.toolTip == "Motionpaper" else {
                    throw NSError(domain: "MotionpaperVerification", code: 8,
                                  userInfo: [NSLocalizedDescriptionKey: "Playback did not recover automatically after retry"])
                }
            }
            try FileManager.default.createDirectory(at: verificationOutput, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: [
                "phase": "readyToQuit", "state": String(describing: playback.state),
                "pid": ProcessInfo.processInfo.processIdentifier,
            ])
            try data.write(to: verificationOutput.appendingPathComponent("verification.json"), options: .atomic)
            NSApp.terminate(nil)
        } catch {
            fputs("Unable to verify playback launch: \(error)\n", stderr)
            exit(1)
        }
    }

    @MainActor
    func verifyUI() async {
        let output = verificationOutput
        var observations: [String: Any] = [:]
        func record(_ phase: String) throws {
            observations["phase"] = phase
            observations["pid"] = ProcessInfo.processInfo.processIdentifier
            observations["state"] = String(describing: playback.state)
            observations["menuItems"] = statusItem.menu.items.filter { !$0.isHidden }.map(\.title)
            observations["menuItemIdentifiers"] = statusItem.menu.items.filter { !$0.isHidden }.compactMap { $0.identifier?.rawValue }
            observations["hasCheckedMenuItem"] = statusItem.menu.items.contains { $0.state != .off }
            observations["iconEnabled"] = statusItem.symbolView.playbackEnabled
            observations["iconOpacity"] = statusItem.symbolView.alphaValue
            observations["ribbonOpacity"] = statusItem.symbolView.currentRibbonOpacity
            observations["warningEnabled"] = statusItem.symbolView.warningEnabled
            observations["warningAnimationEnabled"] = statusItem.symbolView.warningAnimationEnabled
            observations["warningOpacity"] = statusItem.symbolView.currentWarningOpacity
            observations["timestamp"] = Date().timeIntervalSince1970
            observations["menuBarWindowTitle"] = statusItem.symbolView.window?.title
            let data = try JSONSerialization.data(withJSONObject: observations, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: output.appendingPathComponent("verification.json"), options: .atomic)
        }
        func waitUntilEnabled() async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while playback.state == .starting, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard playback.state == .enabled else {
                throw NSError(domain: "MotionpaperVerification", code: 1, userInfo: [NSLocalizedDescriptionKey: "Native playback did not become enabled"])
            }
        }
        func snapshot(_ name: String) throws {
            // Capture the containing button so the image view's alpha is composited.
            let view = statusItem.symbolView.superview ?? statusItem.symbolView
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let data = bitmap.representation(using: .png, properties: [:]) {
                try data.write(to: output.appendingPathComponent(name + ".png"))
            }
        }
        do {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try await waitUntilEnabled()
            let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
            let titles = windows.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == ProcessInfo.processInfo.processIdentifier }
                .compactMap { $0[kCGWindowName as String] as? String }
            observations["windowTitles"] = titles
            let statusWindowTitleMatches = statusItem.symbolView.window?.title == StatusItemController.identifier
            // macOS 26+ manages menu bar extras through system-hosted scenes and may omit kCGWindowName for the app PID.
            let requiresCGWindowTitle = ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26 || !titles.isEmpty
            let cgWindowIdentityMatches = !requiresCGWindowTitle || titles.contains(StatusItemController.identifier)
            statusItem.updateLaunchAtLogin(SMAppService.mainApp.status)
            let visibleItems = statusItem.menu.items.filter { !$0.isHidden }
            guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  !version.isEmpty else {
                throw NSError(domain: "MotionpaperVerification", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Missing application version"])
            }
            let loginStatus = SMAppService.mainApp.status
            let loginTitle: String
            switch loginStatus {
            case .enabled: loginTitle = AppStrings.launchAtLoginEnabled
            case .requiresApproval: loginTitle = AppStrings.launchAtLoginRequiresApproval
            default: loginTitle = AppStrings.launchAtLoginDisabled
            }
            var expectedMenuItems = [
                AppStrings.version(version),
                "",
                AppStrings.openDiagnostics,
                AppStrings.openRepository,
                "",
                loginTitle,
            ]
            if loginStatus == .requiresApproval { expectedMenuItems.append(AppStrings.loginApprovalOpenSettings) }
            expectedMenuItems.append(contentsOf: ["", AppStrings.quitApp])
            let separatorOffsets = loginStatus == .requiresApproval ? [1, 4, 7] : [1, 4, 6]
            guard visibleItems.map(\.title) == expectedMenuItems,
                  visibleItems.enumerated().filter({ $0.element.isSeparatorItem }).map(\.offset) == separatorOffsets,
                  visibleItems.first?.identifier == StatusItemController.MenuItemID.version,
                  visibleItems.first?.isEnabled == false,
                  visibleItems.first?.action == nil,
                  visibleItems.allSatisfy({ $0.state == .off }),
                  statusItem.menuItem(StatusItemController.MenuItemID.diagnostics)?.isHidden == false,
                  statusItem.menuItem(StatusItemController.MenuItemID.retryPlayback)?.isHidden == true,
                  statusItem.menuItem(StatusItemController.MenuItemID.copyDiagnostics)?.isHidden == true,
                  statusItem.symbolView.playbackEnabled,
                  !statusItem.symbolView.warningEnabled,
                  !statusItem.symbolView.warningAnimationEnabled,
                  statusWindowTitleMatches,
                  cgWindowIdentityMatches,
                  let quit = statusItem.menuItem(StatusItemController.MenuItemID.quit) else {
                throw NSError(domain: "MotionpaperVerification", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected automatic playback, diagnostics/login/repository/quit actions, and stable CGWindow identity"])
            }
            try verifyApplicationMenu()
            observations["applicationMenuVerified"] = true
            try record("enabled")
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            var samples: [[String: Any]] = []
            var ribbonAnimationObserved = reduceMotion
            for index in 0..<24 {
                samples.append(["time": Date().timeIntervalSince1970,
                                "opacity": statusItem.symbolView.currentRibbonOpacity])
                if !ribbonAnimationObserved, index >= 2 {
                    let opacities = samples.compactMap { $0["opacity"] as? Float }
                    if let low = opacities.min(), let high = opacities.max(), high - low > 0.1 {
                        ribbonAnimationObserved = true
                        break
                    }
                } else if reduceMotion, index >= 2 {
                    break
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            observations["animationSamples"] = samples
            observations["reduceMotion"] = reduceMotion
            if !ribbonAnimationObserved {
                throw NSError(domain: "MotionpaperVerification", code: 4,
                              userInfo: [NSLocalizedDescriptionKey: "The ribbon playback animation is not running"])
            }
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                statusItem.symbolView.appearance = NSAppearance(named: appearance)
                try await Task.sleep(for: .milliseconds(100))
                try snapshot("enabled-" + name)
            }
            statusItem.symbolView.appearance = nil
            statusItem.update(.failed("Warning symbol verification"))
            var warningSamples: [[String: Any]] = []
            var showsRibbon = false
            var showsWarning = false
            for _ in 0..<25 {
                try await Task.sleep(for: .milliseconds(100))
                let ribbon = statusItem.symbolView.currentRibbonOpacity
                let warning = statusItem.symbolView.currentWarningOpacity
                warningSamples.append(["ribbon": ribbon, "warning": warning])
                if ribbon > 0.9 && warning < 0.1 { showsRibbon = true }
                if warning > 0.9 && ribbon < 0.1 { showsWarning = true }
                if showsWarning && (reduceMotion || showsRibbon) { break }
            }
            observations["warningSamples"] = warningSamples
            guard showsWarning, reduceMotion || showsRibbon else {
                throw NSError(domain: "MotionpaperVerification", code: 16,
                              userInfo: [NSLocalizedDescriptionKey: "The warning indicator did not display the expected symbols"])
            }
            statusItem.update(playback.state)
            try record("readyToQuit")
            // Exercise the real menu action and applicationWillTerminate cleanup.
            statusItem.menu.performActionForItem(at: statusItem.menu.index(of: quit))
        } catch {
            observations["error"] = String(describing: error)
            try? record("failed")
            NSApp.terminate(nil)
        }
    }

    private func verifyApplicationMenu() throws {
        let originalOpen = statusItem.onOpenRepository
        let originalOpenDiagnostics = statusItem.onOpenDiagnostics
        let originalCopyDiagnostics = statusItem.onCopyDiagnostics
        let originalRetryPlayback = statusItem.onRetryPlayback
        defer {
            statusItem.onOpenRepository = originalOpen
            statusItem.onOpenDiagnostics = originalOpenDiagnostics
            statusItem.onCopyDiagnostics = originalCopyDiagnostics
            statusItem.onRetryPlayback = originalRetryPlayback
            statusItem.updateRepositoryError(nil)
            statusItem.updateLowPowerMode(false)
            statusItem.update(playback.state)
            statusItem.updateLaunchAtLogin(SMAppService.mainApp.status)
        }
        func require(_ valid: Bool) throws {
            guard valid else {
                throw NSError(domain: "MotionpaperVerification", code: 5,
                              userInfo: [NSLocalizedDescriptionKey: "Login item states or repository action are incorrect"])
            }
        }
        func requirePlaybackIndicator(playback: Bool, warning: Bool) throws {
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            guard statusItem.symbolView.playbackEnabled == playback,
                  statusItem.symbolView.warningEnabled == warning,
                  statusItem.symbolView.warningAnimationEnabled == (warning && !reduceMotion) else {
                throw NSError(domain: "MotionpaperVerification", code: 15,
                              userInfo: [NSLocalizedDescriptionKey: "Playback warning indicator is incorrect"])
            }
        }
        guard let login = statusItem.menuItem(StatusItemController.MenuItemID.launchAtLogin),
              let approvalItem = statusItem.menuItem(StatusItemController.MenuItemID.loginApproval),
              let repositoryItem = statusItem.menuItem(StatusItemController.MenuItemID.repository),
              let statusRow = statusItem.menuItem(StatusItemController.MenuItemID.playbackStatus),
              let retryItem = statusItem.menuItem(StatusItemController.MenuItemID.retryPlayback),
              let openDiagnosticsItem = statusItem.menuItem(StatusItemController.MenuItemID.diagnostics),
              let diagnosticsItem = statusItem.menuItem(StatusItemController.MenuItemID.copyDiagnostics) else {
            try require(false)
            return
        }
        try require(login.action != nil && login.target === statusItem)
        let statuses: [(SMAppService.Status, String, String?, Bool)] = [
            (.notRegistered, AppStrings.launchAtLoginDisabled, nil, false),
            (.notFound, AppStrings.launchAtLoginDisabled, nil, false),
            (.enabled, AppStrings.launchAtLoginEnabled, nil, false),
            (.requiresApproval, AppStrings.launchAtLoginRequiresApproval, AppStrings.loginApprovalTooltip, true),
        ]
        for (status, title, toolTip, showsApproval) in statuses {
            statusItem.updateLaunchAtLogin(status)
            try require(login.title == title && login.state == .off && login.isEnabled == true
                        && login.toolTip == toolTip
                        && approvalItem.title == AppStrings.loginApprovalOpenSettings
                        && approvalItem.isHidden == !showsApproval)
        }
        statusItem.menuWillOpen(statusItem.menu)
        let actualLoginStatus = SMAppService.mainApp.status
        let actualLoginTitle: String
        switch actualLoginStatus {
        case .enabled: actualLoginTitle = AppStrings.launchAtLoginEnabled
        case .requiresApproval: actualLoginTitle = AppStrings.launchAtLoginRequiresApproval
        default: actualLoginTitle = AppStrings.launchAtLoginDisabled
        }
        try require(login.title == actualLoginTitle && login.state == .off
                    && approvalItem.isHidden == (actualLoginStatus != .requiresApproval))
        var opens = 0
        statusItem.onOpenRepository = { opens += 1 }
        statusItem.menu.performActionForItem(at: statusItem.menu.index(of: repositoryItem))
        try require(opens == 1)
        let repositoryError = "The repository could not be opened"
        statusItem.updateRepositoryError(repositoryError)
        try require(repositoryItem.title == AppStrings.openRepositoryFailedRetry
                    && repositoryItem.isEnabled && repositoryItem.toolTip == repositoryError)
        statusItem.menu.performActionForItem(at: statusItem.menu.index(of: repositoryItem))
        try require(opens == 2)
        statusItem.updateRepositoryError(nil)
        try require(repositoryItem.title == AppStrings.openRepository && repositoryItem.toolTip == nil)

        var diagnosticsOpened = 0
        statusItem.onOpenDiagnostics = { diagnosticsOpened += 1 }
        try require(!openDiagnosticsItem.isHidden && openDiagnosticsItem.isEnabled)
        statusItem.menu.performActionForItem(at: statusItem.menu.index(of: openDiagnosticsItem))
        try require(diagnosticsOpened == 1)

        var diagnosticsCopied = 0
        statusItem.onCopyDiagnostics = { diagnosticsCopied += 1 }
        var retriesTriggered = 0
        statusItem.onRetryPlayback = { retriesTriggered += 1 }

        let diagnostic = "Native playback acquisition failed"
        let fatalDiagnostic = "Native wallpaper playback is unsupported"
        let longDiagnostic = String(repeating: "Wallpaper service did not respond.", count: 8)
        func requirePlaybackState(_ state: PlaybackController.State, title: String?,
                                  failure: String? = nil,
                                  playback: Bool = false, warning: Bool = false,
                                  showsDiagnostics: Bool = false) throws {
            statusItem.update(state)
            let visibleItems = statusItem.menu.items.filter { !$0.isHidden }
            let toolTip = (["Motionpaper"] + (title.map { [$0] } ?? []) + (failure.map { [$0] } ?? [])).joined(separator: "\n")
            guard visibleItems.count > 2,
                  statusRow.isHidden == (title == nil),
                  retryItem.isHidden == !showsDiagnostics,
                  diagnosticsItem.isHidden == !showsDiagnostics,
                  !openDiagnosticsItem.isHidden,
                  !statusRow.isEnabled, statusRow.action == nil,
                  statusRow.state == .off, statusRow.title == (title ?? ""), statusRow.toolTip == toolTip,
                  statusItem.symbolView.toolTip == toolTip,
                  statusItem.symbolView.superview?.toolTip == toolTip,
                  !statusItem.symbolView.subviews.isEmpty,
                  statusItem.symbolView.subviews.allSatisfy({ $0.toolTip == toolTip }) else {
                throw NSError(domain: "MotionpaperVerification", code: 17,
                              userInfo: [NSLocalizedDescriptionKey: "Playback menu or tooltips are incorrect for \(String(describing: title))"])
            }
            try requirePlaybackIndicator(playback: playback, warning: warning)
        }
        let normalStates: [(PlaybackController.State, String?, Bool)] = [
            (.starting, AppStrings.playbackStarting, false),
            (.enabled, nil, true),
            (.disabled, AppStrings.playbackStopped, false),
        ]
        for (state, title, playback) in normalStates {
            try requirePlaybackState(.retrying(diagnostic),
                                     title: AppStrings.playbackRetrying, failure: diagnostic,
                                     warning: true, showsDiagnostics: true)
            try requirePlaybackState(state, title: title, playback: playback)
            try requirePlaybackState(.failed(longDiagnostic), title: AppStrings.playbackFailed,
                                     failure: longDiagnostic, warning: true, showsDiagnostics: true)
            try requirePlaybackState(state, title: title, playback: playback)
        }
        statusItem.updateLowPowerMode(true)
        try requirePlaybackState(.disabled, title: AppStrings.playbackLowPowerPaused, playback: false)
        statusItem.updateLowPowerMode(false)

        try requirePlaybackState(.retrying(longDiagnostic), title: AppStrings.playbackRetrying,
                                 failure: longDiagnostic, warning: true, showsDiagnostics: true)
        try requirePlaybackState(.failed(fatalDiagnostic), title: AppStrings.playbackFailed,
                                 failure: fatalDiagnostic, warning: true, showsDiagnostics: true)
        statusItem.menu.performActionForItem(at: statusItem.menu.index(of: retryItem))
        try require(retriesTriggered == 1)
        statusItem.menu.performActionForItem(at: statusItem.menu.index(of: diagnosticsItem))
        try require(diagnosticsCopied == 1 && diagnosticsItem.title == AppStrings.diagnosticsCopied)

        // Verify diagnostics report generation and window rendering without leaving a window open.
        let report = makeDiagnosticsReport()
        try require(report.checks.count == 6 && report.formattedText.contains("[Health Checks]"))
        let windowController = DiagnosticsWindowController(
            reportProvider: { report },
            onRefreshPlayback: {},
            onCopyReport: { _ in },
            onExportReport: { _, _ in },
            onReportIssue: { _ in },
            onCheckAction: { _ in }
        )
        windowController.refresh()
        windowController.close()

        guard let address = Bundle.main.object(forInfoDictionaryKey: "MotionpaperRepositoryURL") as? String,
              let url = URL(string: address) else {
            try require(false)
            return
        }
        try require(url.scheme == "https" && url.host == "github.com" && url.pathComponents.count == 3)
    }

    func verifyTermination() {
        let path = verificationOutput.appendingPathComponent("verification.json")
        do {
            let data = try Data(contentsOf: path)
            var observations = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            observations["shutdownState"] = String(describing: playback.state)
            observations["shutdownIconEnabled"] = statusItem.symbolView.playbackEnabled
            if observations["error"] == nil {
                observations["phase"] = "terminated"
            }
            let result = try JSONSerialization.data(withJSONObject: observations, options: [.prettyPrinted, .sortedKeys])
            try result.write(to: path, options: .atomic)
        } catch {
            fputs("Unable to record termination verification: \(error)\n", stderr)
        }
    }
}
#endif
