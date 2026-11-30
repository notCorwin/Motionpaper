import CryptoKit
import Foundation

enum UpdateLocalization {
    static func string(_ key: String, zhHans: String, en: String) -> String {
        let sentinel = "\u{0000}\(key)\u{0000}"
        let resolved = Bundle.main.localizedString(forKey: key, value: sentinel, table: nil)
        if resolved != sentinel { return resolved }
        let prefersChinese = Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? false
        return prefersChinese ? zhHans : en
    }
}

public struct UpdateManifest: Equatable, Sendable {
    public let commit: String
    public let publishedAt: Date
    public let downloadURL: URL
    public let sha256: String
    public let size: Int64
    public let version: ReleaseVersion?

    public var shortCommit: String { String(commit.prefix(12)) }

    public init(commit: String, publishedAt: Date, downloadURL: URL, sha256: String, size: Int64,
                version: ReleaseVersion? = nil) {
        self.commit = commit
        self.publishedAt = publishedAt
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.size = size
        self.version = version
    }
}

/// Static release assets provide update metadata without querying the GitHub API.
struct UpdateFeed: Sendable {
    let autobuild: UpdateManifest?
    let stable: UpdateManifest?

    static func parsePublicKey(_ base64: String) throws -> Curve25519.Signing.PublicKey {
        let trimmed = base64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = Data(base64Encoded: trimmed), raw.count == 32 else {
            throw UpdateError.invalidSignature
        }
        do {
            return try Curve25519.Signing.PublicKey(rawRepresentation: raw)
        } catch {
            throw UpdateError.invalidSignature
        }
    }

    init(data: Data, url: URL, publicKey: Curve25519.Signing.PublicKey? = nil) throws {
        guard data.count <= 16_384,
              let repository = Self.repository(in: url) else { throw UpdateError.invalidManifest }
        let document: Document
        do {
            document = try JSONDecoder().decode(Document.self, from: data)
            autobuild = try document.autobuild?.manifest(channel: .autobuild, repository: repository)
            stable = try document.stable?.manifest(channel: .stable, repository: repository)
            guard autobuild != nil || stable != nil else { throw UpdateError.invalidManifest }
        } catch {
            throw UpdateError.invalidManifest
        }

        let signatureData: Data?
        if let encodedSignature = document.signature {
            guard let decoded = Data(base64Encoded: encodedSignature), decoded.count == 64 else {
                throw UpdateError.invalidSignature
            }
            signatureData = decoded
        } else {
            signatureData = nil
        }

        if let publicKey {
            guard let signatureData else { throw UpdateError.invalidSignature }
            let payload = Self.canonicalSigningPayload(autobuild: document.autobuild, stable: document.stable)
            guard publicKey.isValidSignature(signatureData, for: payload) else {
                throw UpdateError.invalidSignature
            }
        }
    }

    static func canonicalSigningPayload(autobuild: Entry?, stable: Entry?) -> Data {
        var lines = ["motionpaper-update-feed-v1"]
        if let entry = autobuild {
            lines.append(entry.canonicalLine(channel: "autobuild"))
        }
        if let entry = stable {
            lines.append(entry.canonicalLine(channel: "stable"))
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private struct Document: Decodable {
        let autobuild: Entry?
        let stable: Entry?
        let signature: String?
    }

    struct Entry: Decodable {
        let commit: String
        let publishedAt: String
        let downloadURL: URL
        let sha256: String
        let size: Int64
        let version: String?

        func canonicalLine(channel: String) -> String {
            [
                channel,
                commit,
                version ?? "",
                publishedAt,
                downloadURL.absoluteString,
                sha256,
                String(size),
            ].joined(separator: "|")
        }

        func manifest(channel: UpdateChannel, repository: String) throws -> UpdateManifest {
            guard isHex(commit, count: 40), isHex(sha256, count: 64), size > 0,
                  let date = decodeISO8601(publishedAt) else { throw UpdateError.invalidManifest }
            let releaseVersion: ReleaseVersion?
            let tag: String
            let name: String
            switch channel {
            case .autobuild:
                guard version == nil else { throw UpdateError.invalidManifest }
                releaseVersion = nil
                tag = "Autobuild"
                name = "Motionpaper-\(commit.prefix(12)).dmg"
            case .stable:
                guard let version, let parsed = ReleaseVersion(version) else { throw UpdateError.invalidManifest }
                releaseVersion = parsed
                tag = "v\(parsed)"
                name = "Motionpaper-\(tag).dmg"
            }
            guard downloadURL.absoluteString == "https://github.com/\(repository)/releases/download/\(tag)/\(name)" else {
                throw UpdateError.invalidManifest
            }
            return UpdateManifest(commit: commit, publishedAt: date, downloadURL: downloadURL,
                                  sha256: sha256, size: size, version: releaseVersion)
        }
    }

    static func url(for channel: UpdateChannel, source: URL) throws -> URL {
        guard let repository = repository(in: source) else { throw UpdateError.invalidManifest }
        return url(for: channel, repository: repository)
    }

    private static func url(for channel: UpdateChannel, repository: String) -> URL {
        let path = channel == .autobuild ? "download/Autobuild" : "latest/download"
        return URL(string: "https://github.com/\(repository)/releases/\(path)/update.json")!
    }

    private static func repository(in url: URL) -> String? {
        let components = url.pathComponents
        guard components.count == 7,
              [components[1], components[2]].allSatisfy({ value in
                  !value.isEmpty && value != "." && value != ".." && value.utf8.allSatisfy {
                      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                          || $0 == 45 || $0 == 46 || $0 == 95
                  }
              }) else { return nil }
        let repository = "\(components[1])/\(components[2])"
        guard url.absoluteString == Self.url(for: .autobuild, repository: repository).absoluteString
                || url.absoluteString == Self.url(for: .stable, repository: repository).absoluteString else { return nil }
        return repository
    }
}

private func isHex(_ value: String, count: Int) -> Bool {
    value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

private func decodeISO8601(_ value: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: value) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: value)
}

public enum UpdateError: LocalizedError {
    case invalidManifest
    case invalidSignature
    case httpStatus(Int)
    case checksumMismatch
    case installLocation
    case invalidApplication
    case installCommand(String, Int32)
    case installerUnavailable
    case applicationStillRunning
    case installationChanged
    case rollbackFailed(String)
    case unsupportedVolume
    case launchFailed
    case installationInProgress

