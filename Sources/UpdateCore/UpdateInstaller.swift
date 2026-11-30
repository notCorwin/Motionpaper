import CryptoKit
import Darwin
import Foundation
import OSLog
import Synchronization

public enum UpdateInstaller {
    private static let logger = Logger(subsystem: "local.motionpaper.app", category: "installer")
    private static let maxCapturedErrorBytes = 4096

    public static func validateDestination(_ application: URL) throws {
        let application = application.resolvingSymlinksInPath()
        let volume = try application.resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeSupportsSwapRenamingKey])
        guard application.pathExtension == "app",
              !application.pathComponents.contains("AppTranslocation"),
              volume.volumeIsReadOnly != true,
              FileManager.default.isWritableFile(atPath: application.deletingLastPathComponent().path) else {
            throw UpdateError.installLocation
        }
        guard volume.volumeSupportsSwapRenaming == true else { throw UpdateError.unsupportedVolume }
    }

    // The download service has already verified the image's size and SHA-256.
    public static func prepare(image: URL, manifest: UpdateManifest, application: URL) async throws -> PreparedUpdate {
        let manager = FileManager.default
        let destination = application.resolvingSymlinksInPath()
        try validateDestination(destination)
        let previousCommit = try bundleCommit(destination)
        let previousIdentity = try applicationIdentity(destination)
        let directory = destination.deletingLastPathComponent()
            .appendingPathComponent(".motionpaper-update-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        var update = PreparedUpdate(directory: directory, destination: destination,
                                    commit: manifest.commit, previousCommit: previousCommit,
                                    previousIdentity: previousIdentity)
        update.preparationLease = try update.acquireLease()
        var prepared = false
        defer { if !prepared { update.discard() } }

        let mount = directory.appendingPathComponent("Image", isDirectory: true)
        try manager.createDirectory(at: mount, withIntermediateDirectories: false)
        var detached = false
        do {
            try Task.checkCancellation()
            try await run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-quiet",
                                               "-mountpoint", mount.path, image.path])
            try Task.checkCancellation()
            let source = mount.appendingPathComponent("Motionpaper.app", isDirectory: true)
            guard source.resolvingSymlinksInPath() == source else { throw UpdateError.invalidApplication }
            try await run("/usr/bin/ditto", [source.path, update.replacement.path])
            try Task.checkCancellation()
            try await validateApplication(update.replacement, commit: manifest.commit, version: manifest.version)
            try await run("/usr/bin/hdiutil", ["detach", "-quiet", mount.path])
            detached = true
            try manager.removeItem(at: mount)
            try Task.checkCancellation()

            // The running helper must survive replacement of its containing app bundle.
            try manager.copyItem(at: destination.appendingPathComponent("Contents/Helpers/MotionpaperUpdater"),
                                 to: update.helper)
            try JSONEncoder().encode(update).write(to: directory.appendingPathComponent("update.json"), options: .atomic)
            prepared = true
            return update
        } catch {
            // Also attempt detach if attach fails after partially mounting the volume or on cancellation.
            if !detached {
                try? await run("/usr/bin/hdiutil", ["detach", "-force", "-quiet", mount.path], allowCancellation: false)
            }
            throw error
        }
    }

    public static func installationInProgress(application: URL) throws -> Bool {
        for directory in try transactionDirectories(application: application) {
            if let update = try? PreparedUpdate.load(from: directory),
               update.destination != application.resolvingSymlinksInPath() { continue }
            do {
                let lease = try acquireLease(directory: directory)
                try lease.close()
            } catch UpdateError.installationInProgress { return true }
        }
        return false
    }

    // Only a successfully started app removes abandoned transactions and old backups.
    public static func removeStaleInstallations(application: URL) async throws {
        for directory in try transactionDirectories(application: application) {
            try Task.checkCancellation()
            let update = try? PreparedUpdate.load(from: directory)
            if let update, update.destination != application.resolvingSymlinksInPath() { continue }
            let lease: UpdateLease
            do { lease = try acquireLease(directory: directory) }
            catch UpdateError.installationInProgress { continue }
            defer { try? lease.close() }
            // Authorized transactions may hold the only recoverable old app.
            // A commit cannot identify which side of the swap is here: stable
            // and Autobuild releases can be built from the same commit.
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent("install").path),
               !FileManager.default.fileExists(atPath: directory.appendingPathComponent("completed").path) {
                continue
            }
            let mount = directory.appendingPathComponent("Image", isDirectory: true)
            if FileManager.default.fileExists(atPath: mount.path) {
                try? await run("/usr/bin/hdiutil", ["detach", "-force", "-quiet", mount.path])
            }
            try FileManager.default.removeItem(at: directory)
        }
    }

    private static func transactionDirectories(application: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: application.resolvingSymlinksInPath().deletingLastPathComponent(),
                                                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            .filter {
                let values = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return $0.lastPathComponent.hasPrefix(".motionpaper-update-") &&
                    values?.isDirectory == true && values?.isSymbolicLink == false
            }
            .map { $0.resolvingSymlinksInPath() }
    }

    static func acquireLease(directory: URL, shared: Bool = false, lockFile: String = "lock") throws -> UpdateLease {
        let descriptor = open(directory.appendingPathComponent(lockFile).path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(descriptor, (shared ? LOCK_SH : LOCK_EX) | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            if code == EWOULDBLOCK { throw UpdateError.installationInProgress }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return UpdateLease(fileDescriptor: descriptor)
    }

    static func applicationIdentity(_ application: URL) throws -> String {
        var metadata = stat()
        guard lstat(application.path, &metadata) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let information = try Data(contentsOf: application.appendingPathComponent("Contents/Info.plist"))
        let digest = SHA256.hash(data: information).map { String(format: "%02x", $0) }.joined()
        return "\(metadata.st_dev):\(metadata.st_ino):\(digest)"
    }

    static func bundleCommit(_ application: URL) throws -> String {
        let data = try Data(contentsOf: application.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "local.motionpaper.app",
              info["CFBundleExecutable"] as? String == "Motionpaper",
              let commit = info["MotionpaperCommit"] as? String,
              commit.utf8.count == 40,
              commit.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw UpdateError.invalidApplication
        }
        return commit
    }

    static func validateApplication(_ application: URL, commit: String, version: ReleaseVersion? = nil) async throws {
        guard try bundleCommit(application) == commit else { throw UpdateError.invalidApplication }
        if let version {
            let data = try Data(contentsOf: application.appendingPathComponent("Contents/Info.plist"))
            guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  info["MotionpaperReleaseChannel"] as? String == "stable",
                  info["CFBundleShortVersionString"] as? String == version.description else {
                throw UpdateError.invalidApplication
            }
        }
        try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "--all-architectures",
                                            "-R", "=identifier \"local.motionpaper.app\"", application.path])
    }

    static func run(_ executable: String, _ arguments: [String], allowCancellation: Bool = true) async throws {
        if allowCancellation { try Task.checkCancellation() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        let stderrBuffer = BoundedErrorBuffer(limit: maxCapturedErrorBytes)
        let readHandle = stderrPipe.fileHandleForReading
        readHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            stderrBuffer.append(chunk)
        }

        let state = ProcessCancellationState(process: process)
        let result: (status: Int32, cancelled: Bool) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let gate = ContinuationGate()
                process.terminationHandler = { terminated in
                    readHandle.readabilityHandler = nil
                    if let remaining = try? readHandle.readToEnd(), !remaining.isEmpty {
                        stderrBuffer.append(remaining)
                    }
                    try? readHandle.close()
                    let wasCancelled = state.markFinished()
                    if gate.claim() {
                        continuation.resume(returning: (terminated.terminationStatus, wasCancelled))
                    }
                }
                do {
                    try process.run()
                    try? stderrPipe.fileHandleForWriting.close()
                    if allowCancellation && Task.isCancelled {
                        state.cancelIfRunning()
                    }
                } catch {
                    readHandle.readabilityHandler = nil
                    try? readHandle.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    _ = state.markFinished()
                    if gate.claim() {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            if allowCancellation {
                state.cancelIfRunning()
            }
        }

        if allowCancellation && (result.cancelled || Task.isCancelled) {
            throw CancellationError()
        }
        guard result.status == 0 else {
            let name = URL(fileURLWithPath: executable).lastPathComponent
            let detail = stderrBuffer.formattedOutput()
            if detail.isEmpty {
                logger.error("Install command \(name, privacy: .public) failed with status \(result.status, privacy: .public)")
            } else {
                logger.error("Install command \(name, privacy: .public) failed with status \(result.status, privacy: .public): \(detail, privacy: .public)")
            }
            throw UpdateError.installCommand(name, result.status)
        }
    }
}

