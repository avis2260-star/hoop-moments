import Capture
import Foundation
import XCTest
@testable import Moments
import Trigger

final class MomentScorerTests: XCTestCase {
    private func history(_ make: (Int) -> PersonObservation, count: Int = 10) -> [TrackSample] {
        (0..<count).map { i in
            let p = make(i)
            return TrackSample(t: Double(i) * 0.1, box: p.box, ankleY: p.ankleY, hipY: p.hipY)
        }
    }

    private func score(_ p: PersonObservation, t: Double, _ h: [TrackSample], kinds: Set<MomentSettings.Kind> = Set(MomentSettings.Kind.allCases)) -> MomentScore {
        MomentScorer.score(p, at: t, history: h, others: [], kinds: kinds, frameWidth: 960, frameHeight: 540, sourceHeight: 2160)
    }

    func testJumpVersusStanding() {
        let h = history { _ in person(x: 300) }
        let jump = score(person(x: 300, lift: 40), t: 1.0, h)
        let stand = score(person(x: 300), t: 1.0, h)
        XCTAssertGreaterThan(jump.cues.jump, 0.8)
        XCTAssertEqual(stand.cues.jump, 0)
        XCTAssertEqual(jump.leadingKind, .jump)
        XCTAssertGreaterThan(jump.score, 0.5)
        XCTAssertLessThan(stand.score, 0.05)
    }

    func testRunningAwayFromCameraIsNotAJump() {
        // feet move up the image but the player gets smaller
        let make = { (i: Int) in person(x: 300, top: 100 - 3 * Double(i), h: 200 - 5 * Double(i)) }
        let h = history(make)
        XCTAssertLessThan(score(make(10), t: 1.0, h).cues.jump, 0.3)
    }

    func testArmsUpAndSpeed() {
        let still = history { _ in person(x: 300) }
        XCTAssertGreaterThan(score(person(x: 300, armsUp: true), t: 1.0, still).cues.armsUp, 0.6)
        let running = history { i in person(x: 100 + Double(i) * 60) }  // 3 body heights per second
        XCTAssertGreaterThan(score(person(x: 700), t: 1.0, running).cues.speed, 0.5)
    }

    func testDisabledKindsDoNotScore() {
        let h = history { _ in person(x: 300) }
        let s = score(person(x: 300, armsUp: true), t: 1.0, h, kinds: [.jump])
        XCTAssertGreaterThan(s.cues.armsUp, 0.6, "cue is measured")
        XCTAssertEqual(s.score, 0, "but does not count")
    }

    func testSmallOrOccludedPlayersScoreLower() {
        let h = history { _ in person(x: 300) }
        let p = person(x: 300, lift: 30)
        let clear = score(p, t: 1.0, h)
        let blocked = MomentScorer.score(p, at: 1.0, history: h, others: [p.box], kinds: [.jump], frameWidth: 960, frameHeight: 540, sourceHeight: 2160)
        XCTAssertLessThan(blocked.score, clear.score)
        let tiny = MomentScorer.score(p, at: 1.0, history: h, others: [], kinds: [.jump], frameWidth: 960, frameHeight: 540, sourceHeight: 200)
        XCTAssertLessThan(tiny.quality, clear.quality)
    }
}

final class PlayerMomentEngineTests: XCTestCase {
    let orange = "#f05121", blue = "#1f4fa0", cameraOrange = "#753519"

    /// Two players standing; at frames `jumpFrames` both jump. Orange is at x=200, blue at x=600.
    private func run(_ settings: MomentSettings, frames n: Int = 40, jumpFrames: Range<Int> = 20..<24,
                     reader: JerseyNumberReader? = nil, tuning: PlayerMomentEngine.Tuning = .init()) throws -> (PlayerMomentEngine, [MomentCandidate]) {
        var script: [[PersonObservation]] = []
        var images: [ImageFrame] = []
        for i in 0..<n {
            let lift = jumpFrames.contains(i) ? [10.0, 25, 35, 20][(i - jumpFrames.lowerBound) % 4] : 0
            let a = person(x: 200, lift: lift), b = person(x: 600, lift: lift)
            script.append([a, b])
            images.append(frame(people: [(a, cameraOrange), (b, blue)]))
        }
        let engine = try PlayerMomentEngine(settings: settings, detector: ScriptedDetector(script), numberReader: reader, tuning: tuning)
        var out: [MomentCandidate] = []
        for i in 0..<n {
            if let c = try engine.evaluate(analysisFrame(images[i], Double(i) * 0.1)) { out.append(c) }
        }
        return (engine, out)
    }