    public var errorDescription: String? {
        switch self {
        case .invalidManifest:
            return UpdateLocalization.string(
                "update.error.invalidManifest",
                zhHans: "更新信息无效，请稍后重试。",
                en: "Update metadata is invalid. Please try again later."
            )
        case .invalidSignature:
            return UpdateLocalization.string(
                "update.error.invalidSignature",
                zhHans: "更新元数据签名校验失败，已中止更新。",
                en: "Update metadata signature verification failed. Update aborted."
            )
        case .httpStatus(404):
            return UpdateLocalization.string(
                "update.error.notFound",
                zhHans: "暂时没有可用的 Release，请稍后重试。",
                en: "No release is currently available. Please try again later."
            )
        case .httpStatus(let code):
            let format = UpdateLocalization.string(
                "update.error.httpStatus",
                zhHans: "更新服务器返回错误（HTTP %d），请稍后重试。",
                en: "Update server returned an error (HTTP %d). Please try again later."
            )
            return String(format: format, code)
        case .checksumMismatch:
            return UpdateLocalization.string(
                "update.error.checksumMismatch",
                zhHans: "安装镜像校验失败，请重新下载。",
                en: "Disk image checksum verification failed. Please download again."
            )
        case .installLocation:
            return UpdateLocalization.string(
                "update.error.installLocation",
                zhHans: "当前运行位置无法自动更新。请将 Motionpaper 移至可写的 Applications 文件夹后重新打开。",
                en: "Motionpaper cannot auto-update from this location. Move it to a writable Applications folder and reopen."
            )
        case .invalidApplication:
            return UpdateLocalization.string(
                "update.error.invalidApplication",
                zhHans: "镜像中的应用无效或与更新版本不一致，原应用未被替换。",
                en: "The app in the image is invalid or does not match the expected update. The current app was not replaced."
            )
        case .installCommand(let command, let status):
            let format = UpdateLocalization.string(
                "update.error.installCommand",
                zhHans: "准备更新失败（%@：%d），请重试。",
                en: "Failed to prepare update (%@: %d). Please try again."
            )
            return String(format: format, command, status)
        case .installerUnavailable:
            return UpdateLocalization.string(
                "update.error.installerUnavailable",
                zhHans: "无法启动更新安装器，原应用未被替换，请重试。",
                en: "Could not start the update installer. The current app was not replaced. Please try again."
            )
        case .applicationStillRunning:
            return UpdateLocalization.string(
                "update.error.applicationStillRunning",
                zhHans: "Motionpaper 未能及时退出，更新已取消，请重试。",
                en: "Motionpaper did not quit in time. The update was cancelled. Please try again."
            )
        case .installationChanged:
            return UpdateLocalization.string(
                "update.error.installationChanged",
                zhHans: "已安装的应用在更新期间发生变化，更新已取消，请重新检查更新。",
                en: "The installed app changed during the update. The update was cancelled; please check again."
            )
        case .rollbackFailed(let path):
            let format = UpdateLocalization.string(
                "update.error.rollbackFailed",
                zhHans: "无法恢复旧版本。旧应用保留在 %@，请将其移回原安装位置。",
                en: "Could not restore the previous version. The old app remains at %@; move it back manually."
            )
            return String(format: format, path)
        case .unsupportedVolume:
            return UpdateLocalization.string(
                "update.error.unsupportedVolume",
                zhHans: "当前磁盘不支持安全替换应用，请将 Motionpaper 移至本机的 Applications 文件夹后重试。",
                en: "This volume does not support atomic app replacement. Move Motionpaper to your local Applications folder and retry."
            )
        case .launchFailed:
            return UpdateLocalization.string(
                "update.error.launchFailed",
                zhHans: "新版本未能完成启动，已尝试恢复并重新打开旧版本。",
                en: "The new version failed to finish launching. Attempted to restore and reopen the previous version."
            )
        case .installationInProgress:
            return UpdateLocalization.string(
                "update.error.installationInProgress",
                zhHans: "Motionpaper 正在安装更新，请稍后重新打开。",
                en: "Motionpaper is currently installing an update. Please reopen shortly."
            )
        }
    }
}
