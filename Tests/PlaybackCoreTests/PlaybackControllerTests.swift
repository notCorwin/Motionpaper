import Foundation
import PlaybackCore
import Testing

@MainActor
private final class Session: PlaybackSession {
    private(set) var releases = 0
    var onRelease: (() -> Void)?
    func release() {
        releases += 1
        onRelease?()
    }
}

private enum TransientFailure: Error { case unavailable }
private enum PermanentFailure: NonRetryablePlaybackError { case unavailable }

@MainActor
private func waitFor(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !condition(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(1))
    }
    #expect(condition())
}

@Test @MainActor
func repeatedEnableAcquiresOnceAndDisableReleasesOnce() async throws {
    let session = Session()
    var acquisitions = 0
    let controller = PlaybackController { acquisitions += 1; return session }
    controller.setEnabled(true)
    controller.setEnabled(true)
    try await waitFor { controller.state == .enabled }
    controller.setEnabled(true)
    #expect(acquisitions == 1)
    controller.setEnabled(false)
    controller.setEnabled(false)
    #expect(controller.state == .disabled)
    #expect(session.releases == 1)
}

@Test @MainActor
func disablingDuringAcquisitionReleasesTheLateResult() async throws {
    let session = Session()
    var pending: CheckedContinuation<any PlaybackSession, any Error>?
    let controller = PlaybackController {
        try await withCheckedThrowingContinuation { pending = $0 }
    }
    controller.setEnabled(true)
    try await waitFor { pending != nil }
    controller.setEnabled(false)
    pending?.resume(returning: session)
    try await waitFor { session.releases == 1 }
    #expect(controller.state == .disabled)
}

@Test @MainActor
func anOldRequestCannotReplaceANewerSession() async throws {
    let old = Session()
    let current = Session()
    var pending: CheckedContinuation<any PlaybackSession, any Error>?
    var acquisitions = 0
    let controller = PlaybackController {
        acquisitions += 1
        if acquisitions == 1 {
            return try await withCheckedThrowingContinuation { pending = $0 }
        }
        return current
    }
    controller.setEnabled(true)
    try await waitFor { pending != nil }
    controller.setEnabled(false)
    controller.setEnabled(true)
    try await waitFor { controller.state == .enabled }
    pending?.resume(returning: old)
    try await waitFor { old.releases == 1 }
    #expect(current.releases == 0)
    #expect(controller.state == .enabled)
    controller.setEnabled(false)
    #expect(current.releases == 1)
}

@Test @MainActor
func successiveFailuresRespectRetryIntervalDespiteRepeatedEnable() async throws {
    let interval = Duration.milliseconds(150)
    let session = Session()
    var acquisitions: [ContinuousClock.Instant] = []
    var retries: [ContinuousClock.Instant] = []
    var states: [PlaybackController.State] = []
    var duplicateEnablesPreservedRetryState = true
    let controller = PlaybackController(retryInterval: interval) {
        acquisitions.append(.now)
        if acquisitions.count <= 3 { throw TransientFailure.unavailable }
        return session
    }
    controller.onStateChange = { [weak controller] state in
        states.append(state)
        if case .retrying = state {
            retries.append(.now)
            controller?.setEnabled(true)
            controller?.setEnabled(true)
            duplicateEnablesPreservedRetryState = duplicateEnablesPreservedRetryState
                && controller?.state == state
        }
    }

    controller.setEnabled(true)
    for count in 1...3 {
        try await waitFor { retries.count >= count }
        try await Task.sleep(for: .milliseconds(40))
        controller.setEnabled(true)
        controller.setEnabled(true)
    }
    try await waitFor { controller.state == .enabled }
    #expect(acquisitions.count == 4)
    #expect(retries.count == 3)
    #expect(states.filter { $0 == .starting }.count == 1)
    #expect(duplicateEnablesPreservedRetryState)
    if acquisitions.count == 4, retries.count == 3 {
        for (retry, acquisition) in zip(retries, acquisitions.dropFirst()) {
            let elapsed = retry.duration(to: acquisition)
            // MainActor contention can delay a retry; it must never start before its interval.
            #expect(elapsed >= interval)
        }
    }
    controller.setEnabled(false)
    #expect(session.releases == 1)
}

