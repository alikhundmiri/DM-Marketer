import XCTest

/// Walks first-run onboarding end to end on a fresh install. Set SNAPSHOT_DIR to save screenshots.
final class OnboardingWalkthroughTests: XCTestCase {

    @MainActor
    func testTypeToCardToHome() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let appTile = app.buttons["An app"]
        guard appTile.waitForExistence(timeout: 10) else {
            throw XCTSkip("Not on first run (already onboarded, or no Apple Intelligence).")
        }
        snap("1-kind")
        appTile.tap()

        XCTAssertTrue(app.staticTexts["Tell me about it"].waitForExistence(timeout: 5))
        snap("2-tell")
        app.buttons["Type it instead"].tap()

        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("so it's called Invoicely, an iPhone app for freelancers who hate chasing invoices. you snap a photo of the job and it writes the invoice, sends reminders until you get paid. 4.99 a month, free for the first 3 invoices. built it because I lost 2k to a client who ghosted me. https://invoicely.app")
        snap("2a-typed")
        app.navigationBars.buttons["Done"].tap()
        sleep(2)
        snap("2b-squeezing")

        // Apple Intelligence squeezes it into a card.
        let review = app.staticTexts["Here's what I'll use"].waitForExistence(timeout: 90)
        if !review { snap("2c-stuck") }
        XCTAssertTrue(review)
        snap("3-review")
        app.buttons["Looks good"].tap()

        XCTAssertTrue(app.staticTexts["You're set"].waitForExistence(timeout: 5))
        snap("4-done")
        app.buttons["Start"].tap()

        XCTAssertTrue(app.navigationBars["What you promote"].waitForExistence(timeout: 5))
        snap("5-home")
    }

    /// The yap button must record, transcribe and stop without crashing (silence is fine).
    @MainActor
    func testVoiceRecordsAndStops() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let appTile = app.buttons["An app"]
        guard appTile.waitForExistence(timeout: 10) else { throw XCTSkip("Not on first run.") }
        appTile.tap()

        let talk = app.buttons["Start talking"]
        XCTAssertTrue(talk.waitForExistence(timeout: 5))
        talk.tap()
        // Mic and speech permission alerts belong to SpringBoard.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<2 {
            let allow = springboard.alerts.buttons.matching(NSPredicate(format: "label IN {'Allow', 'OK'}")).firstMatch
            if allow.waitForExistence(timeout: 4) { allow.tap() }
        }
        sleep(2)
        snap("v0-preparing")
        let stop = app.buttons["Stop recording"]
        let started = stop.waitForExistence(timeout: 240)   // first run downloads the speech model
        snap("v1-recording")
        if !started {
            let error = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Voice' OR label CONTAINS 'microphone'")).firstMatch
            XCTFail("Recording never started. On screen: \(error.exists ? error.label : "nothing")")
            return
        }
        sleep(5)
        snap("v2-heard")
        stop.tap()
        sleep(4)
        snap("v3-after")
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func snap(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"] {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }
}
