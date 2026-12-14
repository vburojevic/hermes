// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HermesKit",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
    ],
    products: [
        .library(name: "HermesKit", targets: ["HermesKit"]),
        // Push notifications: what the app shares with its extensions (crypto, notices, Live Activities).
        .library(name: "HermesPush", targets: ["HermesPush"]),
        .library(name: "HermesMarkdown", targets: ["HermesMarkdown"]),
        // Formulas drawn natively, offline (docs/chat.md §3a); only the app links it.
        .library(name: "HermesMath", targets: ["HermesMath"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown.git", from: "0.9.0"),
        // TeX typesetting in Swift with its own math fonts, MIT licensed.
        .package(url: "https://github.com/mgriebling/SwiftMath.git", from: "1.8.0"),
    ],
    targets: [
        .target(
            name: "HermesKit",
            dependencies: ["HermesPush", "HermesMarkdown"],
            // The widget contract: schemas, catalogue, semantic rules and examples (docs/widgets.md).
            resources: [.copy("Widgets/Spec")],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),
        .target(
            name: "HermesPush",
            resources: [.process("Resources")],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),
        .target(
            name: "HermesMarkdown",
            dependencies: [.product(name: "Markdown", package: "swift-markdown")],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),
        .target(
            name: "HermesMath",
            dependencies: [.product(name: "SwiftMath", package: "SwiftMath")],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),
        .testTarget(
            name: "HermesKitTests",
            dependencies: ["HermesKit", "HermesPush", "HermesMarkdown"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "HermesMarkdownTests",
            dependencies: ["HermesMarkdown"]
        ),
        .testTarget(
            name: "HermesMathTests",
            dependencies: ["HermesMath"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
