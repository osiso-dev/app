// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "osiso",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "osiso",
            path: "Sources/osiso",
            resources: [.process("Resources")]
        ),
    ]
)