    func testTeamModeCapturesOnlyTheTeamAtThePeak() throws {
        let (engine, candidates) = try run(MomentSettings(subject: .team(color: orange)))
        XCTAssertEqual(candidates.count, 1, "one candidate per action, only for the orange player")
        let c = try XCTUnwrap(candidates.first)
        XCTAssertEqual(c.timestamp, 2.2, accuracy: 1e-9, "peak of the jump (lift 35 at frame 22)")
        XCTAssertEqual(c.reason, "jump")
        XCTAssertTrue(c.tags.contains("jump"))
        let region = try XCTUnwrap(c.region)
        XCTAssertEqual(region.centerX, 200.0 / 960, accuracy: 0.01, "region is the orange player")
        XCTAssertEqual(engine.trackInfo.count, 2)
        XCTAssertEqual(engine.stats.candidates, 1)
    }

    func testOtherTeamColour() throws {
        let (_, candidates) = try run(MomentSettings(subject: .team(color: blue)))
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(try XCTUnwrap(candidates.first?.region).centerX, 600.0 / 960, accuracy: 0.01)
    }

    func testNoMatchingShirtNoCandidates() throws {
        let (engine, candidates) = try run(MomentSettings(subject: .team(color: "#20a040")))  // green: nobody
        XCTAssertTrue(candidates.isEmpty)
        XCTAssertEqual(engine.stats.subjectObservations, 0)
    }

    func testPlayerModeNeedsTheRightNumber() throws {
        let reader = FixedNumberReader([200: 13, 600: 7])
        let (_, mine) = try run(MomentSettings(subject: .player(color: orange, number: 13)), reader: reader)
        XCTAssertEqual(mine.count, 1)
        XCTAssertGreaterThan(reader.reads, 0)
        XCTAssertLessThan(reader.reads, 10, "number reads are rate-limited")

        let (_, other) = try run(MomentSettings(subject: .player(color: orange, number: 99)), reader: FixedNumberReader([200: 13]))
        XCTAssertTrue(other.isEmpty, "orange player is #13, not #99")
    }

    func testTeamModeWithRosterTagsThePlayer() throws {
        var s = MomentSettings(subject: .team(color: orange))
        s.roster = [RosterPlayer(number: 13, name: "יואב כהן")]
        let reader = FixedNumberReader([200: 13, 600: 7])
        let (_, candidates) = try run(s, reader: reader)
        XCTAssertEqual(candidates.count, 1, "still the whole team")
        XCTAssertTrue(candidates[0].tags.contains("number:13"))
        XCTAssertGreaterThan(reader.reads, 0, "numbers are read in team mode when there is a roster")

        let none = FixedNumberReader([200: 13])
        _ = try run(MomentSettings(subject: .team(color: orange)), reader: none)
        XCTAssertEqual(none.reads, 0, "no roster: no OCR cost")
    }

    func testDisabledKindIgnored() throws {
        var s = MomentSettings(subject: .team(color: orange))
        s.kinds = [.armsUp]
        let (_, candidates) = try run(s)
        XCTAssertTrue(candidates.isEmpty, "only jumps happen, only arms-up wanted")
    }

    func testPacingKeepsTheBudgetForTheWholeGame() throws {
        var s = MomentSettings(subject: .team(color: orange))
        s.photoCount = 1
        s.candidateBudget = 2
        s.expectedMinutes = 60       // 2 per hour -> 1 per 10-minute window
        var tuning = PlayerMomentEngine.Tuning()
        tuning.pacingWindow = 600
        // many jumps in a row, each separated by standing
        var script: [[PersonObservation]] = []
        var images: [ImageFrame] = []
        for i in 0..<200 {
            let lift = (i % 20) >= 12 && (i % 20) < 15 ? 30.0 : 0
            let a = person(x: 200, lift: lift)
            script.append([a])
            images.append(frame(people: [(a, cameraOrange)]))
        }
        let engine = try PlayerMomentEngine(settings: s, detector: ScriptedDetector(script), tuning: tuning)
        var n = 0
        for i in 0..<200 where try engine.evaluate(analysisFrame(images[i], Double(i) * 0.1)) != nil { n += 1 }
        XCTAssertEqual(engine.allowedPerWindow, 1)
        XCTAssertGreaterThanOrEqual(engine.stats.episodes, 9)
        XCTAssertEqual(n, 1, "identical jumps: only the first fits the window budget")
        XCTAssertEqual(engine.stats.pacedOut, engine.stats.episodes - 1)
    }

