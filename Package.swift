// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "MetriOwl",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
    ],
    products: [
        .library(name: "MetriOwl", targets: ["MetriOwl"]),
        .library(name: "MetriOwlSupport", targets: ["MetriOwlSupport"]),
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
        .testTarget(
            name: "MetriOwlTests",
            dependencies: ["MetriOwl"]
        ),
        .testTarget(
            name: "MetriOwlSupportTests",
            dependencies: ["MetriOwlSupport", "MetriOwl"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
