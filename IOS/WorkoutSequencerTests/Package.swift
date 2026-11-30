// swift-tools-version: 6.0

import PackageDescription

// Tests of the app's WorkoutSequencer.swift (a symlink to it), apart from the
// app package so they run on Linux: `swift test` in this folder.
let package = Package(
    name: "WorkoutSequencerTests",
    targets: [
        .target(name: "WorkoutSequencer", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "WorkoutSequencerTests", dependencies: ["WorkoutSequencer"]),
    ]
)