private final class BoundedErrorBuffer: Sendable {
    private let limit: Int
    private let state = Mutex<(data: Data, truncated: Bool)>((Data(), false))

    init(limit: Int) {
        self.limit = limit
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        state.withLock { current in
            let remaining = limit - current.data.count
            if remaining <= 0 {
                current.truncated = true
                return
            }
            if chunk.count > remaining {
                current.data.append(chunk.prefix(remaining))
                current.truncated = true
            } else {
                current.data.append(chunk)
            }
        }
    }

    func formattedOutput() -> String {
        let snapshot = state.withLock { $0 }
        let text = String(decoding: snapshot.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        return snapshot.truncated ? "\(text) [truncated]" : text
    }
}

private final class ContinuationGate: Sendable {
    private let resumed = Mutex(false)

    func claim() -> Bool {
        resumed.withLock { current in
            guard !current else { return false }
            current = true
            return true
        }
    }
}

private final class ProcessCancellationState: @unchecked Sendable {
    private let process: Process
    private let state = Mutex<(finished: Bool, cancelled: Bool)>((false, false))

    init(process: Process) {
        self.process = process
    }

    func cancelIfRunning() {
        let shouldTerminate = state.withLock { current -> Bool in
            current.cancelled = true
            return !current.finished
        }
        if shouldTerminate, process.isRunning {
            process.terminate()
        }
    }

