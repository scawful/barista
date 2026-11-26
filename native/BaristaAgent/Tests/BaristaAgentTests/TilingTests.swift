import AppKit
@testable import barista_agent
import XCTest

final class TilingTests: XCTestCase {
  func testColumnsShareTheAreaEquallyWithGapsBetween() {
    let area = CGRect(x: 10, y: 20, width: 1000, height: 700)
    let frames = ColumnTiler.columns(3, in: area, gap: 5)
    XCTAssertEqual(frames.map(\.width), [330, 330, 330])
    XCTAssertEqual(frames.map(\.minX), [10, 345, 680])
    XCTAssertTrue(frames.allSatisfy { $0.minY == 20 && $0.height == 700 }, "columns run the full height")
    XCTAssertLessThanOrEqual(frames.last!.maxX, area.maxX)
    XCTAssertEqual(ColumnTiler.columns(1, in: area, gap: 5), [area])
    XCTAssertEqual(ColumnTiler.columns(0, in: area, gap: 5), [])
  }

  func testTheAreaKeepsClearOfTheBarTheMenuBarAndPadding() {
    let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let padding = NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2)
    // The menu bar hidden: the 28-point bar is what keeps the top clear.
    XCTAssertEqual(ColumnTiler.area(frame: screen, visible: screen, bar: (28, 0), padding: padding),
                   CGRect(x: 2, y: 2, width: 1916, height: 1048))
    // A taller menu bar wins over a shorter bar.
    let visible = CGRect(x: 0, y: 0, width: 1920, height: 1043)
    XCTAssertEqual(ColumnTiler.area(frame: screen, visible: visible, bar: (28, 0), padding: padding).maxY, 1041)
  }

  func testExternalBarValuesApplyToTheScreensTheyName() {
    XCTAssertTrue(ColumnTiler.bar("all:28:0\n", isMain: false) == (28, 0))
    XCTAssertTrue(ColumnTiler.bar("main:32:4", isMain: true) == (32, 4))
    XCTAssertTrue(ColumnTiler.bar("main:32:4", isMain: false) == (0, 0))
    XCTAssertTrue(ColumnTiler.bar("off:28:0", isMain: true) == (0, 0))
    XCTAssertTrue(ColumnTiler.bar("garbage", isMain: true) == (0, 0))
  }
}
