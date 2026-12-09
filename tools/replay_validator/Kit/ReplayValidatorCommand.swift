import Foundation
import Trigger

/// Command-line logic (lives in the Kit so it is testable; `main.swift` only forwards to it).
///
///     replay-validator (--video FILE | --frames DIR | --synthetic | --export-synthetic DIR) [options]
public enum ReplayValidatorCommand {
    public static let usage = """
    usage: replay-validator (--video FILE | --frames DIR | --synthetic | --export-synthetic DIR) [options]

      --video FILE            video file (AVFoundation; Apple platforms only)
      --frames DIR            folder of recorded frames, sorted by name (.ppm/.pgm everywhere; png/jpg on Apple)
      --synthetic             built-in synthetic clip with ground truth
      --export-synthetic DIR  write the synthetic clip as PPM frames + events.json and exit
      --fps N                 frame rate for --frames (default 30)
      --config FILE           trigger config JSON (default: ./config/trigger_defaults.json, else built-in defaults)
      --modes LIST            comma list of motion_only,objects,combined (default: all)
      --cooldown SECONDS      override cooldown_seconds
      --events FILE           ground-truth JSON (events / breaks)
      --max-frames N          stop after N frames
      --json-out FILE         also write summaries + captures as JSON
      --no-timeline           hide the per-mode capture timeline
    """

    struct Options {
        var video: String?
        var frames: String?
        var synthetic = false
        var exportSynthetic: String?
        var fps: Double?
        var config: String?
        var modes: [TriggerMode] = TriggerMode.allCases
        var cooldown: Double?
        var events: String?
        var maxFrames: Int?
        var jsonOut: String?
        var timeline = true
    }

    struct UsageError: Error { let message: String }

    static func parse(_ args: [String]) throws -> Options {
        var o = Options()
        var it = args.makeIterator()
        func value(_ flag: String) throws -> String {
            guard let v = it.next() else { throw UsageError(message: "\(flag) needs a value") }
            return v
        }
        func number(_ flag: String) throws -> Double {
            let raw = try value(flag)
            guard let v = Double(raw) else { throw UsageError(message: "\(flag): '\(raw)' is not a number") }
            return v
        }
        while let arg = it.next() {
            switch arg {
            case "--video": o.video = try value(arg)
            case "--frames": o.frames = try value(arg)
            case "--synthetic": o.synthetic = true
            case "--export-synthetic": o.exportSynthetic = try value(arg)
            case "--fps": o.fps = try number(arg)
            case "--config": o.config = try value(arg)
            case "--cooldown": o.cooldown = try number(arg)
            case "--events": o.events = try value(arg)
            case "--max-frames": o.maxFrames = Int(try number(arg))
            case "--json-out": o.jsonOut = try value(arg)
            case "--no-timeline": o.timeline = false
            case "--modes":
                let names = try value(arg).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                o.modes = try names.filter { !$0.isEmpty }.map { name in
                    guard let m = TriggerMode(rawValue: name) else {
                        throw UsageError(message: "unknown mode '\(name)'; choose from \(TriggerMode.allCases.map(\.rawValue))")
                    }
                    return m
                }
                if o.modes.isEmpty { throw UsageError(message: "--modes is empty") }
            case "-h", "--help": throw UsageError(message: "")
            default: throw UsageError(message: "unknown argument '\(arg)'")
            }
        }
        let sources = [o.video != nil, o.frames != nil, o.synthetic, o.exportSynthetic != nil].filter { $0 }.count
        guard sources == 1 else {
            throw UsageError(message: "choose exactly one of --video, --frames, --synthetic, --export-synthetic")
        }
        return o
    }

