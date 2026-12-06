import Foundation

/// Coordinates wallpaper playback with Low Power Mode and system/display wake events.
@MainActor
public final class PlaybackPolicyController {
    public struct DiagnosticsSnapshot: Equatable, Sendable {
        public let isStarted: Bool
        public let isLowPowerMode: Bool
        public let wakeEventsReceived: Int
        public let wakeRefreshesTriggered: Int
        public let wakeRefreshesDebounced: Int
        public let wakeEventsIgnoredLowPower: Int
        public let lastWakeAt: Date?

        public init(
            isStarted: Bool = true,
            isLowPowerMode: Bool = false,
            wakeEventsReceived: Int = 0,
            wakeRefreshesTriggered: Int = 0,
            wakeRefreshesDebounced: Int = 0,
            wakeEventsIgnoredLowPower: Int = 0,
            lastWakeAt: Date? = nil
        ) {
            self.isStarted = isStarted
            self.isLowPowerMode = isLowPowerMode
            self.wakeEventsReceived = wakeEventsReceived
            self.wakeRefreshesTriggered = wakeRefreshesTriggered
            self.wakeRefreshesDebounced = wakeRefreshesDebounced
            self.wakeEventsIgnoredLowPower = wakeEventsIgnoredLowPower
            self.lastWakeAt = lastWakeAt
        }
    }

    public enum WakeHandlingResult: Equatable, Sendable {
        case ignoredNotStarted
        case ignoredLowPowerMode
        case debounced
        case refreshed
    }

    private let playback: PlaybackController
    private let wakeDebounceInterval: Duration
    private let now: @MainActor () -> ContinuousClock.Instant
    private var isStarted = false
    private var lastWakeRefreshAt: ContinuousClock.Instant?
    private var wakeEventsReceived = 0
    private var wakeRefreshesTriggered = 0
    private var wakeRefreshesDebounced = 0
    private var wakeEventsIgnoredLowPower = 0
    private var lastWakeAt: Date?

    public private(set) var isLowPowerMode = false {
        didSet {
            guard isLowPowerMode != oldValue else { return }
            onLowPowerModeChange?(isLowPowerMode)
        }
    }

    public var onLowPowerModeChange: (@MainActor (Bool) -> Void)?

    public var diagnosticsSnapshot: DiagnosticsSnapshot {
        DiagnosticsSnapshot(
            isStarted: isStarted,
            isLowPowerMode: isLowPowerMode,
            wakeEventsReceived: wakeEventsReceived,
            wakeRefreshesTriggered: wakeRefreshesTriggered,
            wakeRefreshesDebounced: wakeRefreshesDebounced,
            wakeEventsIgnoredLowPower: wakeEventsIgnoredLowPower,
            lastWakeAt: lastWakeAt
        )
    }

    public init(
        playback: PlaybackController,
        wakeDebounceInterval: Duration = .seconds(2),
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
    ) {
        precondition(wakeDebounceInterval >= .zero, "wakeDebounceInterval must be non-negative")
        self.playback = playback
        self.wakeDebounceInterval = wakeDebounceInterval
        self.now = now
    }

    public func start(isLowPowerMode: Bool) {
        isStarted = true
        let changed = self.isLowPowerMode != isLowPowerMode
        self.isLowPowerMode = isLowPowerMode
        if !changed {
            onLowPowerModeChange?(isLowPowerMode)
        }
        playback.setEnabled(!isLowPowerMode)
    }

    public func updateLowPowerMode(_ enabled: Bool) {
        isLowPowerMode = enabled
        guard isStarted else { return }
        playback.setEnabled(!enabled)
    }

    @discardableResult
    public func handleSystemWake() -> WakeHandlingResult {
        wakeEventsReceived += 1
        lastWakeAt = Date()
        guard isStarted else { return .ignoredNotStarted }
        guard !isLowPowerMode else {
            wakeEventsIgnoredLowPower += 1
            return .ignoredLowPowerMode
        }
        let current = now()
        if let lastWakeRefreshAt, current - lastWakeRefreshAt < wakeDebounceInterval {
            wakeRefreshesDebounced += 1
            return .debounced
        }
        lastWakeRefreshAt = current
        wakeRefreshesTriggered += 1
        playback.refresh()
        return .refreshed
    }

    /// Manually refreshes or retries wallpaper playback when policy allows playback.
    /// Returns `false` if playback is paused for Low Power Mode or the policy is not started.
    @discardableResult
    public func manualRefresh() -> Bool {
        guard isStarted, !isLowPowerMode else { return false }
        if playback.state == .disabled {
            playback.setEnabled(true)
        } else {
            playback.retryNow()
        }
        return true
    }

    public func stop() {
        isStarted = false
        lastWakeRefreshAt = nil
        playback.setEnabled(false)
    }
}