    func testIntegratesWithCaptureManager() throws {
        final class Capturer: StillCapturer {
            var taken: [MomentCandidate] = []
            func capture(for candidate: MomentCandidate, completion: @escaping (Result<CapturedImage, CaptureError>) -> Void) {
                taken.append(candidate)
                completion(.success(CapturedImage(data: Data([1]), fileExtension: "heic", timestamp: candidate.timestamp, width: 1, height: 1)))
            }
            func cancelPending() {}
        }
        final class Store: MomentStore {
            var saved: [SavedMoment] = []
            var estimatedImageBytes: Int64 { 1 }
            func usableBytes() -> Int64 { 1 << 30 }
            func save(_ image: CapturedImage, for c: MomentCandidate) throws -> SavedMoment {
                let m = SavedMoment(index: saved.count + 1, fileName: "x", mediaTime: image.timestamp, candidateTime: c.timestamp, wallTime: "",
                                    reason: c.reason, score: c.score, roiName: nil, region: c.region, width: 1, height: 1, bytes: 1,
                                    tags: c.tags, subjectID: c.subjectID)
                saved.append(m)
                return m
            }
        }
        let store = Store()
        let manager = CaptureManager(policy: .init(cooldown: 1), capturer: Capturer(), store: store,
                                     storageQueue: ImmediateTaskQueue(), callbackQueue: ImmediateTaskQueue())
        manager.start()
        let a = person(x: 200, lift: 30)
        let script = (0..<30).map { i in [i == 15 ? a : person(x: 200)] }
        let engine = try PlayerMomentEngine(settings: MomentSettings(subject: .team(color: orange)), detector: ScriptedDetector(script))
        for i in 0..<30 {
            manager.process(analysisFrame(frame(people: [(script[i][0], cameraOrange)]), Double(i) * 0.1), with: engine)
        }
        XCTAssertEqual(store.saved.count, 1)
        XCTAssertEqual(store.saved.first?.tags, ["jump"])
        XCTAssertNotNil(store.saved.first?.subjectID)
    }
}

final class GameCuratorTests: XCTestCase {
    func settings(count: Int, output: MomentSettings.Output = .both, number: Int? = nil) -> MomentSettings {
        var s = MomentSettings(subject: number.map { .player(color: "#f05121", number: $0) } ?? .team(color: "#f05121"))
        s.photoCount = count
        s.output = output
        return s
    }

    func testKeepsTheBestRespectingGapAndCount() {
        let moments = [saved(1, t: 10, score: 0.9), saved(2, t: 11, score: 0.95), saved(3, t: 20, score: 0.5),
                       saved(4, t: 30, score: 0.7), saved(5, t: 40, score: 0.4)]
        let plan = GameCurator.plan(moments, settings: settings(count: 3))
        XCTAssertEqual(plan.kept.map(\.index), [2, 3, 4], "1 is within 2.5 s of the better 2; sorted by time")
        XCTAssertEqual(Set(plan.removed.map(\.index)), [1, 5])
    }

    func testSpreadsOverTheGame() {
        // the first 5 minutes are full of great moments
        let early = (0..<100).map { saved($0 + 1, t: Double($0) * 3, score: 0.95, subject: $0) }
        let late = (0..<300).map { saved($0 + 1000, t: 300 + Double($0) * 10, score: 0.5, subject: 1000 + $0) }
        let plan = GameCurator.plan(early + late, settings: settings(count: 40))
        XCTAssertEqual(plan.kept.count, 40)
        XCTAssertEqual(plan.kept.filter { $0.mediaTime < 300 }.count, 10, "cap = ceil(40/11*2.5)")
    }

