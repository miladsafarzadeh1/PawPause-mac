// swift-tools-version:5.9
// Lets the detection engine be tested with `swift test`, on a Mac or in CI.
// The app itself is built from PawPause.xcodeproj.
import PackageDescription

let package = Package(
    name: "PawPauseCore",
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "PawPauseCore",
            path: "PawPause",
            exclude: [
                "Assets.xcassets",
                "EventTapManager.swift",
                "GuardController.swift",
                "OnboardingView.swift",
                "PawPauseApp.swift",
                "SettingsView.swift",
            ],
            sources: ["CatDetector.swift"]
        ),
        .testTarget(
            name: "PawPauseCoreTests",
            dependencies: ["PawPauseCore"],
            path: "Tests/PawPauseCoreTests"
        ),
    ]
)
