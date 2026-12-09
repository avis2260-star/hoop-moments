import Capture
import Foundation
import XCTest
@testable import AppState
import Moments
import Trigger

final class GameFlowTests: XCTestCase {
    func testHappyPath() {
        var f = GameFlow()
        XCTAssertTrue(f.send(.start))
        XCTAssertTrue(f.send(.started))
        XCTAssertTrue(f.isCapturing)
        XCTAssertTrue(f.send(.setDimmed(true)))
        XCTAssertEqual(f.phase, .running(dimmed: true))
        XCTAssertTrue(f.send(.finish))
        XCTAssertTrue(f.send(.finishProgress("clip 1/3")))
        XCTAssertEqual(f.phase, .finishing(progress: "clip 1/3"))
        XCTAssertTrue(f.send(.finished(photos: 100, clips: 100)))
        XCTAssertEqual(f.phase, .results(photos: 100, clips: 100))
        XCTAssertTrue(f.send(.newGame))
        XCTAssertEqual(f.phase, .setup)
    }

    func testInvalidActionsAreIgnored() {
        var f = GameFlow()
        XCTAssertFalse(f.send(.finish), "cannot finish before starting")
        XCTAssertFalse(f.send(.started))
        XCTAssertEqual(f.phase, .setup)
    }

    func testPermissionErrorDuringStartReturnsToSetup() {
        var f = GameFlow()
        f.send(.start)
        f.send(.error(.permissionDenied))
        guard case let .failed(e) = f.phase else { return XCTFail("\(f.phase)") }
        XCTAssertEqual(e.recovery, .openSettings)
        XCTAssertTrue(e.stopsCapture)
        f.send(.dismissError)
        XCTAssertEqual(f.phase, .setup)
    }

    func testRecoverableErrorsKeepTheGameRunning() {
        var f = GameFlow()
        f.send(.start)
        f.send(.started)
        XCTAssertTrue(f.send(.error(.storageWriteFailed("x"))))
        XCTAssertEqual(f.phase, .running(dimmed: false), "a failed save shows a banner, the game continues")
        f.send(.error(.cameraUnavailable))
        guard case .failed = f.phase else { return XCTFail("camera gone stops the game") }
    }

    func testEveryErrorHasAHebrewMessage() {
        let all: [CaptureError] = [.permissionDenied, .permissionRestricted, .cameraUnavailable, .sessionConfigurationFailed("x"),
                                   .sessionInterrupted("x"), .sessionRuntimeError("x"), .captureFailed("x"), .noFrameAvailable,
                                   .encodingFailed("x"), .analysisFailed("x"), .storageFull(availableBytes: 5_000_000),
                                   .storageWriteFailed("x"), .sessionNotStarted]
        for e in all {
            let a = AppError(e)
            XCTAssertFalse(a.title.isEmpty, "\(e)")
            XCTAssertFalse(a.message.isEmpty, "\(e)")
            XCTAssertNotNil(a.title.range(of: "\\p{Hebrew}", options: .regularExpression), "\(e)")
        }
        XCTAssertEqual(AppError(.storageFull(availableBytes: 5_000_000)).recovery, .freeSpace)
        XCTAssertTrue(AppError(.storageFull(availableBytes: 0)).message.contains("5") == false)
    }
}

final class FramingAdvisorTests: XCTestCase {
    private func people(_ heights: [Double], x: Double = 500) -> [PersonObservation] {
        heights.enumerated().map { i, h in PersonObservation(box: BoundingBox(x: x + Double(i) * 60, y: 600 - h, width: h * 0.4, height: h)) }
    }

    func testAdvicePerSize() {
        var a = FramingAdvisor()
        XCTAssertEqual(a.advice(lens: .x2), .noPlayers)
        for _ in 0..<5 { a.add(people([40, 50, 60, 70]), imageWidth: 1280, imageHeight: 720, sourceHeight: 2160, court: nil) }
        // ×3 to camera pixels: larger half median ≈ 210
        XCTAssertEqual(a.advice(lens: .wide), .okay(medianPixels: 210, suggestedLens: .x2))

        var small = FramingAdvisor()
        for _ in 0..<5 { small.add(people([20, 25, 30, 35]), imageWidth: 1280, imageHeight: 720, sourceHeight: 2160, court: nil) }
        XCTAssertEqual(small.advice(lens: .x2), .tooSmall(medianPixels: 105, suggestedLens: .x4))
        XCTAssertTrue(small.advice(lens: .x2).message.contains("4x"))

        var big = FramingAdvisor()
        for _ in 0..<5 { big.add(people([90, 100, 110]), imageWidth: 1280, imageHeight: 720, sourceHeight: 2160, court: nil) }
        XCTAssertEqual(big.advice(lens: .x2).grade, 2)
    }

    func testCourtMismatch() {
        var a = FramingAdvisor()
        let court = CourtArea(corners: [Point(x: 0, y: 0), Point(x: 0.2, y: 0), Point(x: 0.2, y: 0.2), Point(x: 0, y: 0.2)])
        for _ in 0..<5 { a.add(people([100, 110, 120]), imageWidth: 1280, imageHeight: 720, sourceHeight: 2160, court: court) }
        XCTAssertEqual(a.advice(lens: .x2), .courtMismatch)
    }
}

