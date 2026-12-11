// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Keystat",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "KeystatAgent", targets: ["KeystatAgent"]),
        .executable(name: "keystat", targets: ["keystat"]),
        .executable(name: "keystat-dev", targets: ["keystat-dev"]),
        .executable(name: "keystat-sync", targets: ["keystat-sync"]),
        .executable(name: "KeystatWidgets", targets: ["KeystatWidgets"]),
    ],
    targets: [
        // Pure logic: classification, burst rule, metrics, leaderboard payload and signing. No AppKit, no I/O, no network.
        .target(name: "KeystatCore"),
        // SQLite persistence of aggregates and settings.
        .target(name: "KeystatStore", dependencies: ["KeystatCore"], linkerSettings: [.linkedLibrary("sqlite3")]),
        // Adapters to macOS services the engine needs, kept out of the pure core.
        .target(name: "KeystatSystem", dependencies: ["KeystatCore"]),
        // SwiftUI dashboard and onboarding views.
        .target(name: "KeystatUI", dependencies: ["KeystatCore", "KeystatStore"]),
        // What the desktop widgets draw, apart from WidgetKit so the developer tool can render them.
        .target(name: "KeystatWidgetViews", dependencies: ["KeystatCore"]),
        // The widget extension's executable. `scripts/bundle.sh` wraps it into an .appex.
        .executableTarget(name: "KeystatWidgets", dependencies: ["KeystatCore", "KeystatWidgetViews"]),
        // The menu-bar agent that owns the event tap.
        .executableTarget(name: "KeystatAgent", dependencies: ["KeystatCore", "KeystatStore", "KeystatSystem", "KeystatUI"]),
        // The `keystat` command-line tool.
        .executableTarget(name: "keystat", dependencies: ["KeystatCore", "KeystatStore", "KeystatUI"]),
        // Leaderboard sync. The only target with network code; the others start it as a child process.
        .executableTarget(name: "keystat-sync", dependencies: ["KeystatCore", "KeystatStore"]),
        // Developer tool: simulated data and offscreen dashboard renders. Not shipped.
        .executableTarget(name: "keystat-dev", dependencies: ["KeystatCore", "KeystatStore", "KeystatSystem", "KeystatUI", "KeystatWidgetViews"]),
        .testTarget(name: "KeystatCoreTests", dependencies: ["KeystatCore"]),
        .testTarget(name: "KeystatStoreTests", dependencies: ["KeystatCore", "KeystatStore"]),
    ]
)
