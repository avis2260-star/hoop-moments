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
}
