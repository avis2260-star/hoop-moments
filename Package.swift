// swift-tools-version:5.9
//
// Stage 1 — capture-trigger logic for a fixed basketball camera.
//
//  Trigger             trigger/Core        pure Swift + Foundation (builds on iOS, macOS, Linux, Windows)
//  TriggerApple        trigger/Apple       AVFoundation / CoreVideo / CoreML / Vision adapters (Apple only)
//  ReplayValidatorKit  tools/replay_validator/Kit   replay, comparison report, synthetic clip, frame sources
//  replay-validator    tools/replay_validator/CLI   command-line front end
//
// Stage 2 — camera + capture.
//
//  Capture             capture/            pure Swift: MomentSource, CaptureManager, StorageService,
//                                          frame ring buffer, best-frame selection, pacing (testable anywhere)
//  Camera              camera/             AVFoundation: CameraController, FrameExtractor, photo/buffered
//                                          stills, game recording, AutoCaptureSession (iOS only)
//
// No UIKit / SwiftUI anywhere in this package.

import PackageDescription

let package = Package(
    name: "HoopAutoCapture",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "Trigger", targets: ["Trigger"]),
        .library(name: "TriggerApple", targets: ["TriggerApple"]),
        .library(name: "ReplayValidatorKit", targets: ["ReplayValidatorKit"]),
        .library(name: "Capture", targets: ["Capture"]),
        .library(name: "Camera", targets: ["Camera"]),
        .executable(name: "replay-validator", targets: ["ReplayValidatorCLI"]),
    ],
    targets: [
        .target(name: "Trigger", path: "trigger/Core"),
        .target(name: "TriggerApple", dependencies: ["Trigger"], path: "trigger/Apple"),
        .target(name: "ReplayValidatorKit", dependencies: ["Trigger"], path: "tools/replay_validator/Kit"),
        .target(name: "Capture", dependencies: ["Trigger"], path: "capture"),
        .target(name: "Camera", dependencies: ["Capture", "Trigger", "TriggerApple"], path: "camera"),
        .executableTarget(
            name: "ReplayValidatorCLI",
            dependencies: ["ReplayValidatorKit", "Trigger"],
            path: "tools/replay_validator/CLI"
        ),
        .testTarget(name: "TriggerTests", dependencies: ["Trigger"], path: "tests/TriggerTests"),
        .testTarget(name: "CaptureTests", dependencies: ["Capture", "Trigger"], path: "tests/CaptureTests"),
        .testTarget(
            name: "ReplayValidatorTests",
            dependencies: ["ReplayValidatorKit", "Trigger"],
            path: "tests/ReplayValidatorTests"
        ),
    ]
)
