#if DEBUG
import AppKit
import Foundation
import PlaybackCore
import ServiceManagement
import UpdateCore

extension AppDelegate {
    private var verificationOutput: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["MOTIONPAPER_VERIFICATION_DIRECTORY"] ?? "/tmp/motionpaper-verification")
    }

    func verifyUpdateTermination() {
        func recordReady(menuOnlyVerified: Bool = false, updateTitle: String? = nil,
                         updateIdentifier: String? = nil,
                         updateToolTip: String? = nil, visibleTitledWindows: Int? = nil) throws {
            var observations: [String: Any] = [
                "phase": "readyToQuit", "pid": ProcessInfo.processInfo.processIdentifier,
                "menuOnlyVerified": menuOnlyVerified,
            ]
            if let updateTitle { observations["updateMenuTitle"] = updateTitle }
            if let updateIdentifier { observations["updateMenuIdentifier"] = updateIdentifier }
            if let updateToolTip { observations["updateMenuToolTip"] = updateToolTip }
            if let visibleTitledWindows { observations["visibleTitledWindows"] = visibleTitledWindows }
            let data = try JSONSerialization.data(withJSONObject: observations)
            try data.write(to: verificationOutput.appendingPathComponent("verification.json"), options: .atomic)
        }
        do {
            try FileManager.default.createDirectory(at: verificationOutput, withIntermediateDirectories: true)
            updates.onStateChange = { [weak self] state in self?.statusItem.update(state) }
            statusItem.onMenuWillOpen = { [weak self] in self?.updates.menuWillOpen() }
            updates.start()
            if CommandLine.arguments.contains("--verify-menu-only") {
                Task { @MainActor in
                    do {
                        @MainActor
                        func waitForCheckFailure() async throws -> String {
                            let deadline = ContinuousClock.now + .seconds(5)
                            while ContinuousClock.now < deadline {
                                if case let .checkFailed(message) = updates.state { return message }
                                try await Task.sleep(for: .milliseconds(10))
                            }
                            throw NSError(domain: "MotionpaperVerification", code: 9,
                                          userInfo: [NSLocalizedDescriptionKey: "The update check did not expose a retry state"])
                        }

                        guard case .idle = updates.state else {
                            throw NSError(domain: "MotionpaperVerification", code: 13,
                                          userInfo: [NSLocalizedDescriptionKey: "An update check started before the menu opened"])
                        }
                        statusItem.menuWillOpen(statusItem.menu)
                        guard case .checking = updates.state else {
                            throw NSError(domain: "MotionpaperVerification", code: 10,
                                          userInfo: [NSLocalizedDescriptionKey: "Opening the menu did not start an update check"])
                        }
                        _ = try await waitForCheckFailure()
                        statusItem.menuWillOpen(statusItem.menu)
                        guard case .checking = updates.state else {
                            throw NSError(domain: "MotionpaperVerification", code: 14,
                                          userInfo: [NSLocalizedDescriptionKey: "Reopening the menu did not retry the update check"])
                        }
                        let message = try await waitForCheckFailure()
                        statusItem.update(.idle)
                        try verifyUpdateMenu()
                        let failure = UpdateController.State.checkFailed(message)
                        statusItem.update(failure)
                        guard let updateItem = statusItem.menuItem(StatusItemController.MenuItemID.update),
                              updateItem.title == AppStrings.updateCheckFailedRetry,
                              updateItem.isEnabled, updateItem.toolTip == message else {
                            throw NSError(domain: "MotionpaperVerification", code: 11,
                                          userInfo: [NSLocalizedDescriptionKey: "The failed check did not appear as a retryable menu item"])
                        }
                        let visibleTitledWindows = NSApp.windows.filter {
                            $0.isVisible && $0.styleMask.contains(.titled)
                        }.count
                        guard visibleTitledWindows == 0 else {
                            throw NSError(domain: "MotionpaperVerification", code: 12,
                                          userInfo: [NSLocalizedDescriptionKey: "Menu-only update verification opened a titled window"])
                        }
                        try recordReady(menuOnlyVerified: true, updateTitle: updateItem.title,
                                        updateIdentifier: updateItem.identifier?.rawValue,
                                        updateToolTip: updateItem.toolTip,
                                        visibleTitledWindows: visibleTitledWindows)
                    } catch {
                        fputs("Unable to verify menu-only update behavior: \(error)\n", stderr)
                        exit(1)
                    }
                }
                return
            }
            try recordReady()
            if CommandLine.arguments.contains("--verify-external-termination") { return }
            // Keep real asynchronous cleanup pending when the update task asks AppKit to quit.
            guard updates.stop() != nil else { throw UpdateError.installerUnavailable }
            RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        } catch {
            fputs("Unable to verify update termination: \(error)\n", stderr)
            exit(1)
        }
    }

    func verifyUpdateLaunch() async {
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
            fputs("Unable to verify update launch: \(error)\n", stderr)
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
            statusItem.updateLaunchAtLogin(SMAppService.mainApp.status)
            let visibleItems = statusItem.menu.items.filter { !$0.isHidden }
            let versionTitle = Bundle.main.object(forInfoDictionaryKey: "MotionpaperReleaseChannel") as? String == "stable"
                ? AppStrings.versionStable(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                : AppStrings.versionAutobuild
            let loginStatus = SMAppService.mainApp.status
            let loginTitle: String
            switch loginStatus {
            case .enabled: loginTitle = AppStrings.launchAtLoginEnabled
            case .requiresApproval: loginTitle = AppStrings.launchAtLoginRequiresApproval
            default: loginTitle = AppStrings.launchAtLoginDisabled
            }
            var expectedMenuItems = [versionTitle, "", AppStrings.checkForUpdates, AppStrings.openRepository, "", loginTitle]
            if loginStatus == .requiresApproval { expectedMenuItems.append(AppStrings.loginApprovalOpenSettings) }
            expectedMenuItems.append(contentsOf: ["", AppStrings.quitApp])
            let separatorOffsets = loginStatus == .requiresApproval ? [1, 4, 7] : [1, 4, 6]
            guard visibleItems.map(\.title) == expectedMenuItems,
                  visibleItems.enumerated().filter({ $0.element.isSeparatorItem }).map(\.offset) == separatorOffsets,
                  visibleItems.first?.identifier == StatusItemController.MenuItemID.version,
                  visibleItems.first?.isEnabled == false,
                  visibleItems.first?.action == nil,
                  visibleItems.allSatisfy({ $0.state == .off }),
                  statusItem.menuItem(StatusItemController.MenuItemID.stableRelease)?.isHidden == true,
                  statusItem.menuItem(StatusItemController.MenuItemID.copyDiagnostics)?.isHidden == true,
                  statusItem.symbolView.playbackEnabled,
                  !statusItem.symbolView.warningEnabled,
                  !statusItem.symbolView.warningAnimationEnabled,
                  titles.contains(StatusItemController.identifier),
                  let quit = statusItem.menuItem(StatusItemController.MenuItemID.quit) else {
                throw NSError(domain: "MotionpaperVerification", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected automatic playback, login/repository/update/quit actions, and stable CGWindow identity"])
            }
            try verifyApplicationMenu()
            observations["applicationMenuVerified"] = true
            try verifyUpdateMenu()
            observations["updateMenuVerified"] = true
            try record("enabled")
            var samples: [[String: Any]] = []
            for _ in 0..<16 {
                samples.append(["time": Date().timeIntervalSince1970,
                                "opacity": statusItem.symbolView.currentRibbonOpacity])
                try await Task.sleep(for: .milliseconds(150))
            }
            observations["animationSamples"] = samples
            observations["reduceMotion"] = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let opacities = samples.compactMap { $0["opacity"] as? Float }
                guard let low = opacities.min(), let high = opacities.max(), high - low > 0.1 else {
                    throw NSError(domain: "MotionpaperVerification", code: 4,
                                  userInfo: [NSLocalizedDescriptionKey: "The ribbon playback animation is not running"])
                }
            }
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                statusItem.symbolView.appearance = NSAppearance(named: appearance)
                try await Task.sleep(for: .milliseconds(200))
                try snapshot("enabled-" + name)
            }
            statusItem.symbolView.appearance = nil
            statusItem.update(.failed("Warning symbol verification"))
            var warningSamples: [[String: Any]] = []
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(200))
                warningSamples.append(["ribbon": statusItem.symbolView.currentRibbonOpacity,
                                       "warning": statusItem.symbolView.currentWarningOpacity])
            }
            observations["warningSamples"] = warningSamples
            let showsRibbon = warningSamples.contains {
                ($0["ribbon"] as? Float ?? 0) > 0.9 && ($0["warning"] as? Float ?? 1) < 0.1
            }
            let showsWarning = warningSamples.contains {
                ($0["warning"] as? Float ?? 0) > 0.9 && ($0["ribbon"] as? Float ?? 1) < 0.1
            }
            guard showsWarning,
                  NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || showsRibbon else {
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
        let originalMenuWillOpen = statusItem.onMenuWillOpen
        let originalCopyDiagnostics = statusItem.onCopyDiagnostics
        defer {
            statusItem.onOpenRepository = originalOpen
            statusItem.onMenuWillOpen = originalMenuWillOpen
            statusItem.onCopyDiagnostics = originalCopyDiagnostics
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
        var menuOpenings = 0
        statusItem.onMenuWillOpen = { menuOpenings += 1 }
        guard let login = statusItem.menuItem(StatusItemController.MenuItemID.launchAtLogin),
              let approvalItem = statusItem.menuItem(StatusItemController.MenuItemID.loginApproval),
              let repositoryItem = statusItem.menuItem(StatusItemController.MenuItemID.repository),
              let statusRow = statusItem.menuItem(StatusItemController.MenuItemID.playbackStatus),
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
        menuOpenings = 0
        statusItem.menuWillOpen(statusItem.menu)
        try require(menuOpenings == 1)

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

        var diagnosticsCopied = 0
        statusItem.onCopyDiagnostics = { diagnosticsCopied += 1 }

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
                  diagnosticsItem.isHidden == !showsDiagnostics,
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
        statusItem.menu.performActionForItem(at: statusItem.menu.index(of: diagnosticsItem))
        try require(diagnosticsCopied == 1 && diagnosticsItem.title == AppStrings.diagnosticsCopied)

        guard let address = Bundle.main.object(forInfoDictionaryKey: "MotionpaperRepositoryURL") as? String,
              let url = URL(string: address) else {
            try require(false)
            return
        }
        try require(url.scheme == "https" && url.host == "github.com" && url.pathComponents.count == 3)
        let owner = url.pathComponents[1]
        let repository = url.pathComponents[2]
        let path = Bundle.main.object(forInfoDictionaryKey: "MotionpaperReleaseChannel") as? String == "stable"
            ? "latest/download" : "download/Autobuild"
        let feedURL = "https://github.com/\(owner)/\(repository)/releases/\(path)/update.json"
        try require(Bundle.main.object(forInfoDictionaryKey: "MotionpaperUpdateURL") as? String
                    == feedURL)
    }

    private func verifyUpdateMenu() throws {
        let originalCheck = statusItem.onCheckForUpdates
        let originalInstall = statusItem.onInstallUpdate
        let originalStableInstall = statusItem.onInstallStableRelease
        defer {
            statusItem.onCheckForUpdates = originalCheck
            statusItem.onInstallUpdate = originalInstall
            statusItem.onInstallStableRelease = originalStableInstall
            statusItem.updateStableRelease(nil)
            statusItem.update(UpdateController.State.idle)
        }
        var checks = 0
        var installs = 0
        var stableInstalls = 0
        statusItem.onCheckForUpdates = { checks += 1 }
        statusItem.onInstallUpdate = { installs += 1 }
        statusItem.onInstallStableRelease = { stableInstalls += 1 }
        func require(_ valid: Bool) throws {
            guard valid else {
                throw NSError(domain: "MotionpaperVerification", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "Update menu states or actions are incorrect"])
            }
        }
        guard let updateItem = statusItem.menuItem(StatusItemController.MenuItemID.update),
              let stableItem = statusItem.menuItem(StatusItemController.MenuItemID.stableRelease),
              let repositoryItem = statusItem.menuItem(StatusItemController.MenuItemID.repository),
              let diagnosticsItem = statusItem.menuItem(StatusItemController.MenuItemID.copyDiagnostics) else {
            try require(false)
            return
        }
        func requireUpdateItem(_ title: String, enabled: Bool = true, toolTip: String? = nil,
                               showsDiagnostics: Bool = false) throws -> NSMenuItem {
            guard !updateItem.isHidden,
                  updateItem.title == title, updateItem.isEnabled == enabled, updateItem.toolTip == toolTip,
                  diagnosticsItem.isHidden == !showsDiagnostics else {
                throw NSError(domain: "MotionpaperVerification", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "Expected update menu item: \(title)"])
            }
            return updateItem
        }
        let checkItem = try requireUpdateItem(AppStrings.checkForUpdates)
        statusItem.menu.performActionForItem(at: statusItem.menu.index(of: checkItem))
        try require(checks == 1)
        statusItem.update(UpdateController.State.checking)
        _ = try requireUpdateItem(AppStrings.checkingForUpdates, enabled: false)

        statusItem.update(UpdateController.State.upToDate)
        _ = try requireUpdateItem(AppStrings.upToDate, enabled: false)

        let checkError = "The release catalog could not be read"
        statusItem.update(UpdateController.State.checkFailed(checkError))
        let failedCheckItem = try requireUpdateItem(AppStrings.updateCheckFailedRetry, toolTip: checkError, showsDiagnostics: true)
        statusItem.menu.performActionForItem(at: statusItem.menu.index(of: failedCheckItem))
        try require(checks == 2)

        let previousInstallError = "The previous update target is unavailable"
        statusItem.update(UpdateController.State.installFailed(previousInstallError))
        let failedInstallation = try requireUpdateItem(AppStrings.updateInstallFailedRecheck, toolTip: previousInstallError, showsDiagnostics: true)
        statusItem.menu.performActionForItem(at: statusItem.menu.index(of: failedInstallation))
        try require(checks == 3)

        let stableManifest = UpdateManifest(
            commit: String(repeating: "c", count: 40), publishedAt: Date(),
            downloadURL: URL(string: "https://github.com/notCorwin/Motionpaper/releases/download/v1.0.0/Motionpaper-v1.0.0.dmg")!,
            sha256: String(repeating: "d", count: 64), size: 1, version: ReleaseVersion("1.0.0")!
        )
        let isStableChannel = Bundle.main.object(forInfoDictionaryKey: "MotionpaperReleaseChannel") as? String == "stable"
        statusItem.updateStableRelease(nil)
        try require(stableItem.isHidden == true)
        statusItem.update(UpdateController.State.idle)
        statusItem.updateStableRelease(stableManifest)
        if isStableChannel {
            try require(stableItem.isHidden == true)
        } else {
            let visibleItems = statusItem.menu.items.filter { !$0.isHidden }
            guard let checkIndex = visibleItems.firstIndex(where: { $0 === updateItem }),
                  let stableIndex = visibleItems.firstIndex(where: { $0 === stableItem }),
                  let repositoryIndex = visibleItems.firstIndex(where: { $0 === repositoryItem }) else {
                try require(false)
                return
            }
            try require(!stableItem.isHidden && stableItem.isEnabled
                        && stableItem.title == AppStrings.switchToStable
                        && checkIndex < stableIndex && stableIndex < repositoryIndex)
            statusItem.menu.performActionForItem(at: statusItem.menu.index(of: stableItem))
            try require(stableInstalls == 1)
            statusItem.update(UpdateController.State.checking)
            try require(stableItem.isEnabled == false)
            statusItem.update(UpdateController.State.idle)
            try require(stableItem.isEnabled == true)
            let newerVersion = "1.2.3"
            let newerStable = UpdateManifest(
                commit: stableManifest.commit, publishedAt: Date(),
                downloadURL: URL(string: "https://github.com/notCorwin/Motionpaper/releases/download/v\(newerVersion)/Motionpaper-v\(newerVersion).dmg")!,
                sha256: stableManifest.sha256, size: stableManifest.size, version: ReleaseVersion(newerVersion)!
            )
            statusItem.updateStableRelease(newerStable)
            try require(stableItem.title == AppStrings.switchToStable && !stableItem.isHidden)
            statusItem.updateStableRelease(stableManifest)
        }

        let commit = String(repeating: "a", count: 40)
        let manifest = UpdateManifest(
            commit: commit, publishedAt: Date(),
            downloadURL: URL(string: "https://github.com/notCorwin/Motionpaper/releases/download/Autobuild/Motionpaper-aaaaaaaaaaaa.dmg")!,
            sha256: String(repeating: "b", count: 64), size: 1
        )
        statusItem.update(UpdateController.State.available(manifest))
        let availableItem = try requireUpdateItem(AppStrings.installAndRestart("aaaaaaaaaaaa"))
        statusItem.menu.performActionForItem(at: statusItem.menu.index(of: availableItem))
        try require(installs == 1 && checks == 3)

        let installError = "The downloaded update could not be installed"
        statusItem.update(UpdateController.State.installFailed(installError))
        let retryItem = try requireUpdateItem(AppStrings.updateInstallFailedRecheck, toolTip: installError, showsDiagnostics: true)
        statusItem.menu.performActionForItem(at: statusItem.menu.index(of: retryItem))
        try require(installs == 1 && checks == 4)

        statusItem.update(UpdateController.State.downloading(stableManifest))
        statusItem.update(UpdateController.State.installFailed(installError))
        let failedStableItem = try requireUpdateItem(AppStrings.updateInstallFailedRecheck, toolTip: installError, showsDiagnostics: true)
        statusItem.menu.performActionForItem(at: statusItem.menu.index(of: failedStableItem))
        try require(installs == 1 && checks == 5)
        if !isStableChannel {
            try require(!stableItem.isHidden && stableItem.isEnabled)
            statusItem.menu.performActionForItem(at: statusItem.menu.index(of: stableItem))
            try require(stableInstalls == 2 && installs == 1 && checks == 5)
        }

        statusItem.update(UpdateController.State.available(stableManifest))
        let versionedItem = try requireUpdateItem(AppStrings.installAndRestart("1.0.0"))
        statusItem.menu.performActionForItem(at: statusItem.menu.index(of: versionedItem))
        try require(installs == 2 && checks == 5)

        statusItem.update(UpdateController.State.downloading(manifest))
        _ = try requireUpdateItem(AppStrings.downloadingUpdate, enabled: false)
        statusItem.update(UpdateController.State.downloading(manifest, progress: UpdateDownloadProgress(completedBytes: 42, totalBytes: 100)))
        _ = try requireUpdateItem(AppStrings.downloadingUpdateProgress(42), enabled: false)
        if !isStableChannel {
            try require(stableItem.isEnabled == false)
        }
        statusItem.update(UpdateController.State.available(manifest))
        if !isStableChannel {
            try require(stableItem.isEnabled == true)
        }
        statusItem.update(UpdateController.State.installing)
        _ = try requireUpdateItem(AppStrings.installingUpdate, enabled: false)
        if !isStableChannel {
            try require(stableItem.isEnabled == false)
        }

        let checkStates: [(UpdateController.State, String, Bool, String?, Bool)] = [
            (.idle, AppStrings.checkForUpdates, true, nil, false),
            (.checking, AppStrings.checkingForUpdates, false, nil, false),
            (.upToDate, AppStrings.upToDate, false, nil, false),
            (.checkFailed(checkError), AppStrings.updateCheckFailedRetry, true, checkError, true),
            (.installFailed(previousInstallError), AppStrings.updateInstallFailedRecheck, true, previousInstallError, true),
        ]
        for (state, title, enabled, toolTip, showsDiagnostics) in checkStates {
            statusItem.update(UpdateController.State.installFailed(installError))
            statusItem.update(state)
            let item = try requireUpdateItem(title, enabled: enabled, toolTip: toolTip, showsDiagnostics: showsDiagnostics)
            if enabled {
                let previousChecks = checks
                statusItem.menu.performActionForItem(at: statusItem.menu.index(of: item))
                try require(checks == previousChecks + 1 && installs == 2)
            }
        }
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
