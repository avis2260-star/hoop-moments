import Foundation

/// Invalid or inconsistent trigger configuration.
public enum ConfigError: Error, Equatable, CustomStringConvertible {
    case invalid(String)
    case unknownKeys(section: String, keys: [String])
    case fileNotFound(String)
    case malformedJSON(String)

    public var description: String {
        switch self {
        case let .invalid(message): return message
        case let .unknownKeys(section, keys): return "unknown keys in '\(section)': \(keys.joined(separator: ", "))"
        case let .fileNotFound(path): return "config file not found: \(path)"
        case let .malformedJSON(message): return "invalid config JSON: \(message)"
        }
    }
}

public enum TriggerMode: String, Codable, CaseIterable, Sendable {
    case motionOnly = "motion_only"
    case objects
    case combined
}

public enum ModelBackend: String, Codable, CaseIterable, Sendable {
    /// CoreML model if the file exists and a loader is available (TriggerApple), else the colour heuristic.
    case auto
    case coreml
    case color
}

public struct ProcessingConfig: Equatable, Sendable {
    public var motionWidth = 320
    public var motionHeight = 180
    public var detectionMaxSide = 640
    public init() {}
}

public struct MotionConfig: Equatable, Sendable {
    public var blurKernel = 5
    public var pixelDiffThreshold = 25
    public var minMotionRatio = 0.003
    public var strongMotionRatio = 0.12
    public var strongMotionConsecutiveFrames = 3
    public var globalChangeIgnoreRatio = 0.6
    public init() {}
}

public struct DetectionConfig: Equatable, Sendable {
    public var confidenceThreshold = 0.5
    public var runEveryNFrames = 3
    public var triggerLabels: [String] = ["ball"]
    public var roiMargin = 0.1
    public var runDuringCooldown = false
    public init() {}
}

public struct ModelConfig: Equatable, Sendable {
    public var backend: ModelBackend = .auto
    public var path = "models/HoopBall.mlpackage"
    public var inputSize = 640
    public var classNames: [String] = ["ball", "hoop"]
    public var nmsThreshold = 0.45
    public init() {}

    /// `path` resolved against `baseURL` (app bundle resource dir, project root, ...) unless absolute.
    public func resolvedURL(relativeTo baseURL: URL?) -> URL {
        if path.hasPrefix("/") || path.range(of: #"^[A-Za-z]:[\\/]"#, options: .regularExpression) != nil {
            return URL(fileURLWithPath: path)
        }
        let base = baseURL ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        return base.appendingPathComponent(path)
    }
}

/// Mirrors `config/trigger_defaults.json`. Property defaults == the JSON file (checked by ConfigTests).
public struct TriggerConfig: Equatable, Sendable {
    public var mode: TriggerMode = .combined
    public var cooldownSeconds = 2.0
    public var fallbackCooldownSeconds = 5.0
    public var processing = ProcessingConfig()
    public var motion = MotionConfig()
    public var detection = DetectionConfig()
    public var model = ModelConfig()
    // swiftlint:disable:next force_try
    public var rois: [ROI] = [try! ROI(name: "hoop", x: 0.35, y: 0.05, width: 0.3, height: 0.45)]

    public init() {}

    /// Built-in defaults (identical to config/trigger_defaults.json).
    public static let `default` = TriggerConfig()

    public func roi(named name: String) -> ROI? { rois.first { $0.name == name } }

    // MARK: - Loading

    /// Load a JSON config file and optionally deep-merge `overrides` (JSON-compatible dictionary) on top.
    public static func load(contentsOf url: URL, overrides: [String: Any]? = nil) throws -> TriggerConfig {
        guard FileManager.default.fileExists(atPath: url.path) else { throw ConfigError.fileNotFound(url.path) }
        return try decode(jsonData: Data(contentsOf: url), overrides: overrides)
    }

    /// Decode JSON (snake_case keys, `_`-prefixed comment keys ignored, unknown keys rejected).
    public static func decode(jsonData: Data, overrides: [String: Any]? = nil) throws -> TriggerConfig {
        var data = jsonData
        if let overrides, !overrides.isEmpty {
            let base: Any
            do { base = try JSONSerialization.jsonObject(with: jsonData) } catch {
                throw ConfigError.malformedJSON(error.localizedDescription)
            }
            guard let dict = base as? [String: Any] else { throw ConfigError.invalid("config root must be an object") }
            data = try JSONSerialization.data(withJSONObject: deepMerge(dict, overrides))
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            let config = try decoder.decode(TriggerConfig.self, from: data)
            try config.validate()
            return config
        } catch let error as ConfigError {
            throw error
        } catch let DecodingError.dataCorrupted(context) {
            throw ConfigError.malformedJSON(Self.describe(context))
        } catch let DecodingError.typeMismatch(_, context) {
            throw ConfigError.invalid("wrong type at \(Self.describe(context))")
        } catch let DecodingError.valueNotFound(_, context) {
            throw ConfigError.invalid("missing value at \(Self.describe(context))")
        } catch let DecodingError.keyNotFound(key, context) {
            throw ConfigError.invalid("missing key '\(key.stringValue)' at \(Self.describe(context))")
        }
    }

