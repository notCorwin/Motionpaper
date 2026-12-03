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

    private let acquire: @MainActor () async throws -> any PlaybackSession
    private let acquisitionTimeout: Duration
    private let retryInterval: Duration
    private var activity: Activity?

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
            self.scheduleRetry(message, cancelling: request)
        }
        let request = Task { @MainActor [weak self, acquire] in
            guard self != nil, !Task.isCancelled else {
                deadline.cancel()
                return
            }
            let result: Result<any PlaybackSession, any Error>
            do { result = .success(try await acquire()) }
            catch { result = .failure(error) }
            deadline.cancel()
            guard let self, !Task.isCancelled else {
                if case .success(let session) = result { session.release() }
                return
            }
            switch result {
            case .success(let session):
                self.activity = .playing(session)
                self.state = .enabled
            case .failure(let error):
                let message = String(describing: error)
                guard !Task.isCancelled else { return }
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
}
