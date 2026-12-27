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
        XCTAssertEqual(button("Workspace, Current Branch").value as? String, "Full Access")
        snap("Ready")
        XCTAssertTrue(send.isEnabled)
        XCTAssertTrue(send.isHittable)
        send.tap()
        XCTAssertTrue(app.buttons["Thread actions"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Run tests"].exists)
        snap("Thread")
    }
}

extension WatchUITests {
    @MainActor
    func testThinkingAndWorkspace() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["WRISTTHREADS_DEMO"] = "1"
        app.launchEnvironment["WRISTTHREADS_SCREEN"] = "new"
        app.launchEnvironment["WRISTTHREADS_LARGE_CATALOG"] = "1"
        app.launch()
        func button(_ label: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        }
        func tap(_ label: String) {
            let item = button(label)
            XCTAssertTrue(item.waitForExistence(timeout: 10), app.debugDescription)
            if !item.isHittable { app.swipeUp() }
            item.tap()
        }
        tap("api-server")
        tap("Model,")
        XCTAssertTrue(button("Find model").waitForExistence(timeout: 5))
        tap("Thinking,")
        app.swipeUp()
        tap("High")
        XCTAssertTrue(button("Model, Opus 4.6 · High").waitForExistence(timeout: 5), app.debugDescription)
        tap("Workspace, Current Branch")
        tap("New Worktree")
        XCTAssertTrue(button("Workspace, New Worktree").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(button("Workspace, New Worktree").value as? String, "Full Access")
        XCTAssertTrue(button("Model, Opus 4.6 · High").exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Workspace and effort"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

extension WatchUITests {
    @MainActor
    private func demo(_ screen: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["WRISTTHREADS_DEMO"] = "1"
        app.launchEnvironment["WRISTTHREADS_SCREEN"] = screen
        app.launchEnvironment["WRISTTHREADS_REPLY_FAILURE"] = "1"
        app.launch()
        return app
    }

    @MainActor
    private func reveal(_ item: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 where !item.exists || !item.isHittable { app.swipeUp() }
        XCTAssertTrue(item.waitForExistence(timeout: 3), app.debugDescription)
    }

    @MainActor
    func testApprovalDetails() {
        let app = demo("deck")
        XCTAssertTrue(app.staticTexts["caddy reload --config /etc/Caddyfile"].waitForExistence(timeout: 10), app.debugDescription)
        reveal(app.staticTexts["Reload reverse proxy configuration."], in: app)
        reveal(app.staticTexts["Changes live traffic."], in: app)
        reveal(app.buttons["Allow"], in: app)
        XCTAssertTrue(app.buttons["Decline"].exists)
    }

    @MainActor
    func testGroupedQuestions() {
        let app = demo("questions")
        XCTAssertTrue(app.staticTexts["Run migration now?"].waitForExistence(timeout: 10), app.debugDescription)
        func tap(_ name: String) {
            let item = app.buttons[name]
            XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
            item.tap()
        }
        tap("Dry run first")
        tap("Next question")
        XCTAssertTrue(app.staticTexts["Which checks?"].waitForExistence(timeout: 5))
        tap("Schema")
        tap("Data")
        tap("Previous question")
        XCTAssertTrue(app.buttons["Dry run first"].isSelected)
        tap("Next question")
        XCTAssertTrue(app.buttons["Schema"].isSelected)
        XCTAssertTrue(app.buttons["Data"].isSelected)
        tap("Send answers")
        XCTAssertTrue(app.staticTexts["Which checks?"].waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testFailedReplyRetainsDraft() {
        let app = demo("composer")
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 6))
        app.typeText("Try again")
        app.buttons["Done"].tap()
        if !app.staticTexts["Phone unavailable"].waitForExistence(timeout: 2) {
            app.buttons["Send"].tap()
        }
        XCTAssertTrue(app.staticTexts["Phone unavailable"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(field.value as? String, "Try again")
        XCTAssertTrue(app.buttons["Send"].isEnabled)
    }
}