    /// Defaults with `overrides` applied (handy for tests and per-installation tweaks).
    public static func withOverrides(_ overrides: [String: Any]) throws -> TriggerConfig {
        try decode(jsonData: Data("{}".utf8), overrides: overrides)
    }

    private static func describe(_ context: DecodingError.Context) -> String {
        let path = context.codingPath.map(\.stringValue).joined(separator: ".")
        return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
    }

    /// Recursively merge dictionaries; arrays and scalars in `overrides` replace those in `base`.
    public static func deepMerge(_ base: [String: Any], _ overrides: [String: Any]) -> [String: Any] {
        var result = base
        for (key, value) in overrides {
            if let sub = value as? [String: Any], let existing = result[key] as? [String: Any] {
                result[key] = deepMerge(existing, sub)
            } else {
                result[key] = value
            }
        }
        return result
    }

    // MARK: - Validation

    public func validate() throws {
        func check(_ condition: Bool, _ message: @autoclosure () -> String) throws {
            if !condition { throw ConfigError.invalid(message()) }
        }
        try check(cooldownSeconds >= 0, "cooldown_seconds must be >= 0")
        try check(fallbackCooldownSeconds >= 0, "fallback_cooldown_seconds must be >= 0")

        try check(processing.motionWidth >= 16 && processing.motionHeight >= 16, "processing.motion_width/height must be >= 16")
        try check(processing.detectionMaxSide >= 32, "processing.detection_max_side must be >= 32")

        let m = motion
        try check(m.blurKernel == 0 || m.blurKernel == 1 || (m.blurKernel > 1 && m.blurKernel % 2 == 1),
                  "motion.blur_kernel must be 0/1 (off) or an odd number > 1")
        try check((0...255).contains(m.pixelDiffThreshold), "motion.pixel_diff_threshold must be in [0, 255]")
        try check(m.minMotionRatio > 0 && m.minMotionRatio <= 1, "motion.min_motion_ratio must be in (0, 1]")
        try check(m.strongMotionRatio >= m.minMotionRatio && m.strongMotionRatio <= 1,
                  "motion.strong_motion_ratio must be in [min_motion_ratio, 1]")
        try check(m.strongMotionConsecutiveFrames >= 1, "motion.strong_motion_consecutive_frames must be >= 1")
        try check(m.globalChangeIgnoreRatio > 0 && m.globalChangeIgnoreRatio <= 1,
                  "motion.global_change_ignore_ratio must be in (0, 1]")

        let d = detection
        try check((0...1).contains(d.confidenceThreshold), "detection.confidence_threshold must be in [0, 1]")
        try check(d.runEveryNFrames >= 1, "detection.run_every_n_frames must be >= 1")
        try check(!d.triggerLabels.isEmpty && d.triggerLabels.allSatisfy { !$0.isEmpty },
                  "detection.trigger_labels must be a non-empty list of strings")
        try check((0...1).contains(d.roiMargin), "detection.roi_margin must be in [0, 1]")

        try check(model.inputSize >= 32, "model.input_size must be >= 32")
        try check(!model.classNames.isEmpty, "model.class_names must not be empty")
        try check(model.nmsThreshold > 0 && model.nmsThreshold <= 1, "model.nms_threshold must be in (0, 1]")

        try check(!rois.isEmpty, "at least one ROI is required")
        let names = rois.map(\.name)
        try check(Set(names).count == names.count, "ROI names must be unique, got \(names)")
    }
}

// MARK: - Strict Decodable conformances (unknown keys are errors, "_comment" keys are ignored)

struct AnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}

func rejectUnknownKeys(in decoder: Decoder, known: [String], section: String) throws {
    let container = try decoder.container(keyedBy: AnyCodingKey.self)
    let knownSet = Set(known)
    let unknown = container.allKeys.map(\.stringValue).filter { !$0.hasPrefix("_") && !knownSet.contains($0) }
    if !unknown.isEmpty { throw ConfigError.unknownKeys(section: section, keys: unknown.sorted()) }
}

