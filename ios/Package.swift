// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChatboxPhone",
    platforms: [.iOS(.v17)],
    products: [.library(name: "Chatbox", targets: ["ChatboxPhone"])],
    dependencies: [.package(name: "ChatboxCore", path: "..")],
    targets: [
        .target(
            name: "ChatboxPhone",
            dependencies: [.product(name: "ChatboxCore", package: "ChatboxCore")],
            path: ".",
            exclude: ["Assets.xcassets", "DeviceInfo.plist", "Info.plist", "xtool.yml"]
        ),
    ]
)
