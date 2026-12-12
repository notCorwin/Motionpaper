#if DEBUG
import AppKit
import Foundation
import PlaybackCore
import ServiceManagement
import SwiftUI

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
        NSApp.activationPolicy() == .accessory && verificationActivationPolicy == .accessory
            && mainWindow == nil && diagnosticsWindow == nil
    }

    private func verifyManagedWindow(_ window: NSWindow?) throws {
        guard let window, window.isVisible, window.canBecomeKey, window.canBecomeMain,
              window.styleMask.contains(.miniaturizable),
              window.collectionBehavior.contains([.primary, .managed]) else {
            throw NSError(domain: "MotionpaperVerification", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "Expected a primary window managed by Stage Manager"])
        }
        try require(verificationActivationPolicy == .regular, "An open window must request a Dock icon")
        try require(NSApp.activationPolicy() == .accessory, "The verification bundle must stay out of the Dock")
    }

    private func verifyCentered(_ window: NSWindow) throws {
        guard let area = window.screen?.visibleFrame else { return }
        let frame = window.frame
        try require(abs(frame.midX - area.midX) <= 1 && abs(frame.midY - area.midY) <= 1,
                    "Window did not open centered: \(frame) in \(area)")
    }

    private func waitForWindowUpdate() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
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
            guard let window = mainWindow, let view = window.contentView,
                  let hosting = window.contentViewController as? NSHostingController<MainAppView> else {
                throw NSError(domain: "MotionpaperVerification", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Manual launch did not open a main window"])
            }
            try verifyManagedWindow(window)
            let quit = NSApp.mainMenu?.items.first?.submenu?.item(withTitle: AppStrings.quitApp)
            try require(quit?.keyEquivalent == "q", "Missing Quit shortcut")
            try require(windowState.loginStatus == SMAppService.mainApp.status, "Incorrect login item status")
            _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
            try require(mainWindow === window, "Reopen replaced an existing window")
            try verifyManagedWindow(mainWindow)

            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.appearance = NSAppearance(named: appearance)
                try await snapshot(view, name: "enabled-" + name)
            }
            window.appearance = nil
            try verifyCentered(window)
            // Inactive SwiftUI windows do not publish an accessibility tree. Exercise
            // the same actions that the hosted view sends without activating the app.
            let state = hosting.rootView.state
            observations["backgroundAction"] = AppStrings.runInBackground
            windowState.playback = .failed(String(repeating: "Wallpaper service did not respond. ", count: 6))
            windowState.loginStatus = .requiresApproval
            try await snapshot(view, name: "failed")
            try require(state.status.title == AppStrings.playbackFailed && state.launchAtLogin,
                        "Incorrect playback failure or pending login approval state")
            windowState.loginStatus = SMAppService.mainApp.status
            playbackPolicy.updateLowPowerMode(true)
            try await snapshot(view, name: "low-power")
            try require(windowState.status.title == AppStrings.playbackLowPowerPaused, "Low Power Mode did not pause playback")
            try require(state.isLowPowerMode && !playbackPolicy.manualRefresh(), "Unexpected retry during Low Power Mode")
            playbackPolicy.updateLowPowerMode(false)
            try await waitForPlayback()

            hosting.rootView.onAction(.openDiagnostics)
            await waitForWindowUpdate()
            try verifyManagedWindow(diagnosticsWindow?.window)
            if let diagnostics = diagnosticsWindow?.window { try verifyCentered(diagnostics) }
            try require(makeDiagnosticsReport().checks.count == 6, "Missing diagnostic checks")
            window.performClose(nil)
            await waitForWindowUpdate()
            try require(mainWindow == nil, "Main window did not close")
            try verifyManagedWindow(diagnosticsWindow?.window)
            diagnosticsWindow?.close()
            await waitForWindowUpdate()
            try require(inBackground && playback.state == .enabled, "Closing the last window interrupted playback")
            for _ in 0..<3 {
                _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
                try verifyManagedWindow(mainWindow)
                try sendWindowAction(.runInBackground)
                await waitForWindowUpdate()
                try require(inBackground && playback.state == .enabled, "Background action interrupted playback")
            }
            _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            mainWindow?.performClose(nil)
            _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            await waitForWindowUpdate()
            try verifyManagedWindow(mainWindow)
            if let mainWindow { try verifyCentered(mainWindow) }
            observations["phase"] = "readyToQuit"
            observations["mainWindowVerified"] = true
            try record(observations)
            try sendWindowAction(.quit)
            throw NSError(domain: "MotionpaperVerification", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Quit did not terminate the application"])
        } catch {
            observations["error"] = String(describing: error)
            try? record(observations)
        }
        NSApp.terminate(nil)
    }

    private func sendWindowAction(_ action: MainAppView.Action) throws {
        guard let hosting = mainWindow?.contentViewController as? NSHostingController<MainAppView> else {
            throw NSError(domain: "MotionpaperVerification", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "Missing main window content"])
        }
        hosting.rootView.onAction(action)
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
