// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "BarZen",
    platforms: [.macOS("15.0")],
    products: [.library(name: "BarModule", targets: ["BarModule"])],
    dependencies: [
        .package(url: "https://github.com/thezensuite/zen-kit.git", revision: "ecd4b0d5fe8db76eda55b4eb88c61ca8e301ee9b")
    ],
    targets: [
        .target(name: "Policy", path: "Sources/Core"),
        .target(
            name: "BarModule",
            dependencies: [
                "Policy",
                .product(name: "ZenModule", package: "zen-kit"),
                .product(name: "ZenCompatibility", package: "zen-kit"),
                .product(name: "ZenSystem", package: "zen-kit"),
                .product(name: "ZenUI", package: "zen-kit")
            ],
            path: "Sources", exclude: ["Core", "Launcher"], sources: ["App", "Features", "Platform"]
        ),
        .executableTarget(
            name: "BarZen",
            dependencies: ["BarModule", .product(name: "ZenModule", package: "zen-kit")],
            path: "Sources/Launcher",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "PolicyTests", dependencies: ["Policy"], path: "Tests/CoreTests"),
        .testTarget(name: "SettingsTests", dependencies: [
            "BarModule", "Policy",
            .product(name: "ZenCompatibility", package: "zen-kit"),
            .product(name: "ZenModule", package: "zen-kit"),
            .product(name: "ZenSnapshots", package: "zen-kit"),
            .product(name: "ZenSystem", package: "zen-kit"),
            .product(name: "ZenUI", package: "zen-kit")
        ])
    ]
)