    func markFinished() -> Bool {
        state.withLock { current in
            current.finished = true
            return current.cancelled
        }
    }
}

public struct PreparedUpdate: Codable, Sendable {
    public let directory: URL
    public let destination: URL
    public let commit: String
    let previousCommit: String
    let previousIdentity: String
    var preparationLease: UpdateLease? = nil

    enum CodingKeys: String, CodingKey {
        case directory, destination, commit, previousCommit, previousIdentity
    }

    var replacement: URL { directory.appendingPathComponent("Motionpaper.app", isDirectory: true) }
    public var helper: URL { directory.appendingPathComponent("MotionpaperUpdater") }
    public var ready: URL { directory.appendingPathComponent("ready") }
    public var authorization: URL { directory.appendingPathComponent("install") }
    private var confirmation: URL { directory.appendingPathComponent("launched.json") }
    var completed: URL { directory.appendingPathComponent("completed") }

    // Preparation and the helper overlap their shared leases; cleanup requires
    // an exclusive lease, so the transaction stays protected during handoff.
    public func acquireLease() throws -> UpdateLease {
        try UpdateInstaller.acquireLease(directory: directory, shared: true)
    }

    public func acquireInstallerLease() throws -> UpdateLease {
        let path = destination.resolvingSymlinksInPath().path
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        // This file must outlive each transaction. Unlinking it could let another
        // installer lock a new inode while the current installer still owns the old one.
        return try UpdateInstaller.acquireLease(directory: destination.deletingLastPathComponent(),
                                                 lockFile: ".motionpaper-install-\(digest).lock")
    }

    public static func load(from directory: URL) throws -> Self {
        let data = try Data(contentsOf: directory.appendingPathComponent("update.json"))
        let update = try JSONDecoder().decode(Self.self, from: data)
        try validateLocation(recordedDirectory: update.directory, destination: update.destination, directory: directory)
        return update
    }

