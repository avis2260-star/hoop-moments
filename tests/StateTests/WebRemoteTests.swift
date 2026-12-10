@testable import AppState
import Foundation
import XCTest

final class WebRemoteTests: XCTestCase {
    private func req(_ line: String) -> HTTPRequest {
        HTTPRequest.parse(Data("\(line) HTTP/1.1\r\nHost: x\r\n\r\n".utf8))!
    }

    func testParsesTheRequestLine() {
        let r = req("POST /cmd?k=4821&c=mark")
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.path, "/cmd")
        XCTAssertEqual(r.query, ["k": "4821", "c": "mark"])
        XCTAssertNil(HTTPRequest.parse(Data("GET / HTTP/1.1\r\nHost".utf8)), "headers not complete yet")
    }

    func testCodeIsRequiredAndCommandsArrive() throws {
        var got: [RemoteMessage] = []
        let s = WebRemoteStatus(status: RemoteStatus(photos: 7, elapsed: 61, paused: false, battery: 0.5, hot: false, marks: 1),
                                court: [[0.1, 0.3], [0.9, 0.3], [1, 1], [0, 1]], hoop: [0.5, 0.3, 0.04])
        let logic = WebRemoteLogic(code: "4821", status: { s }, command: { got.append($0) }, frame: { Data([0xFF, 0xD8]) })
        XCTAssertEqual(logic.handle(req("GET /")).status, 200, "login page")
        XCTAssertEqual(logic.handle(req("GET /status?k=1111")).status, 403)
        XCTAssertTrue(String(decoding: logic.handle(req("GET /?k=1111")).body, as: UTF8.self).contains("קוד שגוי"))
        let page = String(decoding: logic.handle(req("GET /?k=4821")).body, as: UTF8.self)
        XCTAssertTrue(page.contains("dir=rtl") && page.contains("const K='4821'"))
        let status = try JSONDecoder().decode(WebRemoteStatus.self, from: logic.handle(req("GET /status?k=4821")).body)
        XCTAssertEqual(status, s)
        XCTAssertEqual(logic.handle(req("POST /cmd?k=4821&c=mark")).status, 204)
        XCTAssertEqual(logic.handle(req("POST /cmd?k=4821&c=pause")).status, 204)
        XCTAssertEqual(logic.handle(req("POST /cmd?k=4821&c=nope")).status, 404)
        XCTAssertEqual(got, [.mark, .pause])
        XCTAssertFalse(logic.isWatched)
        let jpeg = logic.handle(req("GET /frame.jpg?k=4821"))
        XCTAssertEqual(jpeg.contentType, "image/jpeg")
        XCTAssertTrue(logic.isWatched, "frames are made only while someone watches")
        XCTAssertTrue(String(decoding: jpeg.serialized().prefix(40), as: UTF8.self).hasPrefix("HTTP/1.1 200 OK"))
    }

    func testTenWrongCodesLockForAMinute() {
        var now = 0.0
        let logic = WebRemoteLogic(code: "4821", clock: { now })
        for _ in 0..<10 { _ = logic.handle(req("GET /status?k=0000")) }
        XCTAssertEqual(logic.handle(req("GET /status?k=4821")).status, 429, "even the right code waits")
        now = 61
        XCTAssertNotEqual(logic.handle(req("GET /status?k=4821")).status, 429)
    }
}
