// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChatboxCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ChatboxCore", targets: ["ChatboxCore"]),
        .executable(name: "chatbox-smoke", targets: ["ChatboxSmoke"]),
    ],
    targets: [
        .target(name: "ChatboxCore"),
        .executableTarget(name: "ChatboxSmoke", dependencies: ["ChatboxCore"]),
    ]
)
