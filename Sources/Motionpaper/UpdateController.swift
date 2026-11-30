import AppKit
import CryptoKit
import OSLog
import UpdateCore

@MainActor
final class UpdateController {
    enum State {
        case idle
        case checking
        case upToDate
        case available(UpdateManifest)
        case downloading(UpdateManifest, progress: UpdateDownloadProgress? = nil)
        case installing
        case checkFailed(String)
        case installFailed(String)

        var isBusy: Bool {
            switch self {
            case .checking, .downloading, .installing: true
            default: false
            }
        }
    }

    private(set) var state: State = .idle {
        didSet { onStateChange?(state) }
    }
    var onStateChange: (@MainActor (State) -> Void)?
    var onStableReleaseChange: (@MainActor (UpdateManifest?) -> Void)?
    private let service: UpdateService?
    private let configurationError: String?
    private let channel: UpdateChannel
    private let checkCooldown: Duration
    private let now: @MainActor () -> ContinuousClock.Instant
    private var lastSuccessfulCheckAt: ContinuousClock.Instant?
    private var availableStableRelease: UpdateManifest?
    private var operation: Task<Void, Never>?
    private var isBackgroundCheck = false
    private var stableCheck: Task<Void, Never>?
    private var maintenance: Task<Void, Never>?
    private var stopping = false
    private var shutdown: Task<Void, Never>?
    private let logger = Logger(subsystem: "local.motionpaper.app", category: "updates")

    init(
        service: UpdateService,
        channel: UpdateChannel,
        checkCooldown: Duration = .seconds(60),
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
    ) {
        self.service = service
        self.configurationError = nil
        self.channel = channel
        self.checkCooldown = checkCooldown
        self.now = now
    }

    init(
        checkCooldown: Duration = .seconds(60),
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
    ) {
        self.checkCooldown = checkCooldown
        self.now = now
        let bundle = Bundle.main
        channel = UpdateChannel(rawValue: bundle.object(forInfoDictionaryKey: "MotionpaperReleaseChannel") as? String ?? "") ?? .autobuild
        if let commit = bundle.object(forInfoDictionaryKey: "MotionpaperCommit") as? String,
           let address = bundle.object(forInfoDictionaryKey: "MotionpaperUpdateURL") as? String,
           let url = URL(string: address),
           let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let publicKeyValue = (bundle.object(forInfoDictionaryKey: "MotionpaperUpdatePublicKey") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var parsedKey: Curve25519.Signing.PublicKey?
            var keyError: String?
            if let publicKeyValue, !publicKeyValue.isEmpty, publicKeyValue != "pending-build" {
                do {
                    parsedKey = try UpdateService.parsePublicKey(publicKeyValue)
                } catch {
                    keyError = error.localizedDescription
                }
            }
            if let keyError {
                service = nil
                configurationError = keyError
            } else {
                let directory = caches.appendingPathComponent("local.motionpaper.app/Updates", isDirectory: true)
                service = UpdateService(feedURL: url, currentCommit: commit,
                                        currentVersion: channel == .stable ? bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String : nil,
                                        channel: channel, directory: directory, publicKey: parsedKey)
                configurationError = nil
            }
        } else {
            service = nil
            configurationError = nil
        }
    }