@Test @MainActor
func disablingWhileWaitingCancelsTheRetry() async throws {
    var acquisitions = 0
    let controller = PlaybackController(retryInterval: .milliseconds(40)) {
        acquisitions += 1
        throw TransientFailure.unavailable
    }
    controller.setEnabled(true)
    try await waitFor {
        if case .retrying = controller.state { return true }
        return false
    }
    controller.setEnabled(false)
    try await Task.sleep(for: .milliseconds(80))
    #expect(controller.state == .disabled)
    #expect(acquisitions == 1)
}

@Test @MainActor
func timeoutRecoversAutomaticallyAndReleasesItsLateResult() async throws {
    let old = Session()
    let current = Session()
    var pending: CheckedContinuation<any PlaybackSession, any Error>?
    var acquisitions = 0
    var retried = false
    let controller = PlaybackController(acquisitionTimeout: .milliseconds(25),
                                        retryInterval: .milliseconds(5)) {
        acquisitions += 1
        if acquisitions == 1 {
            return try await withCheckedThrowingContinuation { pending = $0 }
        }
        return current
    }
    controller.onStateChange = { state in
        if case .retrying = state { retried = true }
    }
    controller.setEnabled(true)
    try await waitFor { pending != nil }
    try await waitFor { controller.state == .enabled }
    #expect(acquisitions == 2)
    #expect(retried)
    pending?.resume(returning: old)
    try await waitFor { old.releases == 1 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(controller.state == .enabled)
    #expect(acquisitions == 2)
    #expect(current.releases == 0)
    controller.setEnabled(false)
    #expect(current.releases == 1)
}

@Test @MainActor
func disablingAStalledAcquisitionCancelsItsDeadline() async throws {
    let session = Session()
    var pending: CheckedContinuation<any PlaybackSession, any Error>?
    var acquisitions = 0
    let controller = PlaybackController(acquisitionTimeout: .milliseconds(25),
                                        retryInterval: .milliseconds(5)) {
        acquisitions += 1
        return try await withCheckedThrowingContinuation { pending = $0 }
    }
    controller.setEnabled(true)
    try await waitFor { pending != nil }
    controller.setEnabled(false)
    try await Task.sleep(for: .milliseconds(50))
    #expect(controller.state == .disabled)
    #expect(acquisitions == 1)
    pending?.resume(returning: session)
    try await waitFor { session.releases == 1 }
    #expect(controller.state == .disabled)
}

@Test @MainActor
func permanentFailureDoesNotRetryUntilPlaybackIsReenabled() async throws {
    var acquisitions = 0
    let controller = PlaybackController(retryInterval: .milliseconds(10)) {
        acquisitions += 1
        throw PermanentFailure.unavailable
    }
    controller.setEnabled(true)
    try await waitFor {
        if case .failed = controller.state { return true }
        return false
    }
    controller.setEnabled(true)
    try await Task.sleep(for: .milliseconds(30))
    if case .failed = controller.state {} else {
        Issue.record("Expected a permanent failure")
    }
    #expect(acquisitions == 1)
    controller.setEnabled(false)
    controller.setEnabled(true)
    try await waitFor {
        if case .failed = controller.state { return true }
        return false
    }
    #expect(acquisitions == 2)
    controller.setEnabled(false)
}

@Test @MainActor
func disablingFromStartingCallbackCancelsTheNotYetStartedRequest() async throws {
    var acquisitions = 0
    let controller = PlaybackController(acquisitionTimeout: .milliseconds(15),
                                        retryInterval: .milliseconds(5)) {
        acquisitions += 1
        return Session()
    }
    controller.onStateChange = { [weak controller] state in
        if state == .starting { controller?.setEnabled(false) }
    }
    controller.setEnabled(true)
    try await Task.sleep(for: .milliseconds(30))
    #expect(controller.state == .disabled)
    #expect(acquisitions == 0)
}

@Test @MainActor
func reentrantDisableAndEnableFromRetryCallbackCancelsTheOldRetry() async throws {
    let session = Session()
    var acquisitions = 0
    var restarted = false
    let controller = PlaybackController(retryInterval: .milliseconds(30)) {
        acquisitions += 1
        if acquisitions == 1 { throw TransientFailure.unavailable }
        return session
    }
    controller.onStateChange = { [weak controller] state in
        if case .retrying = state, !restarted {
            restarted = true
            controller?.setEnabled(false)
            controller?.setEnabled(true)
        }
    }
    controller.setEnabled(true)
    try await waitFor { controller.state == .enabled }
    try await Task.sleep(for: .milliseconds(60))
    #expect(restarted)
    #expect(acquisitions == 2)
    #expect(controller.state == .enabled)
    #expect(session.releases == 0)
    controller.setEnabled(false)
    #expect(session.releases == 1)
}

@Test @MainActor
func refreshReacquiresActiveSessionAndIgnoresDisabledOrPermanentFailure() async throws {
    let first = Session()
    let second = Session()
    var acquisitions = 0
    let controller = PlaybackController {
        acquisitions += 1
        return acquisitions == 1 ? first : second
    }

    controller.refresh()
    #expect(acquisitions == 0)

    controller.setEnabled(true)
    try await waitFor { controller.state == .enabled }
    #expect(acquisitions == 1)
    #expect(first.releases == 0)

    controller.refresh()
    try await waitFor { controller.state == .enabled && acquisitions == 2 }
    #expect(first.releases == 1)
    #expect(second.releases == 0)

    second.onRelease = { [weak controller] in controller?.setEnabled(false) }
    controller.refresh()
    #expect(controller.state == .disabled)
    #expect(second.releases == 1)

    var permanentAttempts = 0
    let failing = PlaybackController {
        permanentAttempts += 1
        throw PermanentFailure.unavailable
    }
    failing.setEnabled(true)
    try await waitFor {
        if case .failed = failing.state { return true }
        return false
    }
    failing.refresh()
    try await Task.sleep(for: .milliseconds(25))
    #expect(acquisitions == 2)
    #expect(permanentAttempts == 1)
    failing.setEnabled(false)
}

@Test @MainActor
func playbackPolicyPausesInLowPowerModeAndDebouncesWakeRefresh() async throws {
    var sessions: [Session] = []
    let controller = PlaybackController {
        let session = Session()
        sessions.append(session)
        return session
    }
    var currentTime = ContinuousClock.now
    var observedLowPower: [Bool] = []
    let policy = PlaybackPolicyController(
        playback: controller,
        wakeDebounceInterval: .seconds(2),
        now: { currentTime }
    )
    policy.onLowPowerModeChange = { observedLowPower.append($0) }

    policy.start(isLowPowerMode: true)
    try await Task.sleep(for: .milliseconds(20))
    #expect(controller.state == .disabled)
    #expect(sessions.isEmpty)
    #expect(observedLowPower == [true])

    // Wake while in Low Power Mode must not resume playback.
    policy.handleSystemWake()
    try await Task.sleep(for: .milliseconds(20))
    #expect(sessions.isEmpty)

    // Exiting Low Power Mode starts playback.
    policy.updateLowPowerMode(false)
    try await waitFor { controller.state == .enabled }
    #expect(sessions.count == 1)
    #expect(observedLowPower == [true, false])

    // First wake refreshes; a rapid second wake within debounce window is coalesced.
    policy.handleSystemWake()
    try await waitFor { controller.state == .enabled && sessions.count == 2 }
    #expect(sessions[0].releases == 1)

    currentTime = currentTime.advanced(by: .seconds(1))
    policy.handleSystemWake()
    try await Task.sleep(for: .milliseconds(20))
    #expect(sessions.count == 2)

    // After the debounce interval elapses, wake refreshes again.
    currentTime = currentTime.advanced(by: .seconds(2))
    policy.handleSystemWake()
    try await waitFor { controller.state == .enabled && sessions.count == 3 }
    #expect(sessions[1].releases == 1)

    // Re-entering Low Power Mode pauses playback and releases the assertion.
    policy.updateLowPowerMode(true)
    #expect(controller.state == .disabled)
    #expect(sessions[2].releases == 1)

    let policySnapshot = policy.diagnosticsSnapshot
    #expect(policySnapshot.wakeEventsReceived == 4)
    #expect(policySnapshot.wakeRefreshesTriggered == 2)
    #expect(policySnapshot.wakeRefreshesDebounced == 1)
    #expect(policySnapshot.wakeEventsIgnoredLowPower == 1)
    #expect(policySnapshot.lastWakeAt != nil)

    policy.stop()
}

@Test @MainActor
func diagnosticsSnapshotTracksFailuresTimeoutsAndManualRetryAfterPermanentFailure() async throws {
    let underlying = NSError(domain: "com.apple.xpc", code: 4099, userInfo: [NSLocalizedDescriptionKey: "XPC interrupted"])
    let nestedError = NSError(
        domain: "com.apple.wallpaper",
        code: 12,
        userInfo: [
            NSLocalizedDescriptionKey: "Wallpaper service unreachable",
            NSUnderlyingErrorKey: underlying,
        ]
    )

    var attempt = 0
    var stalled: CheckedContinuation<any PlaybackSession, any Error>?
    let session = Session()
    let controller = PlaybackController(acquisitionTimeout: .milliseconds(20), retryInterval: .milliseconds(10)) {
        attempt += 1
        switch attempt {
        case 1:
            return try await withCheckedThrowingContinuation { stalled = $0 }
        case 2:
            throw nestedError
        case 3:
            throw PermanentFailure.unavailable
        default:
            return session
        }
    }

    let policy = PlaybackPolicyController(playback: controller)
    policy.start(isLowPowerMode: false)

    try await waitFor {
        if case .failed = controller.state { return true }
        return false
    }
    stalled?.resume(throwing: TransientFailure.unavailable)

    let failedSnapshot = controller.diagnosticsSnapshot
    #expect(failedSnapshot.acquisitionAttempts == 3)
    #expect(failedSnapshot.successfulAcquisitions == 0)
    #expect(failedSnapshot.failureCount == 3)
    #expect(failedSnapshot.consecutiveFailures == 3)
    #expect(failedSnapshot.timeoutCount == 1)
    #expect(failedSnapshot.lastFailureAt != nil)
    #expect(failedSnapshot.lastError != nil)

    // Manual refresh retries even after a permanent failure.
    #expect(policy.manualRefresh() == true)
    try await waitFor { controller.state == .enabled }

    let recoveredSnapshot = controller.diagnosticsSnapshot
    #expect(recoveredSnapshot.acquisitionAttempts == 4)
    #expect(recoveredSnapshot.successfulAcquisitions == 1)
    #expect(recoveredSnapshot.consecutiveFailures == 0)
    #expect(recoveredSnapshot.lastSuccessAt != nil)
    #expect(recoveredSnapshot.lastAcquisitionDurationMs != nil)

    // Manual refresh is skipped while Low Power Mode is active.
    policy.updateLowPowerMode(true)
    #expect(policy.manualRefresh() == false)
    #expect(controller.state == .disabled)
    policy.stop()
}

@Test @MainActor
func diagnosticsSnapshotCapturesStructuredNSErrorDetail() async throws {
    let underlying = NSError(domain: "com.apple.xpc", code: 4099, userInfo: [NSLocalizedDescriptionKey: "Connection invalidated"])
    let rootError = NSError(
        domain: "com.apple.wallpaper",
        code: 7,
        userInfo: [
            NSLocalizedDescriptionKey: "Assertion rejected",
            NSUnderlyingErrorKey: underlying,
        ]
    )
    let controller = PlaybackController(retryInterval: .seconds(10)) {
        throw rootError
    }
    controller.setEnabled(true)
    try await waitFor {
        if case .retrying = controller.state { return true }
        return false
    }
    let detail = controller.diagnosticsSnapshot.lastErrorDetail ?? ""
    #expect(detail.contains("domain=com.apple.wallpaper"))
    #expect(detail.contains("code=7"))
    #expect(detail.contains("domain=com.apple.xpc"))
    #expect(detail.contains("code=4099"))
    controller.setEnabled(false)
}
