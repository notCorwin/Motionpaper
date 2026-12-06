import Darwin
import Foundation
import PlaybackCore

// Preserve Swift's async class-method calling convention, including swiftself.
// Never instantiate this shim: use the framework's actual class metadata.
@MainActor
private class NativeAssertionFactory {
    @_weakLinked
    @_silgen_name("$s9Wallpaper0A25PresentationModeAssertionC08takeIdleD0ACXDyYaKFZ")
    final class func takeIdleAssertion() async throws -> AnyObject
}

enum WallpaperLocalization {
    static func string(_ key: String, zhHans: String, en: String) -> String {
        let sentinel = "\u{0000}\(key)\u{0000}"
        let resolved = Bundle.main.localizedString(forKey: key, value: sentinel, table: nil)
        if resolved != sentinel { return resolved }
        let prefersChinese = Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? false
        return prefersChinese ? zhHans : en
    }
}

enum NativeWallpaperError: NonRetryablePlaybackError, Equatable, CustomStringConvertible {
    case missingFramework
    case missingSymbols([String])

    var description: String {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        switch self {
        case .missingFramework:
            let format = WallpaperLocalization.string(
                "wallpaper.error.missingFramework",
                zhHans: "当前系统未提供可用的壁纸框架（%@）。",
                en: "Wallpaper framework is unavailable on this macOS version (%@)."
            )
            return String(format: format, osVersion)
        case .missingSymbols(let symbols):
            let format = WallpaperLocalization.string(
                "wallpaper.error.missingSymbols",
                zhHans: "当前系统的壁纸播放接口不兼容（%@），缺少：%@。",
                en: "Wallpaper playback interface is incompatible with this macOS version (%@); missing: %@."
            )
            return String(format: format, osVersion, symbols.joined(separator: ", "))
        }
    }
}

public struct WallpaperInterfaceStatus: Equatable, Sendable {
    public static let defaultFrameworkPath = "/System/Library/PrivateFrameworks/Wallpaper.framework/Versions/A/Wallpaper"
    public static let defaultRequiredSymbols = [
        "$s9Wallpaper0A25PresentationModeAssertionCN",
        "$s9Wallpaper0A25PresentationModeAssertionC08takeIdleD0ACXDyYaKFZ",
        "$s9Wallpaper0A25PresentationModeAssertionC08takeIdleD0ACXDyYaKFZTu",
    ]

    public let frameworkPath: String
    public let frameworkLoaded: Bool
    public let requiredSymbols: [String]
    public let missingSymbols: [String]
    public let errorDescription: String?

    public init(
        frameworkPath: String = WallpaperInterfaceStatus.defaultFrameworkPath,
        frameworkLoaded: Bool,
        requiredSymbols: [String] = WallpaperInterfaceStatus.defaultRequiredSymbols,
        missingSymbols: [String],
        errorDescription: String? = nil
    ) {
        self.frameworkPath = frameworkPath
        self.frameworkLoaded = frameworkLoaded
        self.requiredSymbols = requiredSymbols
        self.missingSymbols = missingSymbols
        self.errorDescription = errorDescription
    }

    public var resolvedSymbolCount: Int {
        max(0, requiredSymbols.count - missingSymbols.count)
    }

    public var isCompatible: Bool {
        frameworkLoaded && missingSymbols.isEmpty
    }
}

enum WallpaperInterface {
    static let path = WallpaperInterfaceStatus.defaultFrameworkPath
    static let metadataSymbol = "$s9Wallpaper0A25PresentationModeAssertionCN"
    static let methodSymbol = "$s9Wallpaper0A25PresentationModeAssertionC08takeIdleD0ACXDyYaKFZ"
    static let requiredSymbols = WallpaperInterfaceStatus.defaultRequiredSymbols

