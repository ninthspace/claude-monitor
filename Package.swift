// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ClaudeMonitor",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MonitorCore", path: "Sources/MonitorCore"),
        .executableTarget(
            name: "claude-monitor",
            dependencies: ["MonitorCore"],
            path: "Sources/claude-monitor"
        ),
        .testTarget(
            name: "MonitorCoreTests",
            dependencies: ["MonitorCore", "claude-monitor"],
            path: "Tests/MonitorCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
