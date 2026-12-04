// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MimoDaysKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v18)],
    products: [
        .library(name: "Core", targets: ["Core"]),
        .library(name: "DesignSystem", targets: ["DesignSystem"]),
        .library(name: "Persistence", targets: ["Persistence"]),
        .library(name: "AppFeature", targets: ["AppFeature"]),
        .library(name: "WidgetFeature", targets: ["WidgetFeature"]),
        .library(name: "ShareFeature", targets: ["ShareFeature"]),
        .library(name: "TestSupport", targets: ["TestSupport"]),
    ],
    dependencies: [
        .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", from: "1.19.7"),
    ],
    targets: [
        .target(name: "Core"),
        .target(name: "DesignSystem", resources: [.process("Resources")]),
        .target(name: "Persistence", dependencies: ["Core"]),
        .target(name: "AppFeature", dependencies: ["Core", "DesignSystem", "Persistence", "ShareFeature", "WidgetFeature"], resources: [.process("Resources")]),
        // P8.2: what the widget extension links - no archive, no SwiftData.
        .target(name: "WidgetFeature", dependencies: ["DesignSystem"], resources: [.process("Resources")]),
        // P3d: what the share extension links - reading shared files and the App Group inbox; no archive, no SwiftData.
        .target(name: "ShareFeature", dependencies: ["Core", "DesignSystem"], resources: [.process("Resources")]),
        .target(
            name: "TestSupport",
            dependencies: [
                "Core",
                "DesignSystem",
                "Persistence",
                .product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
            ],
            resources: [.copy("Fixtures")]
        ),
        // Unit tests, one target per module.
        .testTarget(name: "CoreTests", dependencies: ["Core", "TestSupport"]),
        .testTarget(name: "DesignSystemTests", dependencies: ["DesignSystem"]),
        .testTarget(name: "AppFeatureTests", dependencies: ["AppFeature", "ShareFeature", "TestSupport"]),
        .testTarget(name: "WidgetFeatureTests", dependencies: ["WidgetFeature"]),
        .testTarget(name: "ShareFeatureTests", dependencies: ["ShareFeature", "Core"]),
        // Integration tests: in-memory SwiftData + temporary file store.
        .testTarget(name: "IntegrationTests", dependencies: ["Core", "Persistence", "TestSupport"], resources: [.copy("Fixtures")]),
        // Screen snapshots: light/dark, iPhone regular/compact, iPad, AX3.
        .testTarget(name: "SnapshotTests", dependencies: ["AppFeature", "DesignSystem", "ShareFeature", "TestSupport", "WidgetFeature"]),
    ]
)
