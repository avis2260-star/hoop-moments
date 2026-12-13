import Foundation
import Trigger

/// Before the game, on the setup screen: which people wear our shirt colour (green) or not (grey), and
/// which roster numbers the camera has managed to read on our shirts — so the parent knows the
/// identification works before kick-off, not after the game.
public final class SetupCheck {
    public struct Person: Equatable, Sendable {
        public var box: BoundingBox
        /// nil = the shirt could not be sampled (no pose / too small).
        public var team: Bool?
        public var number: Int?
    }

    public let window: TimeInterval
    public var maxTeamDistance = 22.0
    public var minNumberConfidence = 0.5
    /// Number reads per analysed frame (each costs a text-recognition pass).
    public var readsPerFrame = 2
    private let target: LabColor?
    private let opponent: LabColor?
    private var sightings: [Int: TimeInterval] = [:]
    private var nextRead = 0

    public init(settings: MomentSettings, window: TimeInterval = 45) {
        self.window = window
        target = LabColor(hex: settings.subject.color)
        opponent = settings.opponentColor.flatMap(LabColor.init(hex:))
    }

    /// Same rule as the game engine: close to our colour, and not closer to the opponent's.
    public func isTeam(_ lab: LabColor) -> Bool {
        guard let target else { return false }
        let d = lab.teamDistance(to: target)
        if let opponent, lab.teamDistance(to: opponent) < d { return false }
        return d <= maxTeamDistance
    }

    /// One preview frame: classify every person, read numbers on a few of ours (taking turns between frames).
    public func analyse(_ image: ImageFrame, people: [PersonObservation], at t: TimeInterval,
                       reader: JerseyNumberReader?) -> [Person] {
        var result = people.map { p -> Person in
            Person(box: p.box, team: JerseySampler.sample(image, person: p).map(isTeam), number: nil)
        }
        let ours = result.indices.filter { result[$0].team == true }
        if let reader, !ours.isEmpty {
            for k in 0..<min(readsPerFrame, ours.count) {
                let i = ours[(nextRead + k) % ours.count]
                let torso = JerseySampler.torsoQuad(people[i])
                guard !torso.isEmpty else { continue }
                let xs = torso.map(\.x), ys = torso.map(\.y)
                let box = BoundingBox.fromCorners(x1: xs.min()!, y1: ys.min()!, x2: xs.max()!, y2: ys.max()!).expanded(by: 0.35)
                if let read = reader.readNumber(in: image, torso: box), read.confidence >= minNumberConfidence {
                    result[i].number = read.number
                    saw(read.number, at: t)
                }
            }
            nextRead += min(readsPerFrame, ours.count)
        }
        return result
    }

    public func saw(_ number: Int, at t: TimeInterval) {
        sightings[number] = t
    }

    /// Numbers read on our shirts within the window.
    public func seen(at now: TimeInterval) -> Set<Int> {
        Set(sightings.filter { now - $0.value <= window }.keys)
    }

    public func reset() {
        sightings = [:]
        nextRead = 0
    }
}
