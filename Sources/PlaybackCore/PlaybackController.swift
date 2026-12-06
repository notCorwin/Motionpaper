import Foundation

/// A resource that keeps the native wallpaper playing until released.
@MainActor
public protocol PlaybackSession: AnyObject {
    func release()
}

/// An acquisition failure that cannot be resolved by retrying.
public protocol NonRetryablePlaybackError: Error {}

enum PlaybackLocalization {
    static func string(_ key: String, zhHans: String, en: String) -> String {
        let sentinel = "\u{0000}\(key)\u{0000}"
        let resolved = Bundle.main.localizedString(forKey: key, value: sentinel, table: nil)
        if resolved != sentinel { return resolved }
        let prefersChinese = Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? false
        return prefersChinese ? zhHans : en
    }
}

@MainActor
public final class PlaybackController {
    public enum State: Equatable, Sendable {
        case disabled
        case starting
        case enabled
        case retrying(String)
        case failed(String)
    }

    public struct DiagnosticsSnapshot: Equatable, Sendable {
        public let state: State
        public let acquisitionAttempts: Int
        public let successfulAcquisitions: Int
        public let failureCount: Int
        public let consecutiveFailures: Int
        public let timeoutCount: Int
        public let lastAttemptAt: Date?
        public let lastSuccessAt: Date?
        public let lastFailureAt: Date?
        public let lastAcquisitionDurationMs: Int?
        public let lastError: String?
        public let lastErrorDetail: String?

        public init(
            state: State,
            acquisitionAttempts: Int = 0,
            successfulAcquisitions: Int = 0,
            failureCount: Int = 0,
            consecutiveFailures: Int = 0,
            timeoutCount: Int = 0,
            lastAttemptAt: Date? = nil,
            lastSuccessAt: Date? = nil,
            lastFailureAt: Date? = nil,
            lastAcquisitionDurationMs: Int? = nil,
            lastError: String? = nil,
            lastErrorDetail: String? = nil
        ) {
            self.state = state
            self.acquisitionAttempts = acquisitionAttempts
            self.successfulAcquisitions = successfulAcquisitions
            self.failureCount = failureCount
            self.consecutiveFailures = consecutiveFailures
            self.timeoutCount = timeoutCount
            self.lastAttemptAt = lastAttemptAt
            self.lastSuccessAt = lastSuccessAt
            self.lastFailureAt = lastFailureAt
            self.lastAcquisitionDurationMs = lastAcquisitionDurationMs
            self.lastError = lastError
            self.lastErrorDetail = lastErrorDetail
        }
    }

    private enum Activity {
        case acquiring(request: Task<Void, Never>, deadline: Task<Void, Never>)
        case playing(any PlaybackSession)
        case waitingToRetry(Task<Void, Never>)
        case failed

        @MainActor
        func stop() {
            switch self {
            case .acquiring(let request, let deadline):
                deadline.cancel()
                request.cancel()
            case .playing(let session): session.release()
            case .waitingToRetry(let retry): retry.cancel()
            case .failed: break
            }
        }
    }

    public private(set) var state: State = .disabled {
        didSet { onStateChange?(state) }
    }
    public var onStateChange: (@MainActor (State) -> Void)?

    public var diagnosticsSnapshot: DiagnosticsSnapshot {
        DiagnosticsSnapshot(
            state: state,
            acquisitionAttempts: acquisitionAttempts,
            successfulAcquisitions: successfulAcquisitions,
            failureCount: failureCount,
            consecutiveFailures: consecutiveFailures,
            timeoutCount: timeoutCount,
            lastAttemptAt: lastAttemptAt,
            lastSuccessAt: lastSuccessAt,
            lastFailureAt: lastFailureAt,
            lastAcquisitionDurationMs: lastAcquisitionDurationMs,
            lastError: lastError,
            lastErrorDetail: lastErrorDetail
        )
    }

    private let acquire: @MainActor () async throws -> any PlaybackSession
    private let acquisitionTimeout: Duration
    private let retryInterval: Duration
    private var activity: Activity?
    private var acquisitionAttempts = 0
    private var successfulAcquisitions = 0
    private var failureCount = 0
    private var consecutiveFailures = 0
    private var timeoutCount = 0
    private var lastAttemptAt: Date?
    private var lastSuccessAt: Date?
    private var lastFailureAt: Date?
    private var lastAcquisitionDurationMs: Int?
    private var lastError: String?
    private var lastErrorDetail: String?

    public init(acquisitionTimeout: Duration = .seconds(10),
                retryInterval: Duration = .seconds(3),
                acquire: @escaping @MainActor () async throws -> any PlaybackSession) {
        precondition(acquisitionTimeout > .zero, "acquisitionTimeout must be positive")
        precondition(retryInterval > .zero, "retryInterval must be positive")
        self.acquisitionTimeout = acquisitionTimeout
        self.retryInterval = retryInterval
        self.acquire = acquire
    }

    public func setEnabled(_ enabled: Bool) {
        if enabled {
            if activity == nil { startAcquisition() }
        } else if let previous = activity {
            activity = nil
            previous.stop()
            if activity == nil, state != .disabled { state = .disabled }
        }
    }

