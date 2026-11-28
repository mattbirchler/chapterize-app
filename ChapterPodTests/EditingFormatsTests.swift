//
//  EditingFormatsTests.swift
//  ChapterPodTests
//
//  How the editors parse and show chapter times and links.
//

import XCTest
@testable import Chapterize

final class EditingFormatsTests: XCTestCase {

    func testTimesParse() {
        XCTAssertEqual(MacTime.parse("83"), 83)
        XCTAssertEqual(MacTime.parse("1:23"), 83)
        XCTAssertEqual(MacTime.parse("1:23.4"), 83.4)
        XCTAssertEqual(MacTime.parse("1:02:03.5"), 3723.5)
        XCTAssertEqual(MacTime.parse(" 0:05 "), 5)
    }

    func testNonsenseTimesAreRejected() {
        XCTAssertNil(MacTime.parse(""))
        XCTAssertNil(MacTime.parse("abc"))
        XCTAssertNil(MacTime.parse("-5"))
        XCTAssertNil(MacTime.parse("1:2:3:4"))
    }

    /// These used to be stored on an episode with no known duration, and
    /// then trapped every time the chapter was shown, including at launch.
    func testInfiniteAndAbsurdTimesAreRejected() {
        XCTAssertNil(MacTime.parse("inf"))
        XCTAssertNil(MacTime.parse("nan"))
        XCTAssertNil(MacTime.parse("1e300"))
        XCTAssertNil(MacTime.parse("99999999999999999999"))
    }

    func testFormattingNeverTraps() {
        XCTAssertEqual(MacTime.format(.infinity), "0:00")
        XCTAssertEqual(MacTime.format(.nan), "0:00")
        XCTAssertEqual(MacTime.format(-3), "0:00")
        _ = MacTime.format(1e300)
    }

    func testTenthsShowOnlyWhenPresent() {
        XCTAssertEqual(MacTime.format(83), "1:23")
        XCTAssertEqual(MacTime.format(83.4), "1:23.4")
        XCTAssertEqual(MacTime.format(83.04), "1:23")
    }

    func testLinksGetHTTPSWhenTheyHaveNoScheme() {
        XCTAssertEqual(MacLink.url(from: "example.com/a")?.absoluteString, "https://example.com/a")
        XCTAssertEqual(MacLink.url(from: "example.com:8080")?.absoluteString, "https://example.com:8080")
        XCTAssertEqual(MacLink.url(from: "http://example.com")?.absoluteString, "http://example.com")
        XCTAssertNil(MacLink.url(from: "   "))
    }

    func testMailAndPhoneLinksKeepTheirScheme() {
        XCTAssertEqual(MacLink.url(from: "mailto:hi@example.com")?.absoluteString, "mailto:hi@example.com")
        XCTAssertEqual(MacLink.url(from: "tel:5551234")?.absoluteString, "tel:5551234")
    }
}
