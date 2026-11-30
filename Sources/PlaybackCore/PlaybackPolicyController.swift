import Foundation

/// Coordinates wallpaper playback with Low Power Mode and system/display wake events.
@MainActor
public final class PlaybackPolicyController {
    private let playback: PlaybackController
    private let wakeDebounceInterval: Duration
    private let now: @MainActor () -> ContinuousClock.Instant
    private var isStarted = false
    private var lastWakeRefreshAt: ContinuousClock.Instant?

    public private(set) var isLowPowerMode = false {
        didSet {
            guard isLowPowerMode != oldValue else { return }
            onLowPowerModeChange?(isLowPowerMode)
        }
    }

    public var onLowPowerModeChange: (@MainActor (Bool) -> Void)?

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

    public func handleSystemWake() {
        guard isStarted, !isLowPowerMode else { return }
        let current = now()
        if let lastWakeRefreshAt, current - lastWakeRefreshAt < wakeDebounceInterval {
            return
        }
        lastWakeRefreshAt = current
        playback.refresh()
    }

    public func stop() {
        isStarted = false
        lastWakeRefreshAt = nil
        playback.setEnabled(false)
    }
}
