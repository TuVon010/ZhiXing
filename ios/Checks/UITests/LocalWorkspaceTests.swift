import XCTest

final class LocalWorkspaceTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor func testCreateAndRestoreLocalRecordsWithoutPairing() {
        let app = XCUIApplication()
        let unique = UUID().uuidString.prefix(8).lowercased()
        let address = "qa-\(unique)@example.com"
        app.launch()
        XCTAssertTrue(app.staticTexts["本机空间"].waitForExistence(timeout: 8), "Use a dedicated simulator that has not paired with a sync service.")
        app.buttons["today.addTodo"].tap()
        let titleField = app.textFields["item.title"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 4))
        // Use ASCII for simulator keyboard input on every host locale.
        titleField.tap()
        let testTitle = "Local \(unique)"
        titleField.typeText(testTitle)
        app.buttons["item.save"].tap()
        XCTAssertTrue(app.staticTexts[testTitle].waitForExistence(timeout: 5))

        app.buttons["tab.envelope"].tap()
        XCTAssertTrue(app.navigationBars["邮件"].exists)
        app.buttons["tab.calendar"].tap()
        XCTAssertTrue(app.navigationBars["日历"].exists)
        app.buttons["tab.magnifyingglass"].tap()
        XCTAssertTrue(app.textFields["mailSearch.query"].exists)
        app.buttons["tab.gearshape"].tap()
        XCTAssertTrue(app.buttons["settings.addMailbox"].waitForExistence(timeout: 4))
        app.buttons["settings.addMailbox"].tap()
        enter(address, into: app.textFields["mailbox.address"])
        enter("imap.example.com", into: app.textFields["mailbox.imapHost"])
        let smtp = app.textFields["mailbox.smtpHost"]
        if !smtp.isHittable { app.swipeUp() }
        enter("smtp.example.com", into: smtp)
        app.buttons["mailbox.save"].tap()
        XCTAssertTrue(app.navigationBars["编辑邮箱"].waitForExistence(timeout: 4))
        app.buttons["完成"].tap()
        XCTAssertTrue(app.staticTexts[address].waitForExistence(timeout: 4))

        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts[testTitle].waitForExistence(timeout: 6))
        app.staticTexts[testTitle].tap()
        XCTAssertTrue(app.buttons["标为完成"].waitForExistence(timeout: 4))
        app.buttons["标为完成"].tap()
        XCTAssertEqual(app.staticTexts["item.status"].label, "已完成")
        app.buttons["tab.gearshape"].tap()
        XCTAssertTrue(app.staticTexts[address].waitForExistence(timeout: 4))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "本机设置"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testSyntheticInboxAndGroundedAnswer() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ZHIXING_LOOPBACK"] == "1", "Run with the loopback fixture and a dedicated simulator.")
        let app = XCUIApplication()
        let address = "probe-\(UUID().uuidString.prefix(8).lowercased())@example.com"
        app.launch()
        app.buttons["tab.gearshape"].tap()
        app.buttons["settings.addMailbox"].tap()
        enter(address, into: app.textFields["mailbox.address"])
        enter("fixture-password", into: app.secureTextFields["mailbox.password"])
        enter("127.0.0.1", into: app.textFields["mailbox.imapHost"])
        let port = app.textFields["mailbox.imapPort"]
        if !port.isHittable { app.swipeUp() }
        port.tap()
        port.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "11993")
        let smtp = app.textFields["mailbox.smtpHost"]
        if !smtp.isHittable { app.swipeUp() }
        enter("smtp.example.com", into: smtp)
        let connect = app.buttons["mailbox.connect"]
        if !connect.isHittable { app.swipeUp() }
        connect.tap()
        let authorized = app.staticTexts["本机已授权"].firstMatch
        if !authorized.waitForExistence(timeout: 15) {
            let report = app.staticTexts["mailbox.error"]
            XCTFail(report.exists ? report.label : "Expected the device authorization badge after receiving mail.")
        }
        app.buttons["完成"].tap()

        app.buttons["tab.envelope"].tap()
        XCTAssertTrue(app.staticTexts["Unrelated invoice"].waitForExistence(timeout: 6))
        let review = app.staticTexts["Project review slot"].firstMatch
        XCTAssertTrue(review.exists)
        review.tap()
        XCTAssertTrue(app.staticTexts["The review starts at 15:30 in Room A."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["等待对方回复"].exists)

        app.buttons["tab.gearshape"].tap()
        let model = app.descendants(matching: .any)["settings.model"].firstMatch
        if !model.isHittable { app.swipeUp() }
        model.tap()
        enter("https://127.0.0.1:18443/v1", into: app.textFields["model.url"])
        enter("fixture-model", into: app.textFields["model.name"])
        enter("fixture-key", into: app.secureTextFields["model.key"])
        let save = app.buttons["model.save"]
        if !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(app.staticTexts["已保存。邮件问答和感知需要在页面中手动发起。"].waitForExistence(timeout: 5))
        app.buttons["tab.magnifyingglass"].tap()
        enter("review slot", into: app.textFields["mailSearch.query"])
        let result = app.buttons["选择Project review slot作为依据"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        let question = app.textViews["mailSearch.question"].exists ? app.textViews["mailSearch.question"] : app.textFields["mailSearch.question"]
        if !question.isHittable { app.swipeUp() }
        enter("When is the review?", into: question)
        let ask = app.buttons["mailSearch.ask"]
        if !ask.isHittable { app.swipeUp() }
        ask.tap()
        app.buttons["发送并问答"].tap()
        XCTAssertTrue(app.staticTexts["mailSearch.answer"].waitForExistence(timeout: 12))
        XCTAssertEqual(app.staticTexts["mailSearch.answer"].label, "15:30 in Room A.")
        XCTAssertTrue(app.staticTexts["The review starts at 15:30"].exists)
    }

    @MainActor private func enter(_ value: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        XCTAssertTrue(field.isHittable)
        field.tap()
        field.typeText(value)
    }
}
