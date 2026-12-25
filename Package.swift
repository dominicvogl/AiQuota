// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AiQuota",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "AiQuotaCore"),
        .executableTarget(name: "AiQuota", dependencies: ["AiQuotaCore"]),
        .testTarget(name: "AiQuotaCoreTests", dependencies: ["AiQuotaCore"]),
    ]
)
