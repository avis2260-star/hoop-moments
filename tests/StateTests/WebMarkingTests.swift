import AppState
import Moments
import Trigger
import XCTest

final class WebMarkingTests: XCTestCase {
    private func req(_ path: String, _ q: [String: String], method: String = "GET") -> HTTPRequest {
        var comps = URLComponents()
        comps.path = path
        comps.queryItems = q.map { URLQueryItem(name: $0.key, value: $0.value) }
        let data = Data("\(method) \(comps.string!) HTTP/1.1\r\nHost: x\r\n\r\n".utf8)
        return HTTPRequest.parse(data)!
    }

    func testParsesHoopAndScoreRectangles() {
        XCTAssertEqual(WebMarkCommand.parse(["what": "hoop", "x": "0.3", "y": "0.4", "w": "0.035"]),
                       .hoop(HoopMark(center: Point(x: 0.3, y: 0.4), width: 0.035)))
        XCTAssertEqual(WebMarkCommand.parse(["what": "theirs", "x": "0.1", "y": "0.2", "w": "0.05", "h": "0.03"]),
                       .theirs(BoundingBox(x: 0.1, y: 0.2, width: 0.05, height: 0.03)))
        XCTAssertEqual(WebMarkCommand.parse(["what": "clear", "item": "board"]), .clearBoard)
    }

    func testRejectsNonsense() {
        XCTAssertNil(WebMarkCommand.parse(["what": "hoop", "x": "2", "y": "0.4", "w": "0.035"]))
        XCTAssertNil(WebMarkCommand.parse(["what": "ours", "x": "0.9", "y": "0.2", "w": "0.5", "h": "0.03"]))
        XCTAssertNil(WebMarkCommand.parse(["what": "ours", "x": "nan", "y": "0.2", "w": "0.05", "h": "0.03"]))
        XCTAssertNil(WebMarkCommand.parse(["what": "rm"]))
    }

    func testNeedsTheCodeAndAppliesCommands() {
        var applied: [WebMarkCommand] = []
        let logic = WebMarkLogic(code: "1234", marks: { WebMarks(hoop: HoopMark(center: Point(x: 0.5, y: 0.5), width: 0.04)) },
                                 apply: { applied.append($0) })
        XCTAssertEqual(logic.handle(req("/set", ["k": "0000", "what": "clear", "item": "hoop"], method: "POST")).status, 403)
        XCTAssertTrue(applied.isEmpty)
        XCTAssertEqual(logic.handle(req("/set", ["k": "1234", "what": "clear", "item": "hoop"], method: "POST")).status, 204)
        XCTAssertEqual(applied, [.clearHoop])
        XCTAssertEqual(logic.handle(req("/set", ["k": "1234", "what": "ours"], method: "POST")).status, 400)
        let marks = logic.handle(req("/marks", ["k": "1234"]))
        XCTAssertEqual(marks.status, 200)
        XCTAssertEqual(try JSONDecoder().decode(WebMarks.self, from: marks.body).hoop, [0.5, 0.5, 0.04])
        XCTAssertTrue(String(decoding: logic.handle(req("/", ["k": "1234"])).body, as: UTF8.self).contains("ניקוד שלנו"))
    }

    func testCourtCorners() {
        let c = WebMarkCommand.parse(["what": "court", "p": "0.1,0.6;0.9,0.6;0.95,0.95;0.05,0.95"])
        XCTAssertEqual(c, .court(CourtArea(corners: [Point(x: 0.1, y: 0.6), Point(x: 0.9, y: 0.6),
                                                     Point(x: 0.95, y: 0.95), Point(x: 0.05, y: 0.95)])))
        XCTAssertNil(WebMarkCommand.parse(["what": "court", "p": "0.1,0.6;0.9,0.6"]), "needs 3 corners")
        XCTAssertNil(WebMarkCommand.parse(["what": "court", "p": "0.1,0.6;0.9,1.6;0.5,0.9"]), "inside the frame")
        XCTAssertNil(WebMarkCommand.parse(["what": "court", "p": "0.1,0.6;x;0.5,0.9"]))
        XCTAssertEqual(WebMarkCommand.parse(["what": "clear", "item": "court"]), .clearCourt)
        let marks = WebMarks(court: CourtArea(corners: [Point(x: 0, y: 0.5), Point(x: 1, y: 0.5), Point(x: 0.5, y: 1)]))
        XCTAssertEqual(marks.court, [[0, 0.5], [1, 0.5], [0.5, 1]])
    }

    func testLiveStreamNeedsTheCodeAndCountsAsWatching() {
        var now = 100.0
        let logic = WebMarkLogic(code: "1234", frame: { Data([1, 2, 3]) }, clock: { now })
        XCTAssertNil(logic.stream(req("/stream.mjpg", ["k": "9999"])))
        XCTAssertNil(logic.stream(req("/frame.jpg", ["k": "1234"])), "only the stream path streams")
        guard let source = logic.stream(req("/stream.mjpg", ["k": "1234"])) else { return XCTFail("no stream") }
        now = 110
        XCTAssertFalse(logic.isWatched)
        XCTAssertEqual(source(), Data([1, 2, 3]))
        XCTAssertTrue(logic.isWatched, "each pulled frame keeps the encoder running")
        let remote = WebRemoteLogic(code: "4821", frame: { Data([9]) }, clock: { now })
        XCTAssertEqual(remote.stream(req("/stream.mjpg", ["k": "4821"]))?(), Data([9]))
        XCTAssertTrue(String(decoding: remote.handle(req("/", ["k": "4821"])).body, as: UTF8.self).contains("stream.mjpg"))
    }

    func testStartFromThePageNeedsTheCode() {
        var started = 0
        let logic = WebMarkLogic(code: "1234", marks: { WebMarks(trial: true) }, start: { started += 1 })
        XCTAssertEqual(logic.handle(req("/start", ["k": "0000"], method: "POST")).status, 403)
        XCTAssertEqual(logic.handle(req("/start", ["k": "1234"])).status, 404, "a link alone never starts the camera")
        XCTAssertEqual(started, 0)
        XCTAssertEqual(logic.handle(req("/start", ["k": "1234"], method: "POST")).status, 204)
        XCTAssertEqual(started, 1)
        XCTAssertEqual(logic.handle(req("/status", ["k": "1234"])).status, 404, "the page waits for the game remote's status")
        let marks = logic.handle(req("/marks", ["k": "1234"]))
        XCTAssertEqual(try JSONDecoder().decode(WebMarks.self, from: marks.body).trial, true)
        XCTAssertTrue(String(decoding: logic.handle(req("/", ["k": "1234"])).body, as: UTF8.self).contains("התחל צילום"))
    }
}
