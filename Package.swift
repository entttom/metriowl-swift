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
    ],
    targets: [
        .target(
            name: "MetriOwl",
            resources: [
                .copy("PrivacyInfo.xcprivacy")
            ]),
        .testTarget(
            name: "MetriOwlTests",
            dependencies: ["MetriOwl"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
