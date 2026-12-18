// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "MetriOwl",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
        .watchOS(.v26),
    ],
    products: [
        .library(name: "MetriOwl", targets: ["MetriOwl"]),
        .library(name: "MetriOwlSupport", targets: ["MetriOwlSupport"]),
        .library(name: "MetriOwlSupportUI", targets: ["MetriOwlSupportUI"]),
    ],
    targets: [
        .target(
            name: "MetriOwl",
            resources: [
                .copy("PrivacyInfo.xcprivacy")
            ]),
        .target(
            name: "MetriOwlSupport",
            dependencies: ["MetriOwl"]),
        .target(
            name: "MetriOwlSupportUI",
            dependencies: ["MetriOwl", "MetriOwlSupport"],
            resources: [.process("Resources")]),
        .testTarget(
            name: "MetriOwlTests",
            dependencies: ["MetriOwl"]
        ),
        .testTarget(
            name: "MetriOwlSupportUITests",
            dependencies: ["MetriOwlSupportUI"]
        ),
        .testTarget(
            name: "MetriOwlSupportTests",
            dependencies: ["MetriOwlSupport", "MetriOwl"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
