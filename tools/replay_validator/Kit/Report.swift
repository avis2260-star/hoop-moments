import Foundation
import Trigger

public struct ModeSummary: Equatable, Sendable, Encodable {
    public let mode: TriggerMode
    public let frames: Int
    public let duration: Double
    public let captures: Int
    public let capturesByReason: [String: Int]
    public let suppressedByCooldown: Int
    public let detectionsSkippedCooldown: Int
    public let detectorRuns: Int
    public let lightingChanges: Int
    public let maxCapturesPerMinute: Int
    public let minInterval: Double?
    public let msPerFrame: Double
    // ground-truth dependent (nil when not available)
    public var capturesInBreaks: Int?
    public var eventsTotal: Int?
    public var eventsHit: Int?
    public var missedEvents: [Double]?
    public var falseCaptures: Int?
    public var recall: Double?
    public var precision: Double?
}

public enum Report {
    /// Largest number of timestamps inside any half-open window of length `window`.
    public static func maxInWindow(_ times: [Double], window: Double) -> Int {
        let sorted = times.sorted()
        var best = 0, start = 0
        for (end, t) in sorted.enumerated() {
            while t - sorted[start] >= window { start += 1 }
            best = max(best, end - start + 1)
        }
        return best
    }

    public static func summarize(_ result: ModeResult, groundTruth: GroundTruth? = nil) -> ModeSummary {
        let times = result.captureTimes.sorted()
        let intervals = zip(times, times.dropFirst()).map { $1 - $0 }
        let s = result.stats
        var summary = ModeSummary(
            mode: result.mode, frames: result.frames, duration: result.duration, captures: times.count,
            capturesByReason: s.capturesByReason, suppressedByCooldown: s.suppressedByCooldown,
            detectionsSkippedCooldown: s.detectionsSkippedCooldown, detectorRuns: s.detectorRuns,
            lightingChanges: s.lightingChanges, maxCapturesPerMinute: maxInWindow(times, window: 60),
            minInterval: intervals.min(),
            msPerFrame: result.frames > 0 ? 1000 * result.processingSeconds / Double(result.frames) : 0
        )
        guard let gt = groundTruth else { return summary }
        summary.capturesInBreaks = times.filter(gt.inBreak).count
        if !gt.events.isEmpty {
            let hit = gt.events.filter { e in times.contains { gt.eventMatches(e, capture: $0) } }
            let falseCaptures = times.filter { t in !gt.events.contains { gt.eventMatches($0, capture: t) } }.count
            summary.eventsTotal = gt.events.count
            summary.eventsHit = hit.count
            summary.missedEvents = gt.events.filter { !hit.contains($0) }
            summary.falseCaptures = falseCaptures
            summary.recall = Double(hit.count) / Double(gt.events.count)
            summary.precision = times.isEmpty ? nil : Double(times.count - falseCaptures) / Double(times.count)
        }
        return summary
    }

    static func fmt(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "-" }
    static func fmt(_ v: Int?) -> String { v.map(String.init) ?? "-" }

    static func pad(_ s: String, _ width: Int, right: Bool = false) -> String {
        let fill = String(repeating: " ", count: max(0, width - s.count))
        return right ? fill + s : s + fill
    }

    public static func format(
        results: [TriggerMode: ModeResult],
        summaries: [TriggerMode: ModeSummary],
        modes: [TriggerMode],
        groundTruth: GroundTruth? = nil,
        cooldownSeconds: Double? = nil,
        showTimeline: Bool = true
    ) -> String {
        guard let first = modes.first, let s0 = summaries[first] else { return "" }
        var lines = ["Replay summary: \(s0.frames) frames, \(String(format: "%.1f", s0.duration)) s, modes: "
            + modes.map(\.rawValue).joined(separator: ", ")]
        if let cooldownSeconds { lines.append("cooldown: \(fmt(cooldownSeconds)) s") }
        lines.append("")

        let ss = modes.map { summaries[$0]! }
        var rows: [(String, [String])] = [("captures", ss.map { String($0.captures) })]
        for reason in Set(ss.flatMap { $0.capturesByReason.keys }).sorted() {
            rows.append(("  via \(reason)", ss.map { String($0.capturesByReason[reason] ?? 0) }))
        }
        rows += [
            ("suppressed by cooldown (frames)", ss.map { String($0.suppressedByCooldown) }),
            ("detector runs skipped (cooldown)", ss.map { String($0.detectionsSkippedCooldown) }),
            ("detector runs", ss.map { String($0.detectorRuns) }),
            ("lighting jumps ignored", ss.map { String($0.lightingChanges) }),
            ("max captures / 60 s", ss.map { String($0.maxCapturesPerMinute) }),
            ("min interval between captures (s)", ss.map { fmt($0.minInterval) }),
        ]
        if let gt = groundTruth {
            rows.append(("captures during breaks", ss.map { fmt($0.capturesInBreaks) }))
            if !gt.events.isEmpty {
                rows += [
                    ("events hit", ss.map { "\(fmt($0.eventsHit))/\(fmt($0.eventsTotal))" }),
                    ("false captures", ss.map { fmt($0.falseCaptures) }),
                    ("recall", ss.map { fmt($0.recall) }),
                    ("precision", ss.map { fmt($0.precision) }),
                ]
            }
        }
        rows.append(("avg ms / frame", ss.map { fmt($0.msPerFrame) }))

        let labelW = rows.map(\.0.count).max()! + 2
        let colW = max(12, modes.map { $0.rawValue.count + 2 }.max()!)
        lines.append(pad("metric", labelW) + modes.map { pad($0.rawValue, colW, right: true) }.joined())
        lines.append(String(repeating: "-", count: labelW + colW * modes.count))
        for (label, values) in rows {
            lines.append(pad(label, labelW) + values.map { pad($0, colW, right: true) }.joined())
        }

        if let gt = groundTruth, !gt.breaks.isEmpty {
            lines += ["", "Break flooding check:"]
            for s in ss {
                let n = s.capturesInBreaks ?? 0
                let verdict = n == 0 ? "OK (no captures during breaks)" : "FLOODING: \(n) capture(s) during breaks"
                lines.append("  \(pad(s.mode.rawValue, 14)) \(verdict)")
            }
        }

        if showTimeline {
            lines += ["", "Capture timeline (seconds):"]
            for mode in modes {
                let items = (results[mode]?.captures ?? []).map { "\(String(format: "%.2f", $0.timestamp))[\($0.reason.rawValue)]" }
                lines.append("  \(pad(mode.rawValue, 14)) " + (items.isEmpty ? "(none)" : items.joined(separator: ", ")))
                if let missed = summaries[mode]?.missedEvents, !missed.isEmpty {
                    lines.append("  \(pad("", 14)) missed events: " + missed.map { String(format: "%.2f", $0) }.joined(separator: ", "))
                }
            }
        }
        return lines.joined(separator: "\n")
    }
}
