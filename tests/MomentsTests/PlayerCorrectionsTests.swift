import Capture
import XCTest
@testable import Moments

final class PlayerCorrectionsTests: XCTestCase {
    private func moment(_ name: String, number: Int?) -> SavedMoment {
        SavedMoment(index: 0, fileName: name, mediaTime: 0, candidateTime: 0, wallTime: "", reason: "jump", score: 1,
                    roiName: nil, region: nil, width: 1, height: 1, bytes: 1,
                    tags: ["jump"] + (number.map { [RosterPlayer.tag($0)] } ?? []))
    }

    func testCorrectionMovesMomentToAnotherPlayerAndKeepsOtherTags() {
        var c = PlayerCorrections()
        c.set(12, for: "0003_x.heic")
        let out = c.apply([moment("0003_x.heic", number: 7), moment("0004_x.heic", number: 7)])
        XCTAssertEqual(out.map(\.jerseyNumber), [12, 7])
        XCTAssertTrue(out[0].tags.contains("jump"))
    }

    func testNobodyRemovesThePlayer() {
        var c = PlayerCorrections()
        c.set(nil, for: "0003_x.heic")
        XCTAssertNil(c.apply([moment("0003_x.heic", number: 7)])[0].jerseyNumber)
    }

    func testPhotoClipAndFullShareTheStem() {
        XCTAssertEqual(PlayerCorrections.stem("0003_x.heic"), PlayerCorrections.stem("0003_x.mov"))
        XCTAssertEqual(PlayerCorrections.stem("0003_x_full.heic"), "0003_x")
    }

    func testSaveAndLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var c = PlayerCorrections()
        c.set(5, for: "a.heic")
        try c.save(to: dir)
        XCTAssertEqual(PlayerCorrections.load(from: dir), c)
        XCTAssertEqual(PlayerCorrections.load(from: dir.appendingPathComponent("none")), PlayerCorrections())
    }
}