    func testVarietyOfPlayersInTeamModeOnly() {
        let star = (0..<30).map { saved($0 + 1, t: Double($0) * 5, score: 0.9, subject: 7) }
        let others = (0..<30).map { saved($0 + 100, t: Double($0) * 5 + 2.6, score: 0.5, subject: $0 + 10) }
        let team = GameCurator.plan(star + others, settings: settings(count: 20))
        XCTAssertEqual(team.kept.filter { $0.subjectID == 7 }.count, 6, "max(6, 20/5) per player in team mode")
        let player = GameCurator.plan(star, settings: settings(count: 20, number: 13))
        XCTAssertEqual(player.kept.count, 20)
    }

    func testClipPlanUsesRecordingTimeAndBounds() {
        let moments = [saved(1, t: 101, score: 0.9), saved(2, t: 160, score: 0.8), saved(3, t: 400, score: 0.7)]
        let plan = GameCurator.plan(moments, settings: settings(count: 3), recordingStart: 100, recordingDuration: 61)
        XCTAssertEqual(plan.clips.map(\.momentIndex), [1, 2], "moment 3 is after the recording ended")
        XCTAssertEqual(plan.clips[0].start, 0, "clamped at the recording start")
        XCTAssertEqual(plan.clips[0].duration, 3, accuracy: 1e-9)
        XCTAssertEqual(plan.clips[1].start, 57, accuracy: 1e-9)
        XCTAssertEqual(plan.clips[1].duration, 4, accuracy: 1e-9, "clamped at the recording end")
        XCTAssertEqual(plan.clips[0].fileName, "0001_x.mov")
        XCTAssertTrue(GameCurator.plan(moments, settings: settings(count: 3, output: .photos), recordingStart: 100).clips.isEmpty)
        XCTAssertTrue(GameCurator.plan(moments, settings: settings(count: 3)).clips.isEmpty, "no recording, no clips")
    }

    func testApplyDeletesTheRestAndWritesSelection() throws {
        let fs = MemoryFS()
        let dir = URL(fileURLWithPath: "/virtual/game", isDirectory: true)
        let moments = (1...4).map { saved($0, t: Double($0) * 10, score: Double($0) / 10) }
        for m in moments { try fs.write(Data([1]), to: dir.appendingPathComponent(m.fileName)) }
        let s = settings(count: 2)
        let plan = GameCurator.plan(moments, settings: s, recordingStart: 0)
        let failures = try GameCurator.apply(plan, settings: s, in: dir, fileSystem: fs)
        XCTAssertTrue(failures.isEmpty)
        XCTAssertEqual(fs.names(in: dir), ["0003_x.heic", "0004_x.heic", "selection.json"])
        let json = try JSONSerialization.jsonObject(with: try XCTUnwrap(fs.files[dir.appendingPathComponent("selection.json").path])) as? [String: Any]
        XCTAssertEqual((json?["photos"] as? [Any])?.count, 2)
        XCTAssertEqual((json?["clips"] as? [Any])?.count, 2)
    }

    func testClipsOnlyDeletesAllStillsAndReportsFailures() throws {
        let fs = MemoryFS()
        let dir = URL(fileURLWithPath: "/virtual/game", isDirectory: true)
        let moments = (1...3).map { saved($0, t: Double($0) * 10, score: 0.5) }
        try fs.write(Data([1]), to: dir.appendingPathComponent(moments[0].fileName))  // others already missing
        let s = settings(count: 3, output: .clips)
        let failures = try GameCurator.apply(GameCurator.plan(moments, settings: s, recordingStart: 0), settings: s, in: dir, fileSystem: fs)
        XCTAssertEqual(failures.sorted(), ["0002_x.heic", "0003_x.heic"])
        XCTAssertEqual(fs.names(in: dir), ["selection.json"])
    }
}

final class MemoryFS: FileSystem {
    var files: [String: Data] = [:]
    struct Missing: Error {}
    func availableCapacity(at url: URL) throws -> Int64 { 1 << 40 }
    func createDirectory(at url: URL) throws {}
    func fileExists(at url: URL) -> Bool { files[url.path] != nil }
    func write(_ data: Data, to url: URL) throws { files[url.path] = data }
    func removeItem(at url: URL) throws { if files.removeValue(forKey: url.path) == nil { throw Missing() } }
    func names(in dir: URL) -> [String] {
        files.keys.filter { $0.hasPrefix(dir.path) }.map { ($0 as NSString).lastPathComponent }.sorted()
    }
}
