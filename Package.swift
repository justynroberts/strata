// swift-tools-version:5.10
// MIT License - Copyright (c) fintonlabs.com
import PackageDescription

// No SwiftPM resources on purpose: they generate a Bundle.module accessor with this
// machine's .build path baked in, which crashes on every other Mac. scripts/bundle.sh
// copies anything the app needs into Contents/Resources.
let package = Package(
    name: "Strata",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "StrataCore"),
        .executableTarget(name: "Strata", dependencies: ["StrataCore"]),
        .testTarget(name: "StrataCoreTests", dependencies: ["StrataCore"]),
    ]
)
