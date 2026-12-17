/*
 Hypnos UI tests - asking before a download, and the downloads capsule

 Share on a server's video used to fetch the whole file at once. These check the
 sheet that now comes first (size, quality, Cancel starts nothing) and the
 capsule that lists what is downloading. Needs the disposable dev Stash
 (`scripts/dev-stash.sh up`, port 9998) for the Share half; the capsule half
 uses `-UITestDefault transferDemo=1`, two transfers that never finish.
 */

import RAVEUI
import XCTest

@MainActor
final class TransferUITests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    func testCapsuleListsTransfersAndCancelRemovesThem() throws {
        let app = AppLauncher.launch(welcome: .dismissed, defaults: ["transferDemo": "1"])
        let pill = app.anyElement("transfers.pill").require("The downloads capsule", timeout: 20)
        XCTAssertTrue(pill.isHittable, "The capsule is reachable")
        pill.tap()
        _ = app.staticTexts["Demo Film (2026)"].require("The running transfer in the list")
        _ = app.staticTexts["Couldn't reach the server."].require("The failed transfer says why")
        app.buttons["Try Again"].require("Try Again on the failed one").tap()
        XCTAssertTrue(app.staticTexts["Couldn't reach the server."].waitForNonExistence(timeout: 5), "Try Again clears the failure")
        app.buttons["Cancel"].require("Cancel on the running one").tap()
        XCTAssertTrue(app.staticTexts["Demo Film (2026)"].waitForNonExistence(timeout: 5), "Cancel removes the transfer")
    }

    /// The consent sheet: size and quality shown, the best preselected, Cancel starts nothing,
    /// a lower pick then Download starts a transfer that the capsule shows.
    func testOfferSheetAsksFirstAndStartsOnlyOnDownload() throws {
        let app = AppLauncher.launch(welcome: .dismissed, defaults: ["transferDemoOffer": "1"])
        let start = app.buttons["Download and Share"].require("The offer's start button", timeout: 20)
        _ = app.staticTexts["Quality"].require("The quality section")
        _ = app.staticTexts["Original quality"].require("The original, first")
        _ = app.staticTexts["720p · 4 Mbps"].require("A lower level")
        _ = app.staticTexts["4.2 GB"].require("The original's size")
        XCTAssertFalse(app.anyElement("transfers.pill").exists, "Nothing is downloading before the answer")
        app.buttons["Cancel"].require("Cancel").tap()
        XCTAssertTrue(start.waitForNonExistence(timeout: 5), "Cancel closes the offer")
        XCTAssertFalse(app.anyElement("transfers.pill").exists, "Cancel starts nothing")
    }

    func testOfferSheetDownloadStartsTheChosenQualityAndShowsTheCapsule() throws {
        let app = AppLauncher.launch(welcome: .dismissed, defaults: ["transferDemoOffer": "1"])
        let start = app.buttons["Download and Share"].require("The offer's start button", timeout: 20)
        app.staticTexts["720p · 4 Mbps"].require("A lower level").tap()
        start.tap()
        XCTAssertTrue(start.waitForNonExistence(timeout: 5), "Download closes the sheet")
        let pill = app.anyElement("transfers.pill").require("The capsule appears once it starts", timeout: 10)
        pill.tap()
        _ = app.staticTexts["mbps4"].require("The transfer started at the picked level")
    }

    /// Share on a server's video asks before fetching: needs a video window, which the visionOS
    /// simulator doesn't open under XCUITest here (VideoWindowUITests fails the same way, also
    /// before these changes), so it is covered by `-TransferHarness` and by hand.
}
