#if DEBUG
import AppKit
import Foundation
import PlaybackCore
import ServiceManagement

extension AppDelegate {
    private var verificationOutput: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["MOTIONPAPER_VERIFICATION_DIRECTORY"] ?? "/tmp/motionpaper-verification")
    }

    private func require(_ condition: Bool, _ message: String) throws {
        guard condition else {
            throw NSError(domain: "MotionpaperVerification", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private func waitForPlayback() async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while playback.state == .starting, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private var inBackground: Bool {
        NSApp.activationPolicy() == .accessory && mainWindow == nil && diagnosticsWindow == nil
    }

    private func record(_ observations: [String: Any]) throws {
        try FileManager.default.createDirectory(at: verificationOutput, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: observations, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: verificationOutput.appendingPathComponent("verification.json"), options: .atomic)
    }

    func verifyPlaybackLaunch() async {
        do {
            try await waitForPlayback()
            try require(inBackground, "Background launch presented a window or Dock icon")
            if CommandLine.arguments.contains("--verify-playback-retry") {
                guard case let .retrying(message) = playback.state, !message.isEmpty else {
                    throw NSError(domain: "MotionpaperVerification", code: 6,
                                  userInfo: [NSLocalizedDescriptionKey: "Playback failure did not schedule the first automatic retry"])
                }
                let deadline = ContinuousClock.now + .seconds(10)
                while playback.state != .enabled, ContinuousClock.now < deadline {
                    if case .failed = playback.state { break }
                    if playback.state == .disabled { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                try require(playback.state == .enabled && inBackground, "Playback did not recover silently after retry")
            }
            try record([
                "phase": "readyToQuit", "state": String(describing: playback.state),
                "pid": ProcessInfo.processInfo.processIdentifier,
            ])
            NSApp.terminate(nil)
        } catch {
            fputs("Unable to verify playback launch: \(error)\n", stderr)
            exit(1)
        }
    }

    func verifyUI() async {
        var observations: [String: Any] = [:]
        do {
            try FileManager.default.createDirectory(at: verificationOutput, withIntermediateDirectories: true)
            try await waitForPlayback()
            try require(playback.state == .enabled && windowState.status.title == AppStrings.playbackEnabled,
                        "Native playback did not become enabled")
            guard let window = mainWindow, let view = window.contentView else {
                throw NSError(domain: "MotionpaperVerification", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Manual launch did not open a main window"])
            }
            try require(window.isVisible && NSApp.activationPolicy() == .regular, "Main window is not in the foreground")
            let quit = NSApp.mainMenu?.items.first?.submenu?.item(withTitle: AppStrings.quitApp)
            try require(quit?.keyEquivalent == "q", "Missing Quit shortcut")
            try require(windowState.loginStatus == SMAppService.mainApp.status, "Incorrect login item status")
            _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
            try require(mainWindow === window, "Reopen replaced an existing window")

            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.appearance = NSAppearance(named: appearance)
                try await snapshot(view, name: "enabled-" + name)
            }
            window.appearance = nil
            let controls = [AppStrings.wallpaperSettings, AppStrings.launchAtLogin, AppStrings.openDiagnostics,
                            "GitHub", AppStrings.quitApp, AppStrings.runInBackground]
            for label in controls {
                try require(control(label) != nil, "Missing main window control: \(label)")
            }
            observations["controls"] = controls
            windowState.playback = .failed(String(repeating: "Wallpaper service did not respond. ", count: 6))
            windowState.loginStatus = .requiresApproval
            try await snapshot(view, name: "failed")
            for label in [AppStrings.diagnosticsOpenLoginItemsSettings, AppStrings.retryPlayback, AppStrings.copyDiagnostics] {
                try require(control(label) != nil, "Missing recovery action: \(label)")
            }
            windowState.loginStatus = SMAppService.mainApp.status
            playbackPolicy.updateLowPowerMode(true)
            try await snapshot(view, name: "low-power")
            try require(windowState.status.title == AppStrings.playbackLowPowerPaused, "Low Power Mode did not pause playback")
            try require(control(AppStrings.diagnosticsOpenBatterySettings) != nil && control(AppStrings.retryPlayback) == nil,
                        "Incorrect Low Power Mode actions")
            playbackPolicy.updateLowPowerMode(false)
            try await waitForPlayback()

            try await press(AppStrings.openDiagnostics)
            try require(diagnosticsWindow?.window?.isVisible == true, "Could not open diagnostics")
            try require(makeDiagnosticsReport().checks.count == 6, "Missing diagnostic checks")
            window.performClose(nil)
            try require(NSApp.activationPolicy() == .regular && mainWindow == nil, "Closing the main window hid diagnostics")
            diagnosticsWindow?.close()
            try require(inBackground && playback.state == .enabled, "Closing the last window interrupted playback")
            _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            try require(mainWindow?.isVisible == true && NSApp.activationPolicy() == .regular, "Reopen failed")
            try await press(AppStrings.runInBackground)
            try require(inBackground && playback.state == .enabled, "Background action interrupted playback")
            observations["phase"] = "readyToQuit"
            observations["mainWindowVerified"] = true
            _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            try record(observations)
            try await press(AppStrings.quitApp)
            throw NSError(domain: "MotionpaperVerification", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Quit did not terminate the application"])
        } catch {
            observations["error"] = String(describing: error)
            try? record(observations)
        }
        NSApp.terminate(nil)
    }

    private func control(_ label: String) -> AnyObject? {
        let children = mainWindow?.contentView?.accessibilityChildren() ?? []
        return children.first { ($0 as AnyObject).accessibilityLabel?() == label } as AnyObject?
    }

    private func press(_ label: String) async throws {
        try require(control(label)?.accessibilityPerformPress?() == true, "Unable to press \(label)")
        try await Task.sleep(for: .milliseconds(100))
    }

    private func snapshot(_ view: NSView, name: String) async throws {
        try await Task.sleep(for: .milliseconds(150))
        let view = view.superview ?? view
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: verificationOutput.appendingPathComponent(name + ".png"))
    }

    func verifyTermination() {
        do {
            let data = try Data(contentsOf: verificationOutput.appendingPathComponent("verification.json"))
            var observations = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            observations["shutdownState"] = String(describing: playback.state)
            if observations["error"] == nil {
                observations["phase"] = "terminated"
            }
            try record(observations)
        } catch {
            fputs("Unable to record termination verification: \(error)\n", stderr)
        }
    }
}
#endif