    static func resolveMetadata(in library: UnsafeMutableRawPointer?,
                                findSymbol: (UnsafeMutableRawPointer, String) -> UnsafeMutableRawPointer? = { dlsym($0, $1) }) throws -> UnsafeMutableRawPointer {
        guard let library else { throw NativeWallpaperError.missingFramework }
        let addresses = requiredSymbols.map { findSymbol(library, $0) }
        let missing = zip(requiredSymbols, addresses).compactMap { $1 == nil ? $0 : nil }
        guard missing.isEmpty, let metadata = addresses[0] else {
            throw NativeWallpaperError.missingSymbols(missing)
        }
        return metadata
    }

    static func inspect(in library: UnsafeMutableRawPointer?,
                        findSymbol: (UnsafeMutableRawPointer, String) -> UnsafeMutableRawPointer? = { dlsym($0, $1) }) -> WallpaperInterfaceStatus {
        do {
            _ = try resolveMetadata(in: library, findSymbol: findSymbol)
            return WallpaperInterfaceStatus(frameworkLoaded: true, missingSymbols: [])
        } catch let error as NativeWallpaperError {
            switch error {
            case .missingFramework:
                return WallpaperInterfaceStatus(
                    frameworkLoaded: false,
                    missingSymbols: requiredSymbols,
                    errorDescription: error.description
                )
            case .missingSymbols(let missing):
                return WallpaperInterfaceStatus(
                    frameworkLoaded: true,
                    missingSymbols: missing,
                    errorDescription: error.description
                )
            }
        } catch {
            return WallpaperInterfaceStatus(
                frameworkLoaded: false,
                missingSymbols: requiredSymbols,
                errorDescription: String(describing: error)
            )
        }
    }
}

@MainActor
public final class NativeWallpaperSession: PlaybackSession {
    // The private object's superclass and reference-counting implementation
    // belong to the framework, so retain it through universal object ownership.
    private var assertion: AnyObject?

    private init(assertion: AnyObject) {
        self.assertion = assertion
    }

    // Loaded-image capabilities are immutable for this process, so cache both
    // success and failure. Keep the framework loaded until the process exits.
    private static let nativeClass: Result<NativeAssertionFactory.Type, any Error> = Result {
        // Inspect only the image dyld weak-linked at launch. Loading it for the
        // first time here would leave the already-bound weak imports null.
        let library = dlopen(WallpaperInterface.path, RTLD_LAZY | RTLD_LOCAL | RTLD_NOLOAD)
        let metadata = try WallpaperInterface.resolveMetadata(in: library)
        return unsafeBitCast(metadata, to: NativeAssertionFactory.Type.self)
    }

    /// Inspect interface availability without acquiring a playback assertion.
    public static func interfaceStatus() -> WallpaperInterfaceStatus {
        switch nativeClass {
        case .success:
            return WallpaperInterfaceStatus(frameworkLoaded: true, missingSymbols: [])
        case .failure(let error):
            if let wallpaperError = error as? NativeWallpaperError {
                switch wallpaperError {
                case .missingFramework:
                    return WallpaperInterfaceStatus(
                        frameworkLoaded: false,
                        missingSymbols: WallpaperInterface.requiredSymbols,
                        errorDescription: wallpaperError.description
                    )
                case .missingSymbols(let missing):
                    return WallpaperInterfaceStatus(
                        frameworkLoaded: true,
                        missingSymbols: missing,
                        errorDescription: wallpaperError.description
                    )
                }
            }
            return WallpaperInterfaceStatus(
                frameworkLoaded: false,
                missingSymbols: WallpaperInterface.requiredSymbols,
                errorDescription: String(describing: error)
            )
        }
    }

    /// Check interface availability without acquiring a playback assertion.
    public static func checkCompatibility() throws {
        _ = try nativeClass.get()
    }

    public static func acquire() async throws -> NativeWallpaperSession {
        let assertion = try await nativeClass.get().takeIdleAssertion()
        return NativeWallpaperSession(assertion: assertion)
    }

    public func release() {
        assertion = nil
    }
}
