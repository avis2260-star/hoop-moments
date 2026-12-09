import Foundation
import Trigger
import XCTest

final class ConfigTests: XCTestCase {
    private var defaultsURL: URL { projectRoot.appendingPathComponent("config/trigger_defaults.json") }

    func testDefaultsFileLoadsAndMatchesBuiltInDefaults() throws {
        let cfg = try TriggerConfig.load(contentsOf: defaultsURL)
        XCTAssertEqual(cfg, TriggerConfig.default, "config/trigger_defaults.json and TriggerConfig() must stay in sync")
        XCTAssertEqual(cfg.mode, .combined)
        XCTAssertGreaterThan(cfg.cooldownSeconds, 0)
        XCTAssertGreaterThanOrEqual(cfg.fallbackCooldownSeconds, cfg.cooldownSeconds)
        XCTAssertLessThan(cfg.motion.minMotionRatio, cfg.motion.strongMotionRatio)
        XCTAssertFalse(cfg.rois.isEmpty)
    }

    func testOverridesAreDeepMerged() throws {
        let cfg = try TriggerConfig.load(contentsOf: defaultsURL,
                                         overrides: ["motion": ["pixel_diff_threshold": 40], "cooldown_seconds": 1.0])
        XCTAssertEqual(cfg.motion.pixelDiffThreshold, 40)
        XCTAssertEqual(cfg.motion.blurKernel, TriggerConfig.default.motion.blurKernel)  // untouched sibling
        XCTAssertEqual(cfg.cooldownSeconds, 1.0)
    }

    func testArraysReplaceInsteadOfMerging() {
        let merged = TriggerConfig.deepMerge(["rois": [1, 2], "a": ["b": 1]], ["rois": [3]])
        XCTAssertEqual(merged["rois"] as? [Int], [3])
        XCTAssertEqual((merged["a"] as? [String: Int])?["b"], 1)
    }

    func testUnknownKeysRejected() {
        XCTAssertThrowsError(try TriggerConfig.withOverrides(["motion": ["min_motoin_ratio": 0.1]])) { error in
            guard case ConfigError.unknownKeys(let section, _) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(section, "motion")
        }
        XCTAssertThrowsError(try TriggerConfig.withOverrides(["coldown": 1]))
    }

    func testInvalidValuesRejected() {
        let bad: [[String: Any]] = [
            ["mode": "fast"],
            ["cooldown_seconds": -1],
            ["motion": ["blur_kernel": 4]],
            ["motion": ["min_motion_ratio": 0.5, "strong_motion_ratio": 0.1]],
            ["detection": ["confidence_threshold": 1.5]],
            ["detection": ["run_every_n_frames": 0]],
            ["detection": ["trigger_labels": [String]()]],
            ["detection": ["run_during_cooldown": "yes"]],
            ["model": ["backend": "tensorrt"]],
            ["rois": [[String: Any]]()],
            ["rois": [["name": "a", "x": 0.8, "y": 0, "width": 0.5, "height": 0.5]]],
            ["rois": [["name": "a", "x": 0, "y": 0, "width": 0.1, "height": 0.1],
                      ["name": "a", "x": 0.5, "y": 0, "width": 0.1, "height": 0.1]]],
        ]
        for override in bad {
            XCTAssertThrowsError(try TriggerConfig.withOverrides(override), "\(override)") { error in
                XCTAssertTrue(error is ConfigError, "expected ConfigError for \(override), got \(error)")
            }
        }
    }

    func testCommentKeysIgnoredAndCustomFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("c.json")
        try Data(#"{"_doc": "x", "motion": {"_doc": "y"}, "cooldown_seconds": 3}"#.utf8).write(to: url)
        XCTAssertEqual(try TriggerConfig.load(contentsOf: url).cooldownSeconds, 3)
    }

    func testMissingFileAndMalformedJSON() {
        XCTAssertThrowsError(try TriggerConfig.load(contentsOf: URL(fileURLWithPath: "does/not/exist.json"))) {
            guard case ConfigError.fileNotFound = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try TriggerConfig.decode(jsonData: Data("{not json".utf8)))
    }

    func testProgrammaticConfigValidation() throws {
        var cfg = TriggerConfig()
        cfg.motion.blurKernel = 2
        XCTAssertThrowsError(try cfg.validate())
        XCTAssertThrowsError(try TriggerEngine(config: cfg, detector: nil, mode: .motionOnly))
        XCTAssertThrowsError(try ROI(name: "", x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(try ROI(name: "r", x: 0, y: 0, width: 1, height: 1).box(frameWidth: 640, frameHeight: 360),
                       BoundingBox(x: 0, y: 0, width: 640, height: 360))
    }
}
