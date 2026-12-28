// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "swift-multiplatform-udp",
    platforms: [.iOS(.v17), .tvOS(.v17), .macOS(.v14)],
    products: [.library(name: "SwiftMultiplatformUdp", targets: ["SwiftMultiplatformUdp"])],
    targets: [
        // The POSIX socket calls on every platform: no Foundation, no other library.
        .target(name: "SwiftMultiplatformUdp"),
        // A command to try it from a terminal or adb shell.
        .executableTarget(name: "udp-ask", dependencies: ["SwiftMultiplatformUdp"]),
        .testTarget(name: "SwiftMultiplatformUdpTests", dependencies: ["SwiftMultiplatformUdp"]),
    ],
    swiftLanguageModes: [.v5]
)
