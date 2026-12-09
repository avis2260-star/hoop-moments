import Capture
import Foundation
import Moments
import Trigger

/// Advanced (stage-1 trigger) settings the user can tune. Saved as overrides on top of the bundled
/// `config/trigger_defaults.json` (read-only in the app bundle), so "reset" simply deletes them.
public struct AdvancedTriggerSettings: Equatable, Sendable {
    public var minMotionRatio: Double
    public var pixelDiffThreshold: Int
    public var cooldownSeconds: Double
    public var detectorEveryNFrames: Int
    public var confidenceThreshold: Double
    public var roi: BoundingBox
    public var ecoMode: Bool

    public init(config: TriggerConfig, ecoMode: Bool = false) {
        minMotionRatio = config.motion.minMotionRatio
        pixelDiffThreshold = config.motion.pixelDiffThreshold
        cooldownSeconds = config.cooldownSeconds
        detectorEveryNFrames = config.detection.runEveryNFrames
        confidenceThreshold = config.detection.confidenceThreshold
        let r = config.rois.first
        roi = BoundingBox(x: r?.x ?? 0.35, y: r?.y ?? 0.05, width: r?.width ?? 0.3, height: r?.height ?? 0.45)
        self.ecoMode = ecoMode
    }

    /// Only the values that differ from `defaults`, in the JSON shape of trigger_defaults.json.
    public func overrides(relativeTo defaults: TriggerConfig) -> [String: Any] {
        var o: [String: Any] = [:]
        var motion: [String: Any] = [:], detection: [String: Any] = [:]
        if minMotionRatio != defaults.motion.minMotionRatio { motion["min_motion_ratio"] = minMotionRatio }
        if pixelDiffThreshold != defaults.motion.pixelDiffThreshold { motion["pixel_diff_threshold"] = pixelDiffThreshold }
        if detectorEveryNFrames != defaults.detection.runEveryNFrames { detection["run_every_n_frames"] = detectorEveryNFrames }
        if confidenceThreshold != defaults.detection.confidenceThreshold { detection["confidence_threshold"] = confidenceThreshold }
        if !motion.isEmpty { o["motion"] = motion }
        if !detection.isEmpty { o["detection"] = detection }
        if cooldownSeconds != defaults.cooldownSeconds { o["cooldown_seconds"] = cooldownSeconds }
        let d = defaults.rois.first
        if d.map({ BoundingBox(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }) != roi {
            o["rois"] = [["name": d?.name ?? "hoop", "x": roi.x, "y": roi.y, "width": roi.width, "height": roi.height]]
        }
        return o
    }
}

/// Persists the user's choices in the app's container:
///   moment_settings.json   — the game settings (team/player, count, output, lens, court…)
///   trigger_overrides.json — advanced stage-1 values that differ from the bundled defaults
///   app_prefs.json         — eco mode
public final class SettingsStore {
    public let directory: URL
    public let defaultsJSON: Data
    private let fs: FileSystem

    /// - Parameter defaultsJSON: contents of the bundled `config/trigger_defaults.json`.
    public init(directory: URL, defaultsJSON: Data, fileSystem: FileSystem = DiskFileSystem()) {
        self.directory = directory
        self.defaultsJSON = defaultsJSON
        self.fs = fileSystem
    }

    var momentURL: URL { directory.appendingPathComponent("moment_settings.json") }
    var overridesURL: URL { directory.appendingPathComponent("trigger_overrides.json") }
    var prefsURL: URL { directory.appendingPathComponent("app_prefs.json") }

    // MARK: - Game settings

    /// Saved settings, or the default (team in orange) when none / unreadable.
    public func loadMomentSettings(read: (URL) -> Data? = { try? Data(contentsOf: $0) }) -> MomentSettings {
        if let data = read(momentURL), let s = try? MomentSettings.load(from: data) { return s }
        return MomentSettings(subject: .team(color: "#f05121"))
    }

    public func save(_ settings: MomentSettings) throws {
        try settings.validate()
        try write(settings.jsonData(), to: momentURL)
    }

    // MARK: - Advanced trigger settings

    public func defaultTriggerConfig() throws -> TriggerConfig {
        try TriggerConfig.decode(jsonData: defaultsJSON)
    }

    /// Bundled defaults + saved overrides (overrides ignored if they no longer validate).
    public func triggerConfig(read: (URL) -> Data? = { try? Data(contentsOf: $0) }) throws -> TriggerConfig {
        if let data = read(overridesURL),
           let overrides = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let merged = try? TriggerConfig.decode(jsonData: defaultsJSON, overrides: overrides) {
            return merged
        }
        return try defaultTriggerConfig()
    }

    public func advancedSettings(read: (URL) -> Data? = { try? Data(contentsOf: $0) }) throws -> AdvancedTriggerSettings {
        let eco = read(prefsURL).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }?["eco_mode"] as? Bool ?? false
        return AdvancedTriggerSettings(config: try triggerConfig(read: read), ecoMode: eco)
    }

    /// Validates against the defaults (a bad value throws before anything is written).
    public func save(_ advanced: AdvancedTriggerSettings) throws {
        let defaults = try defaultTriggerConfig()
        let overrides = advanced.overrides(relativeTo: defaults)
        _ = try TriggerConfig.decode(jsonData: defaultsJSON, overrides: overrides)
        try write(JSONSerialization.data(withJSONObject: overrides, options: [.prettyPrinted, .sortedKeys]), to: overridesURL)
        try write(JSONSerialization.data(withJSONObject: ["eco_mode": advanced.ecoMode], options: [.sortedKeys]), to: prefsURL)
    }

    public func resetAdvanced() throws {
        for url in [overridesURL, prefsURL] where fs.fileExists(at: url) {
            try fs.removeItem(at: url)
        }
    }

    private func write(_ data: Data, to url: URL) throws {
        try fs.createDirectory(at: directory)
        try fs.write(data, to: url)
    }
}
