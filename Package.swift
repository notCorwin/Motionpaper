// swift-tools-version: 6.1
import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path

let package = Package(
    name: "Motionpaper",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Motionpaper", targets: ["Motionpaper"]),
    ],
    targets: [
        .target(name: "PlaybackCore"),
        .target(
            name: "WallpaperCore",
            dependencies: ["PlaybackCore"],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-weak_library", "-Xlinker", "\(root)/Support/Wallpaper.tbd"])]
        ),
        .executableTarget(
            name: "Motionpaper",
            dependencies: ["PlaybackCore", "WallpaperCore"]
        ),
        .testTarget(name: "PlaybackCoreTests", dependencies: ["PlaybackCore"]),
        .testTarget(name: "WallpaperCoreTests", dependencies: ["WallpaperCore"]),
        .testTarget(name: "MotionpaperTests", dependencies: ["Motionpaper"]),
    ]
)
