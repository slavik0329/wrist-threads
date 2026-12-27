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
    private func demo(_ screen: String, failReply: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["WRISTTHREADS_DEMO"] = "1"
        app.launchEnvironment["WRISTTHREADS_SCREEN"] = screen
        if failReply { app.launchEnvironment["WRISTTHREADS_REPLY_FAILURE"] = "1" }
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
        app.buttons["Allow"].tap()
        XCTAssertTrue(app.buttons["Allow"].waitForNonExistence(timeout: 5), app.debugDescription)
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
        XCTAssertTrue(app.textFields["Other answer"].exists, app.debugDescription)
        tap("Schema")
        tap("Data")
        tap("Previous question")
        XCTAssertTrue(app.buttons["Dry run first"].isSelected)
        tap("Next question")
        XCTAssertTrue(app.buttons["Schema"].isSelected)
        XCTAssertTrue(app.buttons["Data"].isSelected)
        tap("Send answers")
        XCTAssertTrue(app.staticTexts["Which checks?"].waitForNonExistence(timeout: 5))
        assertShowingWork(in: app)
        let response = app.staticTexts["Final checks passed."]
        XCTAssertTrue(response.wait(for: \.isHittable, toEqual: true, timeout: 6), app.debugDescription)
    }

    @MainActor
    private func assertShowingWork(in app: XCUIApplication) {
        let title = app.staticTexts["live-work-title"]
        XCTAssertTrue(title.wait(for: \.isHittable, toEqual: true, timeout: 4), app.debugDescription)
        XCTAssertLessThan(title.frame.midY, app.frame.midY, app.debugDescription)
    }

    @MainActor
    private func enterReply(_ message: String, in app: XCUIApplication) {
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 6))
        app.typeText(message)
        app.buttons["Done"].tap()
    }

    @MainActor
    private func compose(_ message: String, in app: XCUIApplication) {
        enterReply(message, in: app)
        if !app.buttons["Steer now"].waitForExistence(timeout: 2) {
            app.buttons["Send"].tap()
        }
        XCTAssertTrue(app.buttons["Steer now"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Queue next"].exists)
    }

    @MainActor
    func testReplyShowsNewActivity() {
        let app = demo("detail")
        enterReply("Run checks", in: app)
        if !app.staticTexts["Sent"].waitForExistence(timeout: 2) {
            app.buttons["Send"].tap()
        }
        XCTAssertTrue(app.staticTexts["Sent"].waitForExistence(timeout: 5), app.debugDescription)
        assertShowingWork(in: app)
    }

    @MainActor
    func testFailedReplyRetainsDraft() {
        let app = demo("composer", failReply: true)
        compose("Try again", in: app)
        app.buttons["Steer now"].tap()
        XCTAssertTrue(app.staticTexts["Phone unavailable"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.textFields.firstMatch.value as? String, "Try again")
        XCTAssertTrue(app.buttons["Send"].isEnabled)
    }

    @MainActor
    func testSteerShowsCurrentActivity() {
        let app = demo("composer")
        compose("Check the layout", in: app)
        app.buttons["Steer now"].tap()
        XCTAssertTrue(app.staticTexts["Steer requested"].waitForExistence(timeout: 5))
        assertShowingWork(in: app)
    }

    @MainActor
    func testQueueAndRemove() {
        let app = demo("composer")
        compose("Run tests", in: app)
        app.buttons["Queue next"].tap()
        XCTAssertTrue(app.staticTexts["Queue requested"].waitForExistence(timeout: 5), app.debugDescription)
        let cancel = app.buttons["Cancel queued reply, Run tests"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), app.debugDescription)
        cancel.tap()
        XCTAssertTrue(app.buttons["Remove"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Remove"].tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testScrollThroughThreadHistory() {
        let app = demo("history")
        func row(_ number: Int) -> XCUIElement { app.staticTexts["Message \(number)"] }
        XCTAssertTrue(row(24).waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(row(24).wait(for: \.isHittable, toEqual: true, timeout: 3), app.debugDescription)
        XCTAssertFalse(row(18).exists)
        var previousPosition: CGFloat?
        for first in [19, 13, 7] {
            for _ in 0..<4 {
                app.swipeDown()
                if row(first - 1).waitForExistence(timeout: 1.5) { break }
            }
            XCTAssertTrue(row(first - 1).waitForExistence(timeout: 3), app.debugDescription)
            XCTAssertTrue(row(first).isHittable, app.debugDescription)
            if let previousPosition {
                XCTAssertEqual(row(first).frame.midY, previousPosition, accuracy: 2)
            }
            previousPosition = row(first).frame.midY
            XCTAssertLessThan(row(first - 1).frame.midY, row(first).frame.midY)
        }
        app.swipeDown()
        XCTAssertTrue(row(1).wait(for: \.isHittable, toEqual: true, timeout: 3), app.debugDescription)
        XCTAssertFalse(app.buttons["Earlier messages"].exists)
        for _ in 0..<6 where !row(24).isHittable { app.swipeUp() }
        XCTAssertTrue(row(24).isHittable, app.debugDescription)
    }

    @MainActor
    func testCrownLoadsEarlierMessages() {
        let app = demo("history")
        XCTAssertTrue(app.staticTexts["Message 24"].wait(for: \.isHittable, toEqual: true, timeout: 12))
        let earlier = app.staticTexts["Message 18"]
        XCTAssertFalse(earlier.exists)
        for _ in 0..<3 {
            XCUIDevice.shared.rotateDigitalCrown(delta: -1)
            if earlier.waitForExistence(timeout: 1.5) { break }
        }
        XCTAssertTrue(earlier.exists, app.debugDescription)
    }

    @MainActor
    func testFinalResponseArrivesWithoutManualRefresh() {
        let app = demo("finishing")
        let result = app.staticTexts["Final checks passed."]
        XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 3), app.debugDescription)
        XCTAssertFalse(app.buttons["Stop"].exists)
    }

    @MainActor
    func testOfflineDoesNotClaimCaughtUpBeforeSync() {
        let app = demo("offline")
        XCTAssertTrue(app.staticTexts["Machine unavailable"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["No sync yet"].exists)
        XCTAssertFalse(app.staticTexts["All caught up"].exists)
        app.buttons["Retry"].tap()
        XCTAssertTrue(app.staticTexts["All caught up"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Machine unavailable"].exists)
    }

    @MainActor
    func testNoProjectThenLastViewed() {
        let app = demo("new")
        let scratch = app.buttons["No Project"]
        XCTAssertTrue(scratch.waitForExistence(timeout: 10), app.debugDescription)
        let recent = app.buttons.matching(NSPredicate(format: "label CONTAINS 'api-server'")).firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertLessThan(scratch.frame.minY, recent.frame.minY)
        XCTAssertTrue(recent.label.contains("Recent"))
        scratch.tap()
        XCTAssertTrue(app.buttons["No Project on MacBook"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["No Project on MacBook"].tap()
        XCTAssertTrue(app.staticTexts["New folder · Full Access"].waitForExistence(timeout: 5), app.debugDescription)
        app.textFields.firstMatch.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 6))
        app.typeText("New idea")
        app.buttons["Done"].tap()
        app.buttons["Send"].tap()
        XCTAssertTrue(app.buttons["Thread actions"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["New idea"].exists)
    }
}

extension WatchUITests {
    @MainActor
    func testImageGallery() {
        let app = demo("images")
        let first = app.buttons["Open image, First"]
        XCTAssertTrue(first.waitForExistence(timeout: 12), app.debugDescription)
        first.tap()
        XCTAssertTrue(app.staticTexts["1 / 2"].waitForExistence(timeout: 4), app.debugDescription)
        app.swipeLeft()
        XCTAssertTrue(app.staticTexts["2 / 2"].waitForExistence(timeout: 4), app.debugDescription)
        app.buttons["Previous image"].tap()
        XCTAssertTrue(app.staticTexts["1 / 2"].waitForExistence(timeout: 3))
        let enlarged = app.images["First"]
        XCTAssertTrue(enlarged.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertEqual(enlarged.value as? String, "100%")
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.45)
        if enlarged.value as? String == "100%" { XCUIDevice.shared.rotateDigitalCrown(delta: -0.45) }
        XCTAssertNotEqual(enlarged.value as? String, "100%")
        enlarged.doubleTap()
        XCTAssertEqual(enlarged.value as? String, "100%")
    }

    @MainActor
    func testImageRetry() {
        let app = demo("image-offline")
        let retry = app.buttons["Retry image, Original"]
        XCTAssertTrue(retry.waitForExistence(timeout: 12), app.debugDescription)
        retry.tap()
        XCTAssertTrue(app.buttons["Open image, Original"].waitForExistence(timeout: 4), app.debugDescription)
        let tools = app.buttons["Tool images (1)"]
        if !tools.isHittable {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(tools.isHittable, app.debugDescription)
        tools.tap()
        XCTAssertTrue(app.buttons["Retry image, Reference"].waitForExistence(timeout: 4), app.debugDescription)
    }
}