extension TriggerConfig: Decodable {
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case mode, cooldownSeconds, fallbackCooldownSeconds, processing, motion, detection, model, rois
    }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(in: decoder, known: CodingKeys.allCases.map(\.rawValue), section: "<root>")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        if c.contains(.mode) {
            let raw = try c.decode(String.self, forKey: .mode)
            guard let parsed = TriggerMode(rawValue: raw) else {
                throw ConfigError.invalid("mode must be one of \(TriggerMode.allCases.map(\.rawValue)), got '\(raw)'")
            }
            mode = parsed
        }
        cooldownSeconds = try c.decodeIfPresent(Double.self, forKey: .cooldownSeconds) ?? cooldownSeconds
        fallbackCooldownSeconds = try c.decodeIfPresent(Double.self, forKey: .fallbackCooldownSeconds) ?? fallbackCooldownSeconds
        processing = try c.decodeIfPresent(ProcessingConfig.self, forKey: .processing) ?? processing
        motion = try c.decodeIfPresent(MotionConfig.self, forKey: .motion) ?? motion
        detection = try c.decodeIfPresent(DetectionConfig.self, forKey: .detection) ?? detection
        model = try c.decodeIfPresent(ModelConfig.self, forKey: .model) ?? model
        rois = try c.decodeIfPresent([ROI].self, forKey: .rois) ?? rois
    }
}

extension ProcessingConfig: Decodable {
    private enum CodingKeys: String, CodingKey, CaseIterable { case motionWidth, motionHeight, detectionMaxSide }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(in: decoder, known: CodingKeys.allCases.map(\.rawValue), section: "processing")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        motionWidth = try c.decodeIfPresent(Int.self, forKey: .motionWidth) ?? motionWidth
        motionHeight = try c.decodeIfPresent(Int.self, forKey: .motionHeight) ?? motionHeight
        detectionMaxSide = try c.decodeIfPresent(Int.self, forKey: .detectionMaxSide) ?? detectionMaxSide
    }
}

extension MotionConfig: Decodable {
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case blurKernel, pixelDiffThreshold, minMotionRatio, strongMotionRatio
        case strongMotionConsecutiveFrames, globalChangeIgnoreRatio
    }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(in: decoder, known: CodingKeys.allCases.map(\.rawValue), section: "motion")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        blurKernel = try c.decodeIfPresent(Int.self, forKey: .blurKernel) ?? blurKernel
        pixelDiffThreshold = try c.decodeIfPresent(Int.self, forKey: .pixelDiffThreshold) ?? pixelDiffThreshold
        minMotionRatio = try c.decodeIfPresent(Double.self, forKey: .minMotionRatio) ?? minMotionRatio
        strongMotionRatio = try c.decodeIfPresent(Double.self, forKey: .strongMotionRatio) ?? strongMotionRatio
        strongMotionConsecutiveFrames = try c.decodeIfPresent(Int.self, forKey: .strongMotionConsecutiveFrames)
            ?? strongMotionConsecutiveFrames
        globalChangeIgnoreRatio = try c.decodeIfPresent(Double.self, forKey: .globalChangeIgnoreRatio)
            ?? globalChangeIgnoreRatio
    }
}

extension DetectionConfig: Decodable {
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case confidenceThreshold, runEveryNFrames, triggerLabels, roiMargin, runDuringCooldown
    }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(in: decoder, known: CodingKeys.allCases.map(\.rawValue), section: "detection")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        confidenceThreshold = try c.decodeIfPresent(Double.self, forKey: .confidenceThreshold) ?? confidenceThreshold
        runEveryNFrames = try c.decodeIfPresent(Int.self, forKey: .runEveryNFrames) ?? runEveryNFrames
        triggerLabels = try c.decodeIfPresent([String].self, forKey: .triggerLabels) ?? triggerLabels
        roiMargin = try c.decodeIfPresent(Double.self, forKey: .roiMargin) ?? roiMargin
        runDuringCooldown = try c.decodeIfPresent(Bool.self, forKey: .runDuringCooldown) ?? runDuringCooldown
    }
}

extension ModelConfig: Decodable {
    private enum CodingKeys: String, CodingKey, CaseIterable { case backend, path, inputSize, classNames, nmsThreshold }

    public init(from decoder: Decoder) throws {
        try rejectUnknownKeys(in: decoder, known: CodingKeys.allCases.map(\.rawValue), section: "model")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        if c.contains(.backend) {
            let raw = try c.decode(String.self, forKey: .backend)
            guard let parsed = ModelBackend(rawValue: raw) else {
                throw ConfigError.invalid("model.backend must be one of \(ModelBackend.allCases.map(\.rawValue)), got '\(raw)'")
            }
            backend = parsed
        }
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? path
        inputSize = try c.decodeIfPresent(Int.self, forKey: .inputSize) ?? inputSize
        classNames = try c.decodeIfPresent([String].self, forKey: .classNames) ?? classNames
        nmsThreshold = try c.decodeIfPresent(Double.self, forKey: .nmsThreshold) ?? nmsThreshold
    }
}
