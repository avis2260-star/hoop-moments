import Foundation

/// Optional ground truth for a replay (same JSON format as the Python reference):
///
///     {
///       "events": [6.0, 15.5, 23.0],      // seconds — moments worth a capture
///       "breaks": [[0, 4], [8, 14]],      // seconds — pauses: ideally zero captures
///       "tolerance_before": 1.5,          // a capture up to this long before an event counts
///       "tolerance_after": 1.0            // ... or up to this long after it
///     }
public struct GroundTruth: Equatable, Sendable, Codable {
    public struct Span: Equatable, Sendable {
        public let start: Double
        public let end: Double

        public init(_ start: Double, _ end: Double) throws {
            guard end >= start else { throw GroundTruthError.invalidBreak(start, end) }
            self.start = start
            self.end = end
        }
    }

    public let events: [Double]
    public let breaks: [Span]
    public let toleranceBefore: Double
    public let toleranceAfter: Double

    public init(events: [Double] = [], breaks: [Span] = [], toleranceBefore: Double = 1.5, toleranceAfter: Double = 1.0) throws {
        guard toleranceBefore >= 0, toleranceAfter >= 0 else { throw GroundTruthError.negativeTolerance }
        self.events = events.sorted()
        self.breaks = breaks
        self.toleranceBefore = toleranceBefore
        self.toleranceAfter = toleranceAfter
    }

    public static func load(contentsOf url: URL) throws -> GroundTruth {
        try JSONDecoder().decode(GroundTruth.self, from: Data(contentsOf: url))
    }

    public func eventMatches(_ event: Double, capture: Double) -> Bool {
        event - toleranceBefore <= capture && capture <= event + toleranceAfter
    }

    public func inBreak(_ t: Double) -> Bool {
        breaks.contains { $0.start <= t && t <= $0.end }
    }

    private enum CodingKeys: String, CodingKey {
        case events, breaks
        case toleranceBefore = "tolerance_before"
        case toleranceAfter = "tolerance_after"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawBreaks = try c.decodeIfPresent([[Double]].self, forKey: .breaks) ?? []
        let spans = try rawBreaks.map { pair -> Span in
            guard pair.count == 2 else { throw GroundTruthError.malformedBreak(pair) }
            return try Span(pair[0], pair[1])
        }
        try self.init(
            events: c.decodeIfPresent([Double].self, forKey: .events) ?? [],
            breaks: spans,
            toleranceBefore: c.decodeIfPresent(Double.self, forKey: .toleranceBefore) ?? 1.5,
            toleranceAfter: c.decodeIfPresent(Double.self, forKey: .toleranceAfter) ?? 1.0
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(events, forKey: .events)
        try c.encode(breaks.map { [$0.start, $0.end] }, forKey: .breaks)
        try c.encode(toleranceBefore, forKey: .toleranceBefore)
        try c.encode(toleranceAfter, forKey: .toleranceAfter)
    }
}

public enum GroundTruthError: Error, Equatable {
    case invalidBreak(Double, Double)
    case malformedBreak([Double])
    case negativeTolerance
}