    /// Re-acquires the active playback assertion (for example after system or display wake).
    /// No-ops if playback is disabled, an acquisition is already in flight, or playback failed permanently.
    public func refresh() {
        switch activity {
        case .playing, .waitingToRetry: startAcquisition()
        default: break
        }
    }

    /// Immediately attempts a fresh playback assertion, including after a permanent failure.
    /// No-ops if playback is disabled or an acquisition is already in flight.
    public func retryNow() {
        switch activity {
        case .playing, .waitingToRetry, .failed: startAcquisition()
        default: break
        }
    }

    private func startAcquisition() {
        let previous = activity
        // Native acquisition can ignore cancellation or never resume, so its
        // deadline must not wait for the request task to finish.
        let deadline = Task { @MainActor [weak self, acquisitionTimeout] in
            do { try await Task.sleep(for: acquisitionTimeout) }
            catch { return }
            guard let self, !Task.isCancelled, case .acquiring(let request, _) = self.activity else { return }
            let message = PlaybackLocalization.string(
                "playback.timeout",
                zhHans: "开始播放超时。",
                en: "Timed out starting wallpaper playback."
            )
            self.failureCount += 1
            self.consecutiveFailures += 1
            self.timeoutCount += 1
            self.lastFailureAt = Date()
            self.lastError = message
            self.lastErrorDetail = "Acquisition timed out after \(Self.formatDuration(acquisitionTimeout))"
            self.scheduleRetry(message, cancelling: request)
        }
        let request = Task { @MainActor [weak self, acquire] in
            guard let self, !Task.isCancelled else {
                deadline.cancel()
                return
            }
            self.acquisitionAttempts += 1
            self.lastAttemptAt = Date()
            let startedAt = ContinuousClock.now
            let result: Result<any PlaybackSession, any Error>
            do { result = .success(try await acquire()) }
            catch { result = .failure(error) }
            deadline.cancel()
            guard !Task.isCancelled else {
                if case .success(let session) = result { session.release() }
                return
            }
            let elapsed = startedAt.duration(to: .now)
            switch result {
            case .success(let session):
                self.successfulAcquisitions += 1
                self.consecutiveFailures = 0
                self.lastSuccessAt = Date()
                self.lastAcquisitionDurationMs = Self.milliseconds(from: elapsed)
                self.activity = .playing(session)
                self.state = .enabled
            case .failure(let error):
                let message = String(describing: error)
                guard !Task.isCancelled else { return }
                self.failureCount += 1
                self.consecutiveFailures += 1
                self.lastFailureAt = Date()
                self.lastError = message
                self.lastErrorDetail = Self.detailedErrorDescription(error)
                if error is any NonRetryablePlaybackError {
                    self.activity = .failed
                    self.state = .failed(message)
                } else {
                    self.scheduleRetry(message)
                }
            }
        }
        // Releasing a session can reenter the controller. Reserve this request first.
        activity = .acquiring(request: request, deadline: deadline)
        previous?.stop()
        guard !request.isCancelled else { return }
        // Keep recovery visible while the next acquisition is in flight.
        if case .retrying = state { return }
        state = .starting
    }

    private func scheduleRetry(_ message: String, cancelling request: Task<Void, Never>? = nil) {
        let retry = Task { @MainActor [weak self, retryInterval] in
            do { try await Task.sleep(for: retryInterval) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.startAcquisition()
        }
        activity = .waitingToRetry(retry)
        request?.cancel()
        guard !retry.isCancelled else { return }
        state = .retrying(message)
    }

    private static func milliseconds(from duration: Duration) -> Int {
        let components = duration.components
        let ms = components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
        return max(0, Int(clamping: ms))
    }

    private static func formatDuration(_ duration: Duration) -> String {
        let ms = milliseconds(from: duration)
        if ms % 1_000 == 0 {
            return "\(ms / 1_000)s"
        }
        return "\(ms)ms"
    }

    private static func detailedErrorDescription(_ error: any Error) -> String? {
        let nsError = error as NSError
        let described = String(describing: error)
        let underlying = formatUnderlyingError(nsError.userInfo[NSUnderlyingErrorKey] as? NSError, depth: 0)
        let hasExtraInfo = underlying != nil
            || (nsError.localizedDescription != described && !nsError.localizedDescription.isEmpty)
        guard hasExtraInfo else { return nil }
        var parts = ["domain=\(nsError.domain)", "code=\(nsError.code)"]
        if !nsError.localizedDescription.isEmpty && nsError.localizedDescription != described {
            parts.append("description=\(nsError.localizedDescription)")
        }
        if let underlying {
            parts.append("underlying=(\(underlying))")
        }
        return parts.joined(separator: ", ")
    }

    private static func formatUnderlyingError(_ error: NSError?, depth: Int) -> String? {
        guard let error, depth < 3 else { return nil }
        var parts = ["domain=\(error.domain)", "code=\(error.code)"]
        if !error.localizedDescription.isEmpty {
            parts.append("description=\(error.localizedDescription)")
        }
        if let nested = formatUnderlyingError(error.userInfo[NSUnderlyingErrorKey] as? NSError, depth: depth + 1) {
            parts.append("underlying=(\(nested))")
        }
        return parts.joined(separator: ", ")
    }
}