    private static func validateLocation(recordedDirectory: URL, destination: URL, directory: URL) throws {
        guard recordedDirectory == directory,
              directory.lastPathComponent.hasPrefix(".motionpaper-update-"),
              directory.deletingLastPathComponent() == destination.deletingLastPathComponent(),
              directory.resolvingSymlinksInPath() == directory,
              destination.resolvingSymlinksInPath() == destination else {
            throw UpdateError.invalidApplication
        }
    }

    public func startInstaller(parentPID: Int32) async throws {
        defer { try? preparationLease?.close() }
        let process = Process()
        process.executableURL = helper
        process.arguments = [directory.path, String(parentPID)]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        var handedOff = false
        defer {
            if !handedOff, process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard process.isRunning else { throw UpdateError.installerUnavailable }
            if FileManager.default.fileExists(atPath: ready.path) {
                try Task.checkCancellation()
                // This is the commit point: cancellation can no longer abort installation.
                try Data(commit.utf8).write(to: authorization, options: .atomic)
                handedOff = true
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw UpdateError.installerUnavailable
    }

    public static func confirmLaunch(arguments: [String], application: URL, commit: String, pid: Int32) throws {
        guard let index = arguments.firstIndex(of: "--complete-update") else { return }
        guard index + 2 < arguments.count, arguments[index + 2] == commit else {
            throw UpdateError.invalidApplication
        }
        // Launch confirmation has its own small protocol. The new app must not
        // decode installer-only state written by the app that initiated the update.
        let directory = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        let data = try Data(contentsOf: directory.appendingPathComponent("update.json"))
        let update = try JSONDecoder().decode(LaunchPlan.self, from: data)
        try validateLocation(recordedDirectory: update.directory, destination: update.destination, directory: directory)
        guard update.destination == application.resolvingSymlinksInPath(),
              commit == update.commit || commit == update.previousCommit else {
            throw UpdateError.invalidApplication
        }
        let receipt = LaunchReceipt(commit: commit, pid: pid)
        try JSONEncoder().encode(receipt).write(to: directory.appendingPathComponent("launched.json"), options: .atomic)
    }

    public func waitForLaunch(pid: Int32, commit: String) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            guard kill(pid, 0) == 0 else { throw UpdateError.launchFailed }
            if let data = try? Data(contentsOf: confirmation),
               let receipt = try? JSONDecoder().decode(LaunchReceipt.self, from: data),
               receipt.commit == commit, receipt.pid == pid { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw UpdateError.launchFailed
    }

    // A same-volume atomic exchange always leaves a complete app at the installed path.
    public func install(relaunch: @Sendable (URL, String) async throws -> Void) async throws {
        var preserveBackup = false
        defer { if !preserveBackup { discard() } }
        try UpdateInstaller.validateDestination(destination)
        guard try UpdateInstaller.applicationIdentity(destination) == previousIdentity else {
            throw UpdateError.installationChanged
        }
        try await UpdateInstaller.validateApplication(replacement, commit: commit)
        let replacementIdentity = try UpdateInstaller.applicationIdentity(replacement)
        try exchange()
        do {
            try await relaunch(destination, commit)
            try? Data().write(to: completed, options: .atomic)
        } catch {
            do {
                // A different install or manual replacement must not be overwritten by rollback.
                guard try UpdateInstaller.applicationIdentity(destination) == replacementIdentity else {
                    throw UpdateError.installationChanged
                }
                try exchange()
            }
            catch {
                preserveBackup = true
                throw UpdateError.rollbackFailed(replacement.path)
            }
            try? await relaunch(destination, previousCommit)
            throw error
        }
    }

    private func exchange() throws {
        guard renameatx_np(AT_FDCWD, replacement.path, AT_FDCWD, destination.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    public func discard() {
        try? FileManager.default.removeItem(at: directory)
        try? preparationLease?.close()
    }
}

private struct LaunchPlan: Decodable {
    let directory: URL
    let destination: URL
    let commit: String
    let previousCommit: String
}

private struct LaunchReceipt: Codable {
    let commit: String
    let pid: Int32
}
