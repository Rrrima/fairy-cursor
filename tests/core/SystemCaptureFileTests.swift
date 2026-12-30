import XCTest
@testable import FairyCore

final class SystemCaptureFileTests: XCTestCase {
    func testRecordingsAreToldFromScreenshots() {
        XCTAssertTrue(SystemCaptureFile.isRecording("Screen Recording 2026-12-08 at 16.27.41.mov"))
        XCTAssertTrue(SystemCaptureFile.isRecording("clip.MP4"))
        XCTAssertFalse(SystemCaptureFile.isRecording("Screenshot 2026-12-08 at 16.27.41.png"))
        XCTAssertFalse(SystemCaptureFile.isRecording("mov"))
    }

    func testADotNameIsStillBeingWritten() {
        XCTAssertTrue(SystemCaptureFile.isUnfinished(".Screen Recording 2026-12-08 at 16.27.41.mov"))
        XCTAssertFalse(SystemCaptureFile.isUnfinished("Screen Recording 2026-12-08 at 16.27.41.mov"))
    }

    func testAFreeNameIsKept() {
        XCTAssertEqual(SystemCaptureFile.name("a.mov", avoiding: ["b.mov"]), "a.mov")
    }

    func testATakenNameGetsTheNextNumber() {
        XCTAssertEqual(SystemCaptureFile.name("a.mov", avoiding: ["a.mov"]), "a 2.mov")
        XCTAssertEqual(SystemCaptureFile.name("a.mov", avoiding: ["a.mov", "a 2.mov"]), "a 3.mov")
    }

    private let own = "/Users/me/Library/Application Support/Fairy Cursor/Captures"

    func testALocationPickedInTheMeantimeIsANewChoice() {
        XCTAssertTrue(SystemCaptureFile.isNewChoice(current: "/Users/me/Movies", privateFolder: own, remembered: "/Users/me/Desktop"))
        XCTAssertTrue(SystemCaptureFile.isNewChoice(current: "/Users/me/Movies", privateFolder: own, remembered: nil))
    }

    func testTheFairysOwnFolderIsNotAChoice() {
        XCTAssertFalse(SystemCaptureFile.isNewChoice(current: own, privateFolder: own, remembered: "/Users/me/Desktop"))
        XCTAssertFalse(SystemCaptureFile.isNewChoice(current: own + "/", privateFolder: own, remembered: nil))
    }

    func testTheRememberedLocationIsNotNew() {
        XCTAssertFalse(SystemCaptureFile.isNewChoice(current: "/Users/me/Movies/", privateFolder: own, remembered: "/Users/me/Movies"))
        XCTAssertFalse(SystemCaptureFile.isNewChoice(current: nil, privateFolder: own, remembered: "/Users/me/Movies"))
    }
}
