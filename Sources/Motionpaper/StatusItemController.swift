import AppKit
import PlaybackCore
import QuartzCore
import ServiceManagement
import UpdateCore

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    static let identifier = "Motionpaper.StatusItem"

    enum MenuItemID {
        static let version = NSUserInterfaceItemIdentifier("motionpaper.menu.version")
        static let playbackStatus = NSUserInterfaceItemIdentifier("motionpaper.menu.playbackStatus")
        static let copyDiagnostics = NSUserInterfaceItemIdentifier("motionpaper.menu.copyDiagnostics")
        static let update = NSUserInterfaceItemIdentifier("motionpaper.menu.update")
        static let stableRelease = NSUserInterfaceItemIdentifier("motionpaper.menu.stableRelease")
        static let repository = NSUserInterfaceItemIdentifier("motionpaper.menu.repository")
        static let launchAtLogin = NSUserInterfaceItemIdentifier("motionpaper.menu.launchAtLogin")
        static let loginApproval = NSUserInterfaceItemIdentifier("motionpaper.menu.loginApproval")
        static let quit = NSUserInterfaceItemIdentifier("motionpaper.menu.quit")
    }

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let symbolView = StatusSymbolView()
    let menu = NSMenu()
    private let versionItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let playbackStatusItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let copyDiagnosticsItem = NSMenuItem(title: AppStrings.copyDiagnostics, action: nil, keyEquivalent: "")
    private let launchAtLoginItem = NSMenuItem(title: AppStrings.launchAtLoginDisabled, action: nil, keyEquivalent: "")
    private let loginApprovalItem = NSMenuItem(title: AppStrings.loginApprovalOpenSettings, action: nil, keyEquivalent: "")
    private let launchAtLogin = LaunchAtLoginController()
    private var isUpdatingLaunchAtLogin = false
    private let updateItem = NSMenuItem(title: AppStrings.checkForUpdates, action: nil, keyEquivalent: "")
    private let stableReleaseItem = NSMenuItem(title: AppStrings.switchToStable, action: nil, keyEquivalent: "")
    private let repositoryItem = NSMenuItem(title: AppStrings.openRepository, action: nil, keyEquivalent: "")
    private let quitItem = NSMenuItem(title: AppStrings.quitApp, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    private let isAutobuild = Bundle.main.object(forInfoDictionaryKey: "MotionpaperReleaseChannel") as? String != "stable"
    private var isUpdating = false
    private var isLowPowerMode = false
    private var playbackState: PlaybackController.State = .disabled
    private var hasPlaybackFailure = false
    private var hasUpdateFailure = false

    var onCheckForUpdates: (@MainActor () -> Void)?
    var onInstallUpdate: (@MainActor () -> Void)?
    var onInstallStableRelease: (@MainActor () -> Void)?
    var onOpenRepository: (@MainActor () -> Void)?
    var onCopyDiagnostics: (@MainActor () -> Void)?
    var onMenuWillOpen: (@MainActor () -> Void)?

    override init() {
        super.init()
        statusItem.autosaveName = Self.identifier
        statusItem.isVisible = true
        guard let button = statusItem.button else { return }
        button.title = ""
        // Ice identifies an item by its bundle ID and CGWindow title.
        button.window?.title = Self.identifier
        button.addSubview(symbolView)
        symbolView.setAccessibilityElement(false)
        symbolView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            symbolView.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            symbolView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            symbolView.widthAnchor.constraint(equalToConstant: 20),
            symbolView.heightAnchor.constraint(equalToConstant: 18),
        ])
        playbackStatusItem.isEnabled = false
        menu.autoenablesItems = false
        menu.delegate = self

        let bundle = Bundle.main
        let title: String
        if bundle.object(forInfoDictionaryKey: "MotionpaperReleaseChannel") as? String == "stable" {
            guard let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  !version.isEmpty else {
                preconditionFailure("A stable Motionpaper build must declare its version")
            }
            title = AppStrings.versionStable(version)
        } else {
            title = AppStrings.versionAutobuild
        }
        versionItem.title = title
        versionItem.identifier = MenuItemID.version
        versionItem.isEnabled = false
        if let commit = bundle.object(forInfoDictionaryKey: "MotionpaperCommit") as? String {
            versionItem.toolTip = AppStrings.commitTooltip(String(commit.prefix(12)))
        }
        menu.addItem(versionItem)

        playbackStatusItem.identifier = MenuItemID.playbackStatus
        menu.addItem(playbackStatusItem)

        copyDiagnosticsItem.identifier = MenuItemID.copyDiagnostics
        copyDiagnosticsItem.target = self
        copyDiagnosticsItem.action = #selector(copyDiagnostics)
        copyDiagnosticsItem.isHidden = true
        menu.addItem(copyDiagnosticsItem)

        menu.addItem(.separator())

        updateItem.identifier = MenuItemID.update
        updateItem.target = self
        updateItem.action = #selector(checkForUpdates)
        menu.addItem(updateItem)

        stableReleaseItem.identifier = MenuItemID.stableRelease
        stableReleaseItem.target = self
        stableReleaseItem.action = #selector(installStableRelease)
        stableReleaseItem.isHidden = true
        menu.addItem(stableReleaseItem)

        repositoryItem.identifier = MenuItemID.repository
        repositoryItem.action = #selector(openRepository)
        repositoryItem.target = self
        menu.addItem(repositoryItem)

        menu.addItem(.separator())

        launchAtLoginItem.identifier = MenuItemID.launchAtLogin
        launchAtLoginItem.target = self
        launchAtLoginItem.action = #selector(toggleLaunchAtLogin)
        menu.addItem(launchAtLoginItem)

        loginApprovalItem.identifier = MenuItemID.loginApproval
        loginApprovalItem.target = self
        loginApprovalItem.action = #selector(openLoginSettings)
        loginApprovalItem.isHidden = true
        menu.addItem(loginApprovalItem)

        menu.addItem(.separator())

        quitItem.identifier = MenuItemID.quit
        quitItem.target = NSApp
        menu.addItem(quitItem)

        statusItem.menu = menu
        update(.disabled)
        updateLaunchAtLogin(launchAtLogin.status)
    }

    func menuItem(_ id: NSUserInterfaceItemIdentifier) -> NSMenuItem? {
        menu.items.first { $0.identifier == id }
    }

    @objc private func checkForUpdates() { onCheckForUpdates?() }
    @objc private func installUpdate() { onInstallUpdate?() }
    @objc private func installStableRelease() { onInstallStableRelease?() }
    @objc private func openRepository() { onOpenRepository?() }
    @objc private func openLoginSettings() { SMAppService.openSystemSettingsLoginItems() }

    @objc private func copyDiagnostics() {
        onCopyDiagnostics?()
        copyDiagnosticsItem.title = AppStrings.diagnosticsCopied
    }

    func menuWillOpen(_ menu: NSMenu) {
        copyDiagnosticsItem.title = AppStrings.copyDiagnostics
        onMenuWillOpen?()
        updateLaunchAtLogin(launchAtLogin.status)
    }

    func updateLaunchAtLogin(_ status: SMAppService.Status) {
        let failure = launchAtLogin.failureMessage
        if failure != nil {
            launchAtLoginItem.title = AppStrings.launchAtLoginFailedRetry
        } else if status == .requiresApproval {
            launchAtLoginItem.title = AppStrings.launchAtLoginRequiresApproval
        } else {
            launchAtLoginItem.title = status == .enabled ? AppStrings.launchAtLoginEnabled : AppStrings.launchAtLoginDisabled
        }
        launchAtLoginItem.state = .off
        launchAtLoginItem.toolTip = failure ?? (status == .requiresApproval ? AppStrings.loginApprovalTooltip : nil)
        loginApprovalItem.isHidden = status != .requiresApproval
        // A fresh mainApp service can report .notFound until its first registration.
        launchAtLoginItem.isEnabled = !isUpdatingLaunchAtLogin
    }

    @objc private func toggleLaunchAtLogin() {
        guard !isUpdatingLaunchAtLogin else { return }
        isUpdatingLaunchAtLogin = true
        updateLaunchAtLogin(launchAtLogin.status)
        Task {
            defer {
                isUpdatingLaunchAtLogin = false
                updateLaunchAtLogin(launchAtLogin.status)
            }
            try? await launchAtLogin.toggle()
        }
    }

    func updateRepositoryError(_ message: String?) {
        repositoryItem.title = message == nil ? AppStrings.openRepository : AppStrings.openRepositoryFailedRetry
        repositoryItem.toolTip = message
    }

    func updateLowPowerMode(_ enabled: Bool) {
        guard isLowPowerMode != enabled else { return }
        isLowPowerMode = enabled
        update(playbackState)
    }

    func update(_ state: UpdateController.State) {
        isUpdating = state.isBusy
        stableReleaseItem.isEnabled = !isUpdating
        updateItem.isEnabled = true
        updateItem.title = AppStrings.checkForUpdates
        updateItem.toolTip = nil
        updateItem.action = #selector(checkForUpdates)
        switch state {
        case .idle:
            hasUpdateFailure = false
        case .checking:
            hasUpdateFailure = false
            updateItem.title = AppStrings.checkingForUpdates
            updateItem.isEnabled = false
        case .upToDate:
            hasUpdateFailure = false
            updateItem.title = AppStrings.upToDate
            updateItem.isEnabled = false
        case .available(let manifest):
            hasUpdateFailure = false
            updateItem.title = AppStrings.installAndRestart(manifest.version?.description ?? manifest.shortCommit)
            updateItem.action = #selector(installUpdate)
        case .downloading(_, let progress):
            hasUpdateFailure = false
            updateItem.title = progress.map { AppStrings.downloadingUpdateProgress($0.percentage) } ?? AppStrings.downloadingUpdate
            updateItem.isEnabled = false
        case .installing:
            hasUpdateFailure = false
            updateItem.title = AppStrings.installingUpdate
            updateItem.isEnabled = false
        case .checkFailed(let message):
            hasUpdateFailure = true
            updateItem.title = AppStrings.updateCheckFailedRetry
            updateItem.toolTip = message
        case .installFailed(let message):
            hasUpdateFailure = true
            updateItem.title = AppStrings.updateInstallFailedRecheck
            updateItem.toolTip = message
        }
        updateDiagnosticsVisibility()
    }

    func updateStableRelease(_ manifest: UpdateManifest?) {
        guard isAutobuild, manifest?.version != nil else {
            stableReleaseItem.isHidden = true
            return
        }
        stableReleaseItem.isHidden = false
        stableReleaseItem.isEnabled = !isUpdating
    }

    func update(_ state: PlaybackController.State) {
        playbackState = state
        symbolView.update(state)
        let description: String?
        let failure: String?
        switch state {
        case .disabled:
            description = isLowPowerMode ? AppStrings.playbackLowPowerPaused : AppStrings.playbackStopped
            failure = nil
            hasPlaybackFailure = false
        case .starting:
            description = AppStrings.playbackStarting
            failure = nil
            hasPlaybackFailure = false
        case .enabled:
            description = nil
            failure = nil
            hasPlaybackFailure = false
        case .failed(let message):
            description = AppStrings.playbackFailed
            failure = message
            hasPlaybackFailure = true
        case .retrying(let message):
            description = AppStrings.playbackRetrying
            failure = message
            hasPlaybackFailure = true
        }
        playbackStatusItem.title = description ?? ""
        playbackStatusItem.isHidden = description == nil
        let toolTip = (["Motionpaper"] + (description.map { [$0] } ?? []) + (failure.map { [$0] } ?? [])).joined(separator: "\n")
        playbackStatusItem.toolTip = toolTip
        statusItem.button?.toolTip = toolTip
        statusItem.button?.setAccessibilityLabel(toolTip)
        symbolView.updateToolTip(toolTip)
        updateDiagnosticsVisibility()
    }

    private func updateDiagnosticsVisibility() {
        let shouldShow = hasPlaybackFailure || hasUpdateFailure
        copyDiagnosticsItem.isHidden = !shouldShow
        if !shouldShow {
            copyDiagnosticsItem.title = AppStrings.copyDiagnostics
        }
    }
}

