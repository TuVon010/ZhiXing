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
        let fromMail = app.buttons["从邮件新建待办"]
        if !fromMail.isHittable { app.swipeUp() }
        fromMail.tap()
        let task = app.textFields["item.title"]
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        XCTAssertEqual(task.value as? String, "Project review slot")
        app.buttons["item.save"].tap()

        app.buttons["tab.gearshape"].tap()
        let model = app.descendants(matching: .any)["settings.model"].firstMatch
        if !model.isHittable { app.swipeUp() }
        model.tap()
        let endpoint = app.textFields["model.url"]
        if !(endpoint.value as? String ?? "").hasPrefix("https://127.0.0.1:18443/") {
            enter("https://127.0.0.1:18443/v1", into: endpoint)
        }
        let modelName = app.textFields["model.name"]
        if (modelName.value as? String) != "fixture-model" { enter("fixture-model", into: modelName) }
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

    @MainActor func testConfigureDeviceAgenda() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ZHIXING_SYSTEM_TEST"] == "1", "A dedicated simulator is required.")
        let app = XCUIApplication()
        app.launch()
        app.buttons["tab.gearshape"].tap()
        let entry = app.descendants(matching: .any)["settings.deviceAgenda"].firstMatch
        for _ in 0..<3 where !entry.isHittable { app.swipeUp() }
        entry.tap()
        XCTAssertTrue(app.navigationBars["通知与系统联动"].waitForExistence(timeout: 6))
        let turnOn = app.buttons["device.notifications.enable"]
        if turnOn.exists {
            turnOn.tap()
            allowSystemPrompt()
        }
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "已允许")).firstMatch.waitForExistence(timeout: 5))
        let calendar = app.buttons["device.agenda.calendar.enable"]
        if calendar.exists {
            calendar.tap()
            XCTAssertTrue(app.navigationBars["苹果日历"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["device.agenda.confirm"].isEnabled)
            app.buttons["device.agenda.confirm"].tap()
        }
        XCTAssertTrue(app.buttons["暂停苹果日历联动"].waitForExistence(timeout: 5))
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "通知与系统联动"
        capture.lifetime = .keepAlways
        add(capture)
    }

    @MainActor func testConfigureAndCancelAlarm() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ZHIXING_ALARM_TEST"] == "1", "A dedicated iOS 26 simulator is required.")
        let app = XCUIApplication()
        app.launch()
        let title = "Alarm QA " + UUID().uuidString.prefix(6)
        app.buttons["today.addTodo"].tap()
        enter(title, into: app.textFields["item.title"])
        let deadline = app.switches["item.deadline.toggle"]
        deadline.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(deadline.value as? String, "1")
        app.buttons["item.save"].tap()
        let all = app.buttons["全部待办"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.tap()
        let task = app.staticTexts[title]
        for _ in 0..<4 where !task.isHittable { app.swipeUp() }
        task.tap()
        XCTAssertTrue(app.navigationBars["待办详情"].waitForExistence(timeout: 5))
        let edit = app.descendants(matching: .any)["item.reminder.edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(app.navigationBars["事项提醒"].waitForExistence(timeout: 5))
        let alarmChoice = app.buttons["reminder.alarm"]
        XCTAssertTrue(alarmChoice.waitForExistence(timeout: 5))
        alarmChoice.tap()
        app.buttons["reminder.save"].tap()
        allowSystemPrompt()
        XCTAssertTrue(edit.waitForExistence(timeout: 7))
        let alarmScheduled = NSPredicate(format: "label CONTAINS %@ AND NOT label CONTAINS %@", "系统闹钟", "未排定")
        expectation(for: alarmScheduled, evaluatedWith: edit)
        waitForExpectations(timeout: 7)
        app.buttons["标为完成"].tap()
        XCTAssertEqual(app.staticTexts["item.status"].label, "已完成")
        XCTAssertFalse(app.buttons["item.reminder.edit"].exists)
    }

    @MainActor private func allowSystemPrompt() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let dialog = springboard.alerts.firstMatch
        guard dialog.waitForExistence(timeout: 3) else { return }
        for label in ["Allow", "允许"] where dialog.buttons[label].exists { dialog.buttons[label].tap(); return }
    }

    @MainActor private func enter(_ value: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        XCTAssertTrue(field.isHittable)
        field.tap()
        field.typeText(value)
    }
}
