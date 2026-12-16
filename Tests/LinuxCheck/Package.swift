// swift-tools-version:6.0
// Compiles the app's Foundation-only core on Linux and runs live checks against the exchanges.
import PackageDescription
let package = Package(
    name: "LinuxCheck",
    targets: [.executableTarget(name: "LinuxCheck", path: "Sources/LinuxCheck",
                                swiftSettings: [.swiftLanguageMode(.v5)])]
)
