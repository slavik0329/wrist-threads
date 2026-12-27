import XCTest

final class WatchUITests: XCTestCase {
    @MainActor
    func testSwipeToSettle() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["WRISTTHREADS_DEMO"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["New Thread"].waitForExistence(timeout: 12))
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Add snooze presets")).firstMatch
        for _ in 0..<3 where !row.exists || !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.swipeLeft()
        let settle = app.buttons["Settle"]
        XCTAssertTrue(settle.waitForExistence(timeout: 3), app.debugDescription)
        settle.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 3), app.debugDescription)
        let settled = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Settled")).firstMatch
        XCTAssertTrue(settled.waitForExistence(timeout: 3), app.debugDescription)
        settled.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 3), app.debugDescription)
    }

    @MainActor
    func testNewThread() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["WRISTTHREADS_DEMO"] = "1"
        app.launch()
        func snap(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        func button(_ text: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        }
        XCTAssertTrue(button("New Thread").waitForExistence(timeout: 12))
        snap("Inbox")
        button("New Thread").tap()
        XCTAssertTrue(button("api-server").waitForExistence(timeout: 5))
        snap("Projects")
        button("api-server").tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Send"].isEnabled)
        snap("Composer")
        button("Model,").tap()
        XCTAssertTrue(button("Sonnet").waitForExistence(timeout: 5), app.debugDescription)
        snap("Models")
        button("Sonnet").tap()
        XCTAssertTrue(button("Model, Sonnet").waitForExistence(timeout: 5), app.debugDescription)
        field.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 6))
        app.typeText("Run tests")
        app.buttons["Done"].tap()
        let send = app.buttons["Send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Local · Full Access"].exists)
        snap("Ready")
        XCTAssertTrue(send.isEnabled)
        XCTAssertTrue(send.isHittable)
        send.tap()
        XCTAssertTrue(app.buttons["Thread actions"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Run tests"].exists)
        snap("Thread")
    }
}
