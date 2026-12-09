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
//  Moments             moments/            pure Swift: MomentSettings, PlayerMomentEngine (shirt colour,
//                                          jersey number, pose cues), PersonTracker, GameCurator, SetupGuide
//
// Stage 3 — app state and screens.
//
//  AppState            state/              pure Swift: SessionTelemetry, LoadController (heat/battery/time),
//                                          FramingAdvisor, GameFlow + AppError, SettingsStore
//  AppUI               ui/                 SwiftUI screens + view models (iOS only)
//  app/                                    the iOS app target (Xcode project from app/project.yml)
//
// No UIKit / SwiftUI outside ui/ (AppUI).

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
        .library(name: "Moments", targets: ["Moments"]),
        .library(name: "AppState", targets: ["AppState"]),
        .library(name: "AppUI", targets: ["AppUI"]),
        .executable(name: "replay-validator", targets: ["ReplayValidatorCLI"]),
    ],
    targets: [
        .target(name: "Trigger", path: "trigger/Core"),
        .target(name: "TriggerApple", dependencies: ["Trigger"], path: "trigger/Apple"),
        .target(name: "ReplayValidatorKit", dependencies: ["Trigger"], path: "tools/replay_validator/Kit"),
        .target(name: "Capture", dependencies: ["Trigger"], path: "capture"),
        .target(name: "Moments", dependencies: ["Capture", "Trigger"], path: "moments"),
        .target(name: "Camera", dependencies: ["Capture", "Moments", "Trigger", "TriggerApple"], path: "camera"),
        .target(name: "AppState", dependencies: ["Capture", "Moments", "Trigger"], path: "state"),
        .target(name: "AppUI", dependencies: ["AppState", "Camera", "Capture", "Moments", "Trigger", "TriggerApple"], path: "ui",
                resources: [.copy("Resources/trigger_defaults.json")]),
        .executableTarget(
            name: "ReplayValidatorCLI",
            dependencies: ["ReplayValidatorKit", "Trigger"],
            path: "tools/replay_validator/CLI"
        ),
        .testTarget(name: "TriggerTests", dependencies: ["Trigger"], path: "tests/TriggerTests"),
        .testTarget(name: "CaptureTests", dependencies: ["Capture", "Trigger"], path: "tests/CaptureTests"),
        .testTarget(name: "MomentsTests", dependencies: ["Moments", "Capture", "Trigger"], path: "tests/MomentsTests"),
        .testTarget(name: "StateTests", dependencies: ["AppState", "Capture", "Moments", "Trigger"], path: "tests/StateTests"),
        .testTarget(
            name: "ReplayValidatorTests",
            dependencies: ["ReplayValidatorKit", "Trigger"],
            path: "tests/ReplayValidatorTests"
        ),
    ]
)
