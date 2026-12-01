// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Katchik",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Katchik"),
        .testTarget(name: "KatchikTests", dependencies: ["Katchik"])
    ]
)