    func start() {
        guard !stopping, maintenance == nil else { return }
        refreshInstallationFailure()
        maintenance = Task { [weak self, service] in
            do { try await UpdateInstaller.removeStaleInstallations(application: Bundle.main.bundleURL) }
            catch {
                self?.logger.error("Stale update cleanup failed: \(error.localizedDescription, privacy: .public)")
            }
            do { try await service?.removeStaleDownloads() }
            catch {
                self?.logger.error("Stale download cleanup failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func menuWillOpen() {
        refreshInstallationFailure()
        // Keep an installer failure visible until the user chooses to check again.
        if case .installFailed = state { return }
        if let lastSuccessfulCheckAt, now() - lastSuccessfulCheckAt < checkCooldown {
            return
        }
        checkForUpdates(background: true)
    }

    func installAvailableUpdate() {
        guard case .available(let manifest) = state, let service else { return }
        cancelBackgroundCheckIfNeeded()
        install(manifest, using: service)
    }

    func refreshInstallationFailure() {
        guard !stopping, !state.isBusy, operation == nil else { return }
        do {
            if let failure = try UpdateInstallationFailure.consume(application: Bundle.main.bundleURL) {
                state = .installFailed(failure.message)
            }
        } catch {
            logger.error("Unable to read installation result: \(error.localizedDescription, privacy: .public)")
            state = .installFailed(error.localizedDescription)
        }
    }

    func installStableRelease() {
        guard let availableStableRelease, let service else { return }
        cancelBackgroundCheckIfNeeded()
        install(availableStableRelease, using: service)
    }

    private func cancelBackgroundCheckIfNeeded() {
        guard isBackgroundCheck, let pending = operation else { return }
        pending.cancel()
        operation = nil
        isBackgroundCheck = false
    }

    func stop() -> Task<Void, Never>? {
        if let shutdown { return shutdown }
        stopping = true
        let cleanup = maintenance
        cleanup?.cancel()
        maintenance = nil
        let pending = operation
        pending?.cancel()
        operation = nil
        isBackgroundCheck = false
        let stable = stableCheck
        stable?.cancel()
        stableCheck = nil
        guard cleanup != nil || pending != nil || stable != nil else { return nil }
        let shutdown = Task { [service] in
            await service?.cancel()
            await pending?.value
            await stable?.value
            await cleanup?.value
        }
        self.shutdown = shutdown
        return shutdown
    }

    func checkForUpdates() {
        checkForUpdates(background: false)
    }

    private func checkForUpdates(background: Bool) {
        guard !stopping, !state.isBusy, operation == nil else { return }
        guard let service else {
            state = .checkFailed(configurationError ?? AppStrings.updateUnconfigured)
            return
        }
        checkStableRelease(preserveExisting: background)
        let preservedAvailable: UpdateManifest?
        if background, case .available(let existing) = state {
            preservedAvailable = existing
            isBackgroundCheck = true
        } else {
            preservedAvailable = nil
            isBackgroundCheck = false
            state = .checking
        }
        operation = Task { [weak self] in
            guard let self else { return }
            let result: Result<UpdateManifest?, any Error>
            do {
                result = .success(try await service.check())
            } catch {
                result = .failure(error)
            }
            let wasBackground = isBackgroundCheck
            operation = nil
            isBackgroundCheck = false
            guard !Task.isCancelled, !stopping else { return }
            switch result {
            case .success(let manifest):
                lastSuccessfulCheckAt = now()
                state = manifest.map(State.available) ?? .upToDate
            case .failure(let error):
                logger.error("Update check failed: \(error.localizedDescription, privacy: .public)")
                if wasBackground, let preservedAvailable {
                    // Preserve the already-available update item on a transient background refresh error.
                    state = .available(preservedAvailable)
                } else {
                    state = .checkFailed(error.localizedDescription)
                }
            }
            refreshInstallationFailure()
        }
    }

    private func checkStableRelease(preserveExisting: Bool) {
        guard channel == .autobuild, let service, stableCheck == nil else { return }
        if !preserveExisting, availableStableRelease != nil {
            // Keep existing stable release visible during refresh to prevent menu height flicker.
        }
        stableCheck = Task { [weak self] in
            guard let self else { return }
            defer { stableCheck = nil }
            do {
                let manifest = try await service.check(channel: .stable)
                guard !Task.isCancelled, !stopping else { return }
                let changed = availableStableRelease != manifest
                availableStableRelease = manifest
                if changed {
                    onStableReleaseChange?(manifest)
                }
            } catch {
                guard !Task.isCancelled, !stopping else { return }
                logger.error("Stable release check failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // A rolling Autobuild can replace its asset after the user checked for updates.
    // Refresh once on a missing image, and only follow a different asset URL.
    func withUpdateImage<Value: Sendable>(
        _ manifest: UpdateManifest,
        using service: UpdateService,
        onProgress: (@Sendable (UpdateDownloadProgress) -> Void)? = nil,
        operation: @escaping @Sendable (URL, UpdateManifest) async throws -> Value
    ) async throws -> Value? {
        func attempt(_ target: UpdateManifest) async throws -> Result<Value, any Error> {
            try await service.withDownloadedImage(target, onProgress: onProgress) { image in
                do { return .success(try await operation(image, target)) }
                catch { return .failure(error) }
            }
        }

        let result: Result<Value, any Error>
        do {
            result = try await attempt(manifest)
        } catch UpdateError.httpStatus(404) where channel == .autobuild && manifest.version == nil {
            guard let latest = try await service.check(channel: .autobuild) else { return nil }
            guard latest.downloadURL != manifest.downloadURL else { throw UpdateError.httpStatus(404) }
            state = .downloading(latest, progress: nil)
            result = try await attempt(latest)
        }
        return try result.get()
    }

    private func install(_ manifest: UpdateManifest, using service: UpdateService) {
        guard !stopping, !state.isBusy, operation == nil else { return }
        state = .downloading(manifest, progress: nil)
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                try UpdateInstallationFailure.clear(application: Bundle.main.bundleURL)
                try UpdateInstaller.validateDestination(Bundle.main.bundleURL)
                let progressHandler: @Sendable (UpdateDownloadProgress) -> Void = { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, case .downloading(let current, _) = self.state else { return }
                        self.state = .downloading(current, progress: progress)
                    }
                }
                let update = try await withUpdateImage(manifest, using: service, onProgress: progressHandler) { [weak self] image, target in
                    try Task.checkCancellation()
                    await MainActor.run { self?.state = .installing }
                    return try await UpdateInstaller.prepare(image: image, manifest: target,
                                                             application: Bundle.main.bundleURL)
                }
                guard let update else {
                    operation = nil
                    guard !Task.isCancelled, !stopping else { return }
                    state = .upToDate
                    return
                }
                var handedOff = false
                defer { if !handedOff { update.discard() } }
                try await update.startInstaller(parentPID: ProcessInfo.processInfo.processIdentifier)
                handedOff = true
                operation = nil
                // Start AppKit's modal termination loop outside the main queue,
                // leaving it available to finish asynchronous shutdown tasks.
                RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            } catch {
                operation = nil
                guard !Task.isCancelled, !stopping else { return }
                logger.error("Update installation failed: \(error.localizedDescription, privacy: .public)")
                state = .installFailed(error.localizedDescription)
                refreshInstallationFailure()
            }
        }
    }
}
