import AppKit
import Darwin
import Dispatch
import OSLog
import PlaybackCore
import ServiceManagement
import SwiftUI
import WallpaperCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let playback: PlaybackController = {
        #if DEBUG
        if CommandLine.arguments.contains("--preview-warning") {
            return PlaybackController { throw WarningPreviewError() }
        }
        #endif
        return PlaybackController { try await NativeWallpaperSession.acquire() }
    }()
    lazy var playbackPolicy = PlaybackPolicyController(playback: playback)
    let windowState = MainWindowState()
    private(set) var mainWindow: NSWindow?
    private(set) var diagnosticsWindow: DiagnosticsWindowController?
    #if DEBUG
    private(set) var verificationActivationPolicy: NSApplication.ActivationPolicy = .accessory
    #endif
    private let launchAtLogin = LaunchAtLoginController()
    let eventLog = DiagnosticEventLog()
    private let launchedAt = Date()
    private let logger = Logger(subsystem: "local.motionpaper.app", category: "playback")
    private var powerObserver: (any NSObjectProtocol)?
    private var screenObserver: (any NSObjectProtocol)?
    private var workspaceObservers: [any NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let presentation = LaunchPresentation(
            arguments: CommandLine.arguments,
            event: NSAppleEventManager.shared().currentAppleEvent
        )
        let interface = NativeWallpaperSession.interfaceStatus()
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "unknown"
        eventLog.record(
            .app,
            "Launched Motionpaper \(version) (interface compatible: \(interface.isCompatible ? "Yes" : "No"))"
        )

        playbackPolicy.onLowPowerModeChange = { [weak self] enabled in
            guard let self else { return }
            self.windowState.isLowPowerMode = enabled
            self.eventLog.record(.power, "Low Power Mode -> \(enabled ? "On" : "Off")")
            self.logger.info("Low Power Mode: \(enabled, privacy: .public)")
            self.diagnosticsWindow?.refreshIfVisible()
        }
        playback.onStateChange = { [weak self] state in
            guard let self else { return }
            self.windowState.playback = state
            let detail: String = switch state {
            case .enabled:
                if let ms = self.playback.diagnosticsSnapshot.lastAcquisitionDurationMs {
                    "State -> enabled (\(ms) ms)"
                } else {
                    "State -> enabled"
                }
            default:
                "State -> \(String(describing: state))"
            }
            self.eventLog.record(.playback, detail)
            self.logger.info("Playback state: \(String(describing: state), privacy: .public)")
            self.diagnosticsWindow?.refreshIfVisible()
        }

        #if DEBUG
        let isPreview = CommandLine.arguments.contains("--preview-warning")
            || CommandLine.arguments.contains("--verify-playback-launch")
            || CommandLine.arguments.contains("--verify-ui")
        #else
        let isPreview = false
        #endif
        if !isPreview { installSystemObservers() }
        playbackPolicy.start(isLowPowerMode: !isPreview && ProcessInfo.processInfo.isLowPowerModeEnabled)
        switch presentation {
        case .mainWindow: showMainWindow()
        case .diagnostics: openDiagnostics()
        case .background: break
        }
        #if DEBUG
        if CommandLine.arguments.contains("--verify-playback-launch") {
            Task { await verifyPlaybackLaunch() }
        } else if CommandLine.arguments.contains("--verify-ui") {
            Task { await verifyUI() }
        }
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if mainWindow != nil { refreshLoginStatus() }
        diagnosticsWindow?.refreshIfVisible()
    }

    private func updateActivationPolicy() {
        // A minimized window or a window on another stage is still open.
        let policy: NSApplication.ActivationPolicy = mainWindow == nil && diagnosticsWindow == nil ? .accessory : .regular
        #if DEBUG
        if CommandLine.arguments.contains("--verify-ui") {
            // Record the requested policy without registering test bundles with the Dock.
            verificationActivationPolicy = policy
            return
        }
        #endif
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    private func present(_ window: NSWindow) {
        updateActivationPolicy()
        if NSApp.mainMenu == nil { NSApp.mainMenu = applicationMenu() }
        if !window.isVisible && !window.isMiniaturized { centerOnOpening(window) }
        #if DEBUG
        if CommandLine.arguments.contains("--verify-ui") {
            // Exercise the real window without taking focus or flashing over other apps.
            window.ignoresMouseEvents = true
            window.alphaValue = 0
            window.orderBack(nil)
            return
        }
        #endif
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func centerOnOpening(_ window: NSWindow) {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? window.screen ?? NSScreen.main
        guard let screen else { return }

        @MainActor func center(_ window: NSWindow) {
            window.contentView?.layoutSubtreeIfNeeded()
            let area = screen.visibleFrame
            window.setFrameOrigin(NSPoint(
                x: (area.midX - window.frame.width / 2).rounded(),
                y: (area.midY - window.frame.height / 2).rounded()
            ))
        }

        center(window)
        // Account for the final content and title bar sizes after the first layout.
        DispatchQueue.main.async { [weak window] in
            guard let window, window.isVisible, !window.inLiveResize else { return }
            center(window)
        }
    }

    private func showMainWindow() {
        refreshLoginStatus()
        if mainWindow == nil {
            let view = MainAppView(state: windowState) { [weak self] in self?.handleAction($0) }
            let hosting = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.title = "Motionpaper"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.collectionBehavior = [.primary, .managed]
            window.delegate = self
            window.setContentSize(hosting.view.fittingSize)
            mainWindow = window
        }
        if let mainWindow { present(mainWindow) }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === mainWindow { mainWindow = nil }
        if window === diagnosticsWindow?.window { diagnosticsWindow = nil }
        guard mainWindow == nil && diagnosticsWindow == nil else { return }
        // Let AppKit finish closing the window and recheck in case it was reopened.
        DispatchQueue.main.async { [weak self] in self?.updateActivationPolicy() }
    }

    @objc func runInBackground() {
        diagnosticsWindow?.close()
        mainWindow?.close()
    }

    private func handleAction(_ action: MainAppView.Action) {
        switch action {
        case .runInBackground: runInBackground()
        case .quit: NSApp.terminate(nil)
        case .openDiagnostics: openDiagnostics()
        case .copyDiagnostics: copyDiagnosticsReport(makeDiagnosticsReport())
        case .openRepository: openRepository()
        case .check(let action): performDiagnosticAction(action)
        case .setLaunchAtLogin(let enabled): setLaunchAtLogin(enabled)
        }
    }

    private func refreshLoginStatus() {
        windowState.loginStatus = launchAtLogin.status
        windowState.loginFailure = launchAtLogin.failureMessage
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        guard !windowState.isChangingLogin else { return }
        windowState.isChangingLogin = true
        Task {
            defer { windowState.isChangingLogin = false }
            refreshLoginStatus()
            guard windowState.launchAtLogin != enabled else { return }
            try? await launchAtLogin.toggle()
            refreshLoginStatus()
            let status = DiagnosticLaunchAtLoginStatus(windowState.loginStatus).rawValue
            if let failure = windowState.loginFailure {
                eventLog.record(.login, "Launch at Login failed (\(status)): \(failure)")
            } else {
                eventLog.record(.login, "Launch at Login updated -> \(status)")
            }
            diagnosticsWindow?.refreshIfVisible()
        }
    }

    private func installSystemObservers() {
        powerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.playbackPolicy.updateLowPowerMode(ProcessInfo.processInfo.isLowPowerModeEnabled)
            }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.eventLog.record(.system, "Display configuration changed (\(NSScreen.screens.count) display(s))")
                self.diagnosticsWindow?.refreshIfVisible()
            }
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for (name, label) in [
            (NSWorkspace.didWakeNotification, "didWake"),
            (NSWorkspace.screensDidWakeNotification, "screensDidWake"),
        ] {
            let token = workspaceCenter.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let outcome = self.playbackPolicy.handleSystemWake()
                    self.eventLog.record(.system, "Wake event (\(label)) -> \(String(describing: outcome))")
                    self.logger.info("Wake event \(label, privacy: .public): \(String(describing: outcome), privacy: .public)")
                    self.diagnosticsWindow?.refreshIfVisible()
                }
            }
            workspaceObservers.append(token)
        }
        let passiveNotifications: [(Notification.Name, String)] = [
            (NSWorkspace.willSleepNotification, "System will sleep"),
            (NSWorkspace.screensDidSleepNotification, "Displays went to sleep"),
            (NSWorkspace.sessionDidResignActiveNotification, "User session became inactive"),
            (NSWorkspace.sessionDidBecomeActiveNotification, "User session became active"),
        ]
        for (name, message) in passiveNotifications {
            let token = workspaceCenter.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.eventLog.record(.system, message)
                    self.diagnosticsWindow?.refreshIfVisible()
                }
            }
            workspaceObservers.append(token)
        }
    }

    private func removeSystemObservers() {
        if let powerObserver {
            NotificationCenter.default.removeObserver(powerObserver)
            self.powerObserver = nil
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            workspaceCenter.removeObserver(token)
        }
        workspaceObservers.removeAll()
    }

    func makeDiagnosticsReport() -> DiagnosticsReport {
        DiagnosticsReport.current(
            appLaunchedAt: launchedAt,
            playback: playback.diagnosticsSnapshot,
            policy: playbackPolicy.diagnosticsSnapshot,
            launchAtLoginStatus: launchAtLogin.status,
            launchAtLoginError: launchAtLogin.failureMessage,
            recentEvents: eventLog.events
        )
    }

    private func openRepository(reportIssue: Bool = false) {
        if let address = Bundle.main.object(forInfoDictionaryKey: "MotionpaperRepositoryURL") as? String,
           let url = URL(string: address),
           NSWorkspace.shared.open(reportIssue ? url.appending(path: "issues/new") : url) {
            return
        }
        guard let window = NSApp.keyWindow else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = AppStrings.repositoryFailed
        alert.informativeText = AppStrings.repositoryError
        alert.beginSheetModal(for: window)
    }

    private func openDiagnostics() {
        let controller = diagnosticsWindow ?? DiagnosticsWindowController(
            reportProvider: { [weak self] in
                guard let self else {
                    return DiagnosticsReport.current(
                        playback: PlaybackController.DiagnosticsSnapshot(state: .disabled),
                        policy: PlaybackPolicyController.DiagnosticsSnapshot(isStarted: false)
                    )
                }
                return self.makeDiagnosticsReport()
            },
            onRefreshPlayback: { [weak self] in self?.retryPlayback() },
            onCopyReport: { [weak self] report in self?.copyDiagnosticsReport(report) },
            onExportReport: { [weak self] _, _ in
                self?.eventLog.record(.diagnostics, "Exported diagnostics report")
            },
            onReportIssue: { [weak self] report in
                self?.copyDiagnosticsReport(report)
                self?.openRepository(reportIssue: true)
            },
            onCheckAction: { [weak self] action in self?.performDiagnosticAction(action) }
        )
        diagnosticsWindow = controller
        guard let window = controller.window else { return }
        window.delegate = self
        controller.refresh()
        present(window)
    }

    private func retryPlayback() {
        let triggered = playbackPolicy.manualRefresh()
        eventLog.record(.playback, triggered ? "Manual playback refresh triggered" : "Manual playback refresh skipped (Low Power Mode or stopped)")
        diagnosticsWindow?.refreshIfVisible()
    }

    private func copyDiagnosticsReport(_ report: DiagnosticsReport) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report.formattedText, forType: .string)
        eventLog.record(.diagnostics, "Copied diagnostics report to clipboard")
    }

    private func performDiagnosticAction(_ action: DiagnosticCheck.Action) {
        switch action {
        case .refreshPlayback:
            retryPlayback()
        case .openWallpaperSettings:
            openSystemSettings("x-apple.systempreferences:com.apple.Wallpaper-Settings.extension")
        case .openBatterySettings:
            openSystemSettings("x-apple.systempreferences:com.apple.Battery-Settings.extension")
        case .openLoginItemsSettings:
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    private func openSystemSettings(_ urlString: String) {
        if let url = URL(string: urlString), NSWorkspace.shared.open(url) {
            return
        }
        if let fallback = URL(string: "x-apple.systempreferences:") {
            NSWorkspace.shared.open(fallback)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeSystemObservers()
        playbackPolicy.stop()
        #if DEBUG
        if CommandLine.arguments.contains("--verify-ui") || CommandLine.arguments.contains("--verify-playback-launch") {
            verifyTermination()
        }
        #endif
    }
}

#if DEBUG
private struct WarningPreviewError: Error, CustomStringConvertible {
    let description = "墙纸服务暂时没有响应。"
}
#endif

@main
enum MotionpaperApp {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--verify-compatibility") {
            Task { await verifyCompatibility() }
            dispatchMain()
        }
        if CommandLine.arguments.contains("--diagnostics") {
            printDiagnosticsAndExit()
        }
        let application = NSApplication.shared
        if let identifier = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            return
        }
        application.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }

    @MainActor
    private static func printDiagnosticsAndExit() -> Never {
        let report = DiagnosticsReport.current(
            playback: PlaybackController.DiagnosticsSnapshot(state: .disabled),
            policy: PlaybackPolicyController.DiagnosticsSnapshot(
                isStarted: false,
                isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
            )
        )
        var data = Data(report.formattedText.utf8)
        data.append(0x0a)
        try? FileHandle.standardOutput.write(contentsOf: data)
        exit(EXIT_SUCCESS)
    }

    @MainActor
    private static func verifyCompatibility() async -> Never {
        let verifyLifecycle = CommandLine.arguments.contains("--verify-assertion-lifecycle")
        var interfaceAvailable = false
        let failure: String?
        do {
            try NativeWallpaperSession.checkCompatibility()
            interfaceAvailable = true
            if verifyLifecycle {
                try await verifyAssertionLifecycle()
            }
            failure = nil
        } catch {
            failure = String(describing: error)
        }
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        struct Report: Encodable {
            let systemVersion: String
            let architecture: String
            let interfaceAvailable: Bool
            let assertionLifecycleVerified: Bool
            let error: String?
        }
        do {
            let report = Report(systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                                architecture: architecture, interfaceAvailable: interfaceAvailable,
                                assertionLifecycleVerified: verifyLifecycle && failure == nil, error: failure)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            var data = try encoder.encode(report)
            data.append(0x0a)
            try FileHandle.standardOutput.write(contentsOf: data)
        } catch {
            exit(EXIT_FAILURE)
        }
        exit(failure == nil ? EXIT_SUCCESS : EXIT_FAILURE)
    }

    @MainActor
    private static func verifyAssertionLifecycle() async throws {
        weak var observedSession: NativeWallpaperSession?
        let controller = PlaybackController {
            let session = try await NativeWallpaperSession.acquire()
            observedSession = session
            return session
        }
        defer { controller.setEnabled(false) }
        for _ in 0..<2 {
            controller.setEnabled(true)
            let deadline = ContinuousClock.now + .seconds(10)
            while controller.state != .enabled, ContinuousClock.now < deadline {
                if case .failed = controller.state { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard controller.state == .enabled, observedSession != nil else {
                throw NSError(domain: "MotionpaperCompatibility", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Native assertion acquisition failed: \(controller.state)"])
            }
            // Exercise the controller's ownership during normal playback. This
            // checks the assertion lifecycle, not rendered desktop frames.
            try await Task.sleep(for: .seconds(2))
            guard observedSession != nil else {
                throw NSError(domain: "MotionpaperCompatibility", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "The controller released its native session while enabled"])
            }
            controller.setEnabled(false)
            guard controller.state == .disabled, observedSession == nil else {
                throw NSError(domain: "MotionpaperCompatibility", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "The controller retained its native session after disabling playback"])
            }
        }
    }
}
