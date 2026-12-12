@testable import AppState
import Foundation
import XCTest

final class RemoteProtocolTests: XCTestCase {
    func testMessagesRoundTrip() throws {
        let all: [RemoteMessage] = [.mark, .pause, .resume, .finish,
                                    .status(RemoteStatus(photos: 12, elapsed: 754, paused: false, battery: 0.62, hot: false, marks: 2))]
        for m in all { XCTAssertEqual(try RemoteMessage.decode(m.encoded()), m) }
    }

    func testOnlyTheRightCodeConnects() {
        XCTAssertTrue(RemoteCode.accepts(Data("4821".utf8), code: "4821"))
        XCTAssertTrue(RemoteCode.accepts(Data(" 4821\n".utf8), code: "4821"))
        XCTAssertFalse(RemoteCode.accepts(Data("4822".utf8), code: "4821"))
        XCTAssertFalse(RemoteCode.accepts(nil, code: "4821"))
        let c = RemoteCode.make()
        XCTAssertEqual(c.count, 4)
        XCTAssertTrue(c.allSatisfy(\.isNumber))
    }
}

final class SwapCommandTests: XCTestCase {
    func testSwapTravelsOverBothRemotes() throws {
        XCTAssertEqual(try RemoteMessage.decode(RemoteMessage.swap.encoded()), .swap)
    }
}
