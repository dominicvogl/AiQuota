// swift-tools-version:5.9
import PackageDescription

// Data races are reported at compile time (they are errors in the Swift 6 language mode).
let strict: [SwiftSetting] = [.enableExperimentalFeature("StrictConcurrency")]

let package = Package(
    name: "AiQuota",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "AiQuotaCore", swiftSettings: strict),
        .executableTarget(name: "AiQuota", dependencies: ["AiQuotaCore"], swiftSettings: strict),
        .testTarget(name: "AiQuotaCoreTests", dependencies: ["AiQuotaCore"], swiftSettings: strict),
    ]
)
