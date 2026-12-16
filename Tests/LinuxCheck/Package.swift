// swift-tools-version:6.0
// Compiles the app's Foundation-only core on Linux (and macOS CI) and runs live + unit checks.
import PackageDescription
let package = Package(
    name: "LinuxCheck",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "LinuxCheck", path: "Sources/LinuxCheck",
                                swiftSettings: [.swiftLanguageMode(.v5)])]
)
