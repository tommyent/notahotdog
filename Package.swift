// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NotAHotDog",
    // The oldest macOS the code builds for; Info.plist's LSMinimumSystemVersion matches it. On 26.7.3 the app opens but
    // can't hide icons: MenuBarClientCore, which the hiding uses, is new in macOS 27 (m1, 2026-11-27).
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1")
    ],
    targets: [
        .target(
            name: "NAHDTrap",
            path: "Sources/NAHDTrap",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "NotAHotDog",
            dependencies: ["NAHDTrap", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources",
            exclude: ["NAHDTrap"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            // Sparkle.framework sits in the app's Contents/Frameworks (build.sh)
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        )
    ]
)