    /// Returns the process exit code (0 ok, 2 usage/input error).
    @discardableResult
    public static func run(_ args: [String], out: (String) -> Void = { print($0) },
                           err: (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }) -> Int32 {
        do {
            return try execute(parse(args), out: out)
        } catch let e as UsageError {
            if !e.message.isEmpty { err("error: \(e.message)") }
            err(usage)
            return 2
        } catch let e as ConfigError {
            err("config error: \(e)")
            return 2
        } catch {
            err("error: \(error)")
            return 2
        }
    }

    static func execute(_ o: Options, out: (String) -> Void) throws -> Int32 {
        if let dir = o.exportSynthetic {
            let scenario = SyntheticScenario()
            try scenario.export(to: URL(fileURLWithPath: dir), maxFrames: o.maxFrames)
            out("synthetic frames written to \(dir) (fps \(scenario.fps))")
            return 0
        }

        var overrides: [String: Any] = [:]
        var groundTruth: GroundTruth?
        let scenario = SyntheticScenario()
        if o.synthetic {
            overrides.merge(scenario.configOverrides) { $1 }
            groundTruth = scenario.groundTruth()
        }
        if let cooldown = o.cooldown { overrides["cooldown_seconds"] = cooldown }
        if let events = o.events { groundTruth = try GroundTruth.load(contentsOf: URL(fileURLWithPath: events)) }

        let config = try loadConfig(path: o.config, overrides: overrides)
        let results: [TriggerMode: ModeResult]
        if o.synthetic {
            results = try replay(scenario.frames(), o, config)
        } else if let dir = o.frames {
            results = try replay(FrameDirectorySequence(directory: URL(fileURLWithPath: dir), fps: o.fps ?? 30), o, config)
        } else if let video = o.video {
            #if canImport(AVFoundation) && canImport(CoreVideo)
            results = try replay(VideoFileSequence(url: URL(fileURLWithPath: video)), o, config)
            #else
            _ = video
            throw FrameSourceError.unsupportedOnThisPlatform("--video")
            #endif
        } else {
            throw UsageError(message: "no input")
        }

        let summaries = results.mapValues { Report.summarize($0, groundTruth: groundTruth) }
        out(Report.format(results: results, summaries: summaries, modes: o.modes, groundTruth: groundTruth,
                          cooldownSeconds: config.cooldownSeconds, showTimeline: o.timeline))

        if let jsonOut = o.jsonOut {
            let payload = JSONReport(
                cooldownSeconds: config.cooldownSeconds, groundTruth: groundTruth,
                modes: Dictionary(uniqueKeysWithValues: o.modes.map {
                    ($0.rawValue, JSONReport.Mode(summary: summaries[$0]!, captures: results[$0]!.captures))
                })
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.keyEncodingStrategy = .convertToSnakeCase
            let url = URL(fileURLWithPath: jsonOut)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(payload).write(to: url)
            out("\nJSON written to \(jsonOut)")
        }
        return 0
    }

    struct JSONReport: Encodable {
        struct Mode: Encodable {
            let summary: ModeSummary
            let captures: [CaptureRecord]
        }
        let cooldownSeconds: Double
        let groundTruth: GroundTruth?
        let modes: [String: Mode]
    }

    static func replay<S: FrameSequence>(_ frames: S, _ o: Options, _ config: TriggerConfig) throws -> [TriggerMode: ModeResult] {
        if let maxFrames = o.maxFrames {
            return try Replay.run(frames: PrefixFrameSequence(frames, maxFrames: maxFrames), config: config, modes: o.modes)
        }
        return try Replay.run(frames: frames, config: config, modes: o.modes)
    }

    static func loadConfig(path: String?, overrides: [String: Any]) throws -> TriggerConfig {
        if let path { return try TriggerConfig.load(contentsOf: URL(fileURLWithPath: path), overrides: overrides) }
        let local = URL(fileURLWithPath: "config/trigger_defaults.json")
        if FileManager.default.fileExists(atPath: local.path) {
            return try TriggerConfig.load(contentsOf: local, overrides: overrides)
        }
        return try TriggerConfig.withOverrides(overrides)
    }
}
