import CoreGraphics
import XCTest
@testable import FairyCore

final class RecordingAreaTests: XCTestCase {
    private let display = CGRect(x: 0, y: 0, width: 1600, height: 1000)

    func testADragChoosesItsRectangleWhicheverWayItWasDrawn() {
        let down = CGPoint(x: 200, y: 150), up = CGPoint(x: 900, y: 650)
        let expected = CGRect(x: 200, y: 150, width: 700, height: 500)
        XCTAssertEqual(RecordingArea.chosen(from: down, to: up, on: display), expected)
        XCTAssertEqual(RecordingArea.chosen(from: up, to: down, on: display), expected)
    }

    func testAClickMeansTheWholeDisplay() {
        XCTAssertNil(RecordingArea.chosen(from: CGPoint(x: 400, y: 400), to: CGPoint(x: 403, y: 398), on: display))
    }

    func testASliverIsGrownAroundItsMiddle() {
        let area = RecordingArea.chosen(from: CGPoint(x: 500, y: 500), to: CGPoint(x: 520, y: 510), on: display)
        XCTAssertEqual(area?.size, RecordingArea.smallest)
        XCTAssertEqual(area?.midX ?? 0, 510, accuracy: 1)
        XCTAssertEqual(area?.midY ?? 0, 505, accuracy: 1)
    }

    func testAGrownSliverStaysOnTheDisplay() {
        let area = RecordingArea.chosen(from: CGPoint(x: 1590, y: 990), to: CGPoint(x: 1600, y: 1000), on: display)
        XCTAssertEqual(area, CGRect(x: 1440, y: 880, width: 160, height: 120))
    }

    func testADragPastTheEdgeStopsAtTheEdge() {
        let area = RecordingArea.chosen(from: CGPoint(x: 1000, y: 600), to: CGPoint(x: 1900, y: 1400), on: display)
        XCTAssertEqual(area, CGRect(x: 1000, y: 600, width: 600, height: 400))
    }

    func testASecondDisplayKeepsItsOwnCoordinates() {
        let second = CGRect(x: 1600, y: -200, width: 1920, height: 1080)
        let area = RecordingArea.chosen(from: CGPoint(x: 1700, y: 0), to: CGPoint(x: 2500, y: 500), on: second)
        XCTAssertEqual(area, CGRect(x: 1700, y: 0, width: 800, height: 500))
    }

    func testTheVideoHasTheAreasShapeInEvenPixels() {
        XCTAssertEqual(RecordingArea.videoSize(for: CGSize(width: 700, height: 500), scale: 2), CGSize(width: 1400, height: 1000))
        XCTAssertEqual(RecordingArea.videoSize(for: CGSize(width: 333, height: 201), scale: 1), CGSize(width: 334, height: 202))
    }

    func testAVeryLargeAreaIsScaledDownToFit() {
        let size = RecordingArea.videoSize(for: CGSize(width: 3008, height: 1692), scale: 2)
        XCTAssertEqual(size.width, 3840)
        XCTAssertEqual(size.height, 2160)
    }
}
