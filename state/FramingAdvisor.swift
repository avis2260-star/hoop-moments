import Foundation
import Moments
import Trigger

/// Live advice while the phone is being set up: are the players big enough for good photos?
/// Fed with the people Vision sees in the preview (heights in camera pixels).
public struct FramingAdvisor {
    public enum Advice: Equatable, Sendable {
        case noPlayers
        /// Players far too small: move closer or zoom in.
        case tooSmall(medianPixels: Int, suggestedLens: MomentSettings.Lens?)
        /// Usable, but more zoom would help.
        case okay(medianPixels: Int, suggestedLens: MomentSettings.Lens?)
        case good(medianPixels: Int)
        /// Most players are outside the marked court.
        case courtMismatch

        public var message: String {
            switch self {
            case .noPlayers:
                return "לא רואים שחקנים בפריים. כוונו את הטלפון לאזור המשחק."
            case let .tooSmall(px, lens):
                return "השחקנים קטנים מדי (\(px) פיקסלים)." + (lens.map { " עברו לזום \($0.rawValue) או התקרבו." } ?? " התקרבו למגרש.")
            case let .okay(px, lens):
                return "גודל השחקנים סביר (\(px) פיקסלים)." + (lens.map { " זום \($0.rawValue) ייתן תמונות טובות יותר." } ?? "")
            case .good:
                return "מצוין: השחקנים גדולים מספיק לתמונות איכותיות."
            case .courtMismatch:
                return "רוב השחקנים מחוץ למגרש שסימנתם. בדקו את הסימון."
            }
        }

        /// 0 = bad, 1 = so-so, 2 = good — for the colour of the meter.
        public var grade: Int {
            switch self {
            case .noPlayers, .tooSmall, .courtMismatch: return 0
            case .okay: return 1
            case .good: return 2
            }
        }
    }

    /// Player height (camera pixels) for a good photo / a usable one.
    public var goodPixels = 250
    public var okayPixels = 150
    private var recent: [(heights: [Double], onCourt: Int, total: Int)] = []
    public var windowFrames = 15

    public init() {}

    /// - Parameters:
    ///   - people: detections in pixels of an image `imageHeight` tall, from a camera `sourceHeight` tall.
    public mutating func add(_ people: [PersonObservation], imageWidth: Int, imageHeight: Int, sourceHeight: Int, court: CourtArea?) {
        let scale = Double(sourceHeight) / Double(max(imageHeight, 1))
        let heights = people.map { $0.box.height * scale }
        let onCourt = people.filter { p in
            court?.contains(Point(x: p.box.centerX / Double(imageWidth), y: p.box.maxY / Double(imageHeight))) ?? true
        }.count
        recent.append((heights, onCourt, people.count))
        if recent.count > windowFrames { recent.removeFirst(recent.count - windowFrames) }
    }

    public func advice(lens: MomentSettings.Lens) -> Advice {
        let all = recent.flatMap(\.heights).sorted()
        guard all.count >= 3 else { return .noPlayers }
        let total = recent.map(\.total).reduce(0, +), onCourt = recent.map(\.onCourt).reduce(0, +)
        if total > 0 && Double(onCourt) < 0.4 * Double(total) { return .courtMismatch }
        // the larger half of the people = the ones on the near half of the court
        let upper = all[(all.count / 2)...]
        let median = Int(upper[upper.startIndex + upper.count / 2].rounded())
        let next = Self.nextLens(after: lens)
        if median >= goodPixels { return .good(medianPixels: median) }
        if median >= okayPixels { return .okay(medianPixels: median, suggestedLens: next) }
        return .tooSmall(medianPixels: median, suggestedLens: next)
    }

    static func nextLens(after lens: MomentSettings.Lens) -> MomentSettings.Lens? {
        switch lens {
        case .wide: return .x2
        case .x2: return .x4
        case .x4: return nil
        }
    }
}
