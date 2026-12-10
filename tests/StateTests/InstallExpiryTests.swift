@testable import AppState
import Foundation
import XCTest

final class InstallExpiryTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Jerusalem")!
        return c
    }()

    private func date(_ d: Int, _ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))!
    }

    func testReadsTheDateFromASignedProfile() throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>AppIDName</key><string>x</string>
        <key>ExpirationDate</key><date>2026-12-17T01:51:00Z</date></dict></plist>
        """
        let profile = Data([0x30, 0x82, 0x1F, 0x00, 0xA0]) + Data(plist.utf8) + Data([0xA0, 0x82, 0x0B, 0x00])  // CMS around it
        let d = try XCTUnwrap(InstallExpiry.expirationDate(profile: profile))
        XCTAssertEqual(d, ISO8601DateFormatter().date(from: "2026-12-17T01:51:00Z"))
        XCTAssertNil(InstallExpiry.expirationDate(profile: Data("no plist here".utf8)))
    }

    func testNotices() {
        let expires = date(17, 3, 51)
        XCTAssertEqual(InstallExpiry.notice(expires: expires, now: date(10, 12), calendar: cal).level, .fine)
        XCTAssertEqual(InstallExpiry.notice(expires: expires, now: date(10, 12), calendar: cal).text, "בתוקף עוד 7 ימים (עד 17.12 03:51)")
        XCTAssertEqual(InstallExpiry.notice(expires: expires, now: date(15, 12), calendar: cal).level, .soon)
        XCTAssertEqual(InstallExpiry.notice(expires: expires, now: date(16, 9), calendar: cal).level, .today)
        XCTAssertTrue(InstallExpiry.notice(expires: expires, now: date(16, 9), calendar: cal).text.contains("03:51"))
        XCTAssertEqual(InstallExpiry.notice(expires: expires, now: date(18, 9), calendar: cal).level, .expired)
        XCTAssertTrue(InstallExpiry.endsWithin(3 * 3600, expires: expires, now: date(17, 1)))
        XCTAssertFalse(InstallExpiry.endsWithin(3 * 3600, expires: expires, now: date(16, 1)))
        XCTAssertFalse(InstallExpiry.endsWithin(3 * 3600, expires: nil))
    }
}