@MainActor
final class StatusSymbolView: NSView {
    private enum Mode {
        case inactive, playing, warning
    }

    private var mode: Mode?
    private let imageView = NSImageView()
    private let warningImageView = NSImageView()
    private static let inactiveOpacity: Float = 0.35
    private static let animationKey = "motionpaper.flow"
    private static let warningAnimationKey = "motionpaper.warning"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        guard let image = NSImage(named: "StatusIcon") else {
            preconditionFailure("The Motionpaper status icon is missing from the app bundle")
        }
        image.isTemplate = true
        imageView.image = image
        guard let warning = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil) else {
            preconditionFailure("The Motionpaper warning symbol is unavailable")
        }
        warning.isTemplate = true
        warningImageView.image = warning
        for view in [imageView, warningImageView] {
            view.imageScaling = .scaleProportionallyDown
            view.contentTintColor = .labelColor
            view.wantsLayer = true
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(accessibilityDisplayOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        update(.disabled)
    }

    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // Decorative content must not intercept clicks on the native status button.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        imageView.frame = bounds
        warningImageView.frame = bounds
    }

    func update(_ state: PlaybackController.State) {
        let next: Mode = switch state {
        case .disabled, .starting: .inactive
        case .enabled: .playing
        case .failed, .retrying: .warning
        }
        guard next != mode else { return }
        mode = next
        render()
    }

    func updateToolTip(_ description: String) {
        toolTip = description
        imageView.toolTip = description
        warningImageView.toolTip = description
    }

    @objc private nonisolated func accessibilityDisplayOptionsChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.render() }
    }

    private func render() {
        guard let mode else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        imageView.layer?.removeAnimation(forKey: Self.animationKey)
        imageView.layer?.removeAnimation(forKey: Self.warningAnimationKey)
        warningImageView.layer?.removeAnimation(forKey: Self.warningAnimationKey)
        imageView.layer?.opacity = switch mode {
        case .inactive: Self.inactiveOpacity
        case .playing: 1
        case .warning: 0
        }
        warningImageView.layer?.opacity = mode == .warning ? 1 : 0
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        switch mode {
        case .inactive:
            break
        case .playing:
            let animation = CAKeyframeAnimation(keyPath: "opacity")
            animation.keyTimes = [0, 0.5, 1]
            animation.values = [0.55, 1, 0.55]
            animation.duration = 1.8
            animation.repeatCount = .infinity
            animation.calculationMode = .cubic
            imageView.layer?.add(animation, forKey: Self.animationKey)
        case .warning:
            let start = CACurrentMediaTime()
            for (view, values) in [(imageView, [0, 1, 0]), (warningImageView, [1, 0, 1])] {
                let animation = CAKeyframeAnimation(keyPath: "opacity")
                animation.keyTimes = [0, 0.5, 1]
                animation.values = values
                animation.duration = 2
                animation.beginTime = start
                animation.repeatCount = .infinity
                animation.calculationMode = .discrete
                view.layer?.add(animation, forKey: Self.warningAnimationKey)
            }
        }
    }

    #if DEBUG
    var playbackEnabled: Bool { mode == .playing }
    var warningEnabled: Bool { mode == .warning }
    var warningAnimationEnabled: Bool {
        imageView.layer?.animation(forKey: Self.warningAnimationKey) != nil
            && warningImageView.layer?.animation(forKey: Self.warningAnimationKey) != nil
    }

    var currentRibbonOpacity: Float {
        imageView.layer?.presentation()?.opacity ?? imageView.layer?.opacity ?? 0
    }

    var currentWarningOpacity: Float {
        warningImageView.layer?.presentation()?.opacity ?? warningImageView.layer?.opacity ?? 0
    }
    #endif
}