final class SettingsStoreTests: XCTestCase {
    final class FS: FileSystem {
        var files: [String: Data] = [:]
        struct Missing: Error {}
        func availableCapacity(at url: URL) throws -> Int64 { 1 << 40 }
        func createDirectory(at url: URL) throws {}
        func fileExists(at url: URL) -> Bool { files[url.path] != nil }
        func write(_ data: Data, to url: URL) throws { files[url.path] = data }
        func removeItem(at url: URL) throws { if files.removeValue(forKey: url.path) == nil { throw Missing() } }
        func read(_ url: URL) -> Data? { files[url.path] }
    }

    let dir = URL(fileURLWithPath: "/virtual/settings", isDirectory: true)

    private func defaultsJSON() throws -> Data {
        // the real bundled file
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try Data(contentsOf: root.appendingPathComponent("config/trigger_defaults.json"))
    }

    func testMomentSettingsRoundTripAndDefault() throws {
        let fs = FS()
        let store = SettingsStore(directory: dir, defaultsJSON: try defaultsJSON(), fileSystem: fs)
        XCTAssertEqual(store.loadMomentSettings(read: fs.read).subject, .team(color: "#f05121"), "default before anything is saved")
        var s = MomentSettings(subject: .player(color: "#1f4fa0", number: 7))
        s.lens = .x4
        s.court = CourtArea(corners: [Point(x: 0.1, y: 0.5), Point(x: 0.9, y: 0.5), Point(x: 0.95, y: 1), Point(x: 0.05, y: 1)])
        try store.save(s)
        XCTAssertEqual(store.loadMomentSettings(read: fs.read), s)
        fs.files[dir.appendingPathComponent("moment_settings.json").path] = Data("{broken".utf8)
        XCTAssertEqual(store.loadMomentSettings(read: fs.read).subject, .team(color: "#f05121"), "corrupt file -> default")
    }

    func testInvalidSettingsAreNotSaved() throws {
        let fs = FS()
        let store = SettingsStore(directory: dir, defaultsJSON: try defaultsJSON(), fileSystem: fs)
        var s = MomentSettings(subject: .team(color: "#f05121"))
        s.court = CourtArea(corners: [Point(x: 0, y: 0), Point(x: 1, y: 1)])
        XCTAssertThrowsError(try store.save(s))
        XCTAssertTrue(fs.files.isEmpty)
    }

    func testAdvancedOverridesOnTopOfDefaults() throws {
        let fs = FS()
        let store = SettingsStore(directory: dir, defaultsJSON: try defaultsJSON(), fileSystem: fs)
        var adv = try store.advancedSettings(read: fs.read)
        XCTAssertEqual(adv.cooldownSeconds, 2.0)
        XCTAssertEqual(adv.overrides(relativeTo: try store.defaultTriggerConfig()).count, 0, "defaults -> no overrides")

        adv.cooldownSeconds = 3.5
        adv.detectorEveryNFrames = 5
        adv.roi = BoundingBox(x: 0.4, y: 0.1, width: 0.2, height: 0.3)
        adv.ecoMode = true
        try store.save(adv)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(fs.read(store.overridesURL))) as? [String: Any])
        XCTAssertEqual(Set(saved.keys), ["cooldown_seconds", "detection", "rois"], "only changed values are stored")

        let config = try store.triggerConfig(read: fs.read)
        XCTAssertEqual(config.cooldownSeconds, 3.5)
        XCTAssertEqual(config.detection.runEveryNFrames, 5)
        XCTAssertEqual(config.rois.first?.x, 0.4)
        XCTAssertEqual(config.motion.minMotionRatio, 0.003, "untouched values come from the defaults file")
        XCTAssertTrue(try store.advancedSettings(read: fs.read).ecoMode)

        try store.resetAdvanced()
        XCTAssertEqual(try store.triggerConfig(read: fs.read).cooldownSeconds, 2.0)
        XCTAssertFalse(try store.advancedSettings(read: fs.read).ecoMode)
    }

    func testInvalidAdvancedValuesThrowAndKeepOldFile() throws {
        let fs = FS()
        let store = SettingsStore(directory: dir, defaultsJSON: try defaultsJSON(), fileSystem: fs)
        var adv = try store.advancedSettings(read: fs.read)
        adv.cooldownSeconds = -1
        XCTAssertThrowsError(try store.save(adv))
        XCTAssertNil(fs.read(store.overridesURL))
    }
}

final class CourtFilterTests: XCTestCase {
    func testCourtPolygon() {
        let court = CourtArea(corners: [Point(x: 0.1, y: 0.5), Point(x: 0.9, y: 0.5), Point(x: 1.0, y: 1.0), Point(x: 0.0, y: 1.0)])
        XCTAssertTrue(court.contains(Point(x: 0.5, y: 0.8)))
        XCTAssertFalse(court.contains(Point(x: 0.5, y: 0.3)), "stands above the court")
        XCTAssertFalse(court.contains(Point(x: 0.05, y: 0.55)), "outside the slanted side")
        XCTAssertTrue(court.isValid)
        XCTAssertFalse(CourtArea(corners: [Point(x: 0, y: 0), Point(x: 2, y: 0), Point(x: 0, y: 1)]).isValid)
    }
}
