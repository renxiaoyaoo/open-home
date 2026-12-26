import XCTest

final class GateFlowTests: XCTestCase {
    @MainActor
    func testDeliveryGrantAndOpeningFeedbackInLocalFixture() async throws {
        // Opt-in integration test. Never run real gate actions from a UI test.
        guard let value = ProcessInfo.processInfo.environment["OPENHOME_UI_FIXTURE_URL"],
              let base = URL(string: value), ["localhost", "127.0.0.1"].contains(base.host ?? "") else {
            throw XCTSkip("Set OPENHOME_UI_FIXTURE_URL to an isolated loopback API fixture")
        }
        continueAfterFailure = false
        var resetDryer = URLRequest(url: base.appending(path: "fixture/dryer-state").appending(queryItems: [.init(name: "state", value: "2")]))
        resetDryer.httpMethod = "POST"
        let (_, resetResponse) = try await URLSession.shared.data(for: resetDryer)
        XCTAssertEqual((resetResponse as? HTTPURLResponse)?.statusCode, 200)
        var request = URLRequest(url: base.appending(path: "client/activation-codes"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        let (data, _) = try await URLSession.shared.data(for: request)
        struct Activation: Decodable { struct Value: Decodable { let activationURL: URL; let activationID: String }; let data: Value }
        let activation = try JSONDecoder().decode(Activation.self, from: data)
        let components = URLComponents(url: activation.data.activationURL, resolvingAgainstBaseURL: false)
        let server = components?.queryItems?.first(where: { $0.name == "server" })?.value
        let code = components?.queryItems?.first(where: { $0.name == "code" })?.value
        XCTAssertTrue(["localhost", "127.0.0.1"].contains(URL(string: server ?? "")?.host ?? ""))
        let app = XCUIApplication()
        app.launch()
        guard app.buttons["手动输入"].waitForExistence(timeout: 5) else { XCTFail("Use an unconfigured, isolated simulator for this fixture test"); return }
        app.buttons["手动输入"].tap()
        let address = app.textFields["OpenHome 地址"]
        address.tap()
        address.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        if let existing = address.value as? String, existing.hasPrefix("http") { address.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count)) }
        address.typeText(server ?? "")
        guard address.value as? String == server else { XCTFail("Fixture address must be entered exactly"); return }
        let activationCode = app.textFields["激活码"]
        activationCode.tap(); activationCode.typeText(code ?? "")
        app.buttons["连接"].tap()
        let openDoor = app.buttons["打开小区东门"]
        guard openDoor.waitForExistence(timeout: 20) else { capture(app, "Fixture connection failure"); print(app.debugDescription); XCTFail("Fixture gate resources must load"); return }
        struct Status: Decodable { struct Value: Decodable { let active: Bool }; let data: Value }
        let (statusData, _) = try await URLSession.shared.data(from: base.appending(path: "client/activation-codes").appending(queryItems: [URLQueryItem(name: "id", value: activation.data.activationID)]))
        guard try JSONDecoder().decode(Status.self, from: statusData).data.active == false else { XCTFail("Local fixture activation must be consumed before any opening test"); return }
        // The activity must start from an external running state, before the dryer tab is visited.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        showNotifications(in: app)
        if springboard.buttons["允许"].waitForExistence(timeout: 3) { springboard.buttons["允许"].tap() }
        XCTAssertTrue(springboard.staticTexts["烘干中"].waitForExistence(timeout: 10))
        XCTAssertTrue(springboard.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "预计")).firstMatch.exists)
        let percentages = springboard.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]{1,3}%"))
        XCTAssertTrue(percentages.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(percentages.firstMatch.label, "30%")
        capture(springboard, "Dryer activity percentage on progress bar")
        springboard.staticTexts["混合"].tap()
        XCTAssertTrue(app.tabBars.buttons["家电"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["家电"].isSelected, "Activity tap must select the dryer module")
        var advance = URLRequest(url: base.appending(path: "fixture/dryer-state").appending(queryItems: [.init(name: "state", value: "2"), .init(name: "remaining", value: "30")]))
        advance.httpMethod = "POST"
        _ = try await URLSession.shared.data(for: advance)
        app.terminate(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["家电"].waitForExistence(timeout: 10))
        showNotifications(in: app)
        XCTAssertTrue(springboard.staticTexts["50%"].waitForExistence(timeout: 5))
        capture(springboard, "Dryer activity percentage follows updated state")
        springboard.staticTexts["混合"].tap()
        app.activate()
        app.tabBars.buttons["门禁"].tap()
        openDoor.tap()
        guard app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "已开门")).firstMatch.waitForExistence(timeout: 10) else { XCTFail("Confirmed result must be visible"); return }
        capture(app, "Confirmed opening feedback")
        var failureControl = URLRequest(url: base.appending(path: "fixture/open-result").appending(queryItems: [.init(name: "fail", value: "1")]))
        failureControl.httpMethod = "POST"
        let (_, controlResponse) = try await URLSession.shared.data(for: failureControl)
        XCTAssertEqual((controlResponse as? HTTPURLResponse)?.statusCode, 200)
        openDoor.tap()
        guard app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "模拟开门失败")).firstMatch.waitForExistence(timeout: 10) else { XCTFail("Failure must remain visible without success feedback"); return }
        capture(app, "Failed opening feedback")
        failureControl.url = base.appending(path: "fixture/open-result").appending(queryItems: [.init(name: "fail", value: "0")])
        _ = try await URLSession.shared.data(for: failureControl)
        app.buttons["临时门禁"].tap()
        XCTAssertTrue(app.navigationBars["临时门禁"].waitForExistence(timeout: 5))
        app.buttons["新建临时门禁"].tap()
        XCTAssertTrue(app.navigationBars["新建临时门禁"].waitForExistence(timeout: 5))
        struct FixtureDoors: Decodable { struct Door: Decodable { let id: String; let name: String; let canAggregate: Bool }; let data: [Door] }
        let (doorData, _) = try await URLSession.shared.data(from: base.appending(path: "doors"))
        let fixtureDoors = try JSONDecoder().decode(FixtureDoors.self, from: doorData).data
        for name in ["小区东门", "小区西门", "一单元门"] {
            let door = try XCTUnwrap(fixtureDoors.first(where: { $0.name == name }))
            let selection = app.buttons["guest-door-\(door.id)"]
            try reveal(selection, in: app); selection.tap()
            let stepper = app.steppers["guest-uses-\(door.id)"]
            try reveal(stepper, in: app)
            if name == "小区东门" { stepper.buttons.element(boundBy: 1).tap() }
            if name == "小区西门" { stepper.buttons.element(boundBy: 0).tap() }
            let grouping = app.switches["guest-entrance-\(door.id)"]
            if door.canAggregate {
                try reveal(grouping, in: app)
                grouping.switches.firstMatch.tap()
            } else { XCTAssertFalse(grouping.exists, "Unit doors must not offer aggregation") }
        }
        let duration = app.sliders["guest-duration"]
        try reveal(duration, in: app)
        XCTAssertTrue((duration.value as? String)?.contains("1.5") == true)
        duration.adjust(toNormalizedSliderPosition: 1)
        guard (duration.value as? String)?.contains("3.0") == true else { capture(app, "Duration adjustment failure"); XCTFail("Slider must select 3 hours before creation"); return }
        capture(app, "Temporary gate editor")
        app.buttons["guest-create"].tap()
        XCTAssertTrue(app.staticTexts["已生成"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["分享链接"].exists)
        let resultCopy = app.buttons["guest-result-copy"]
        resultCopy.tap()
        let resultCopied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "已复制"), object: resultCopy)
        await fulfillment(of: [resultCopied], timeout: 5)
        capture(app, "Temporary gate link result")
        struct FixtureGrant: Decodable { struct Door: Decodable { let name: String; let maxUses: Int }; let id: String; let durationMinutes: Int; let doors: [Door] }
        struct FixtureGrants: Decodable { let data: [FixtureGrant] }
        let (firstData, _) = try await URLSession.shared.data(from: base.appending(path: "guest-grants"))
        let first = try XCTUnwrap(JSONDecoder().decode(FixtureGrants.self, from: firstData).data.first)
        XCTAssertEqual(first.durationMinutes, 180)
        XCTAssertEqual(first.doors.first(where: { $0.name == "小区东门" })?.maxUses, 3)
        XCTAssertEqual(first.doors.first(where: { $0.name == "小区西门" })?.maxUses, 1)
        try finishSheet(in: app)
        let copy = app.buttons["guest-copy-\(first.id)"]
        try reveal(copy, in: app); copy.tap()
        let copied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "已复制"), object: copy)
        await fulfillment(of: [copied], timeout: 5)
        let regenerate = app.buttons["guest-regenerate-\(first.id)"]
        try reveal(regenerate, in: app); regenerate.tap()
        XCTAssertTrue(app.staticTexts["已生成"].waitForExistence(timeout: 10))
        let (newData, _) = try await URLSession.shared.data(from: base.appending(path: "guest-grants"))
        let renewed = try XCTUnwrap(JSONDecoder().decode(FixtureGrants.self, from: newData).data.first)
        XCTAssertNotEqual(renewed.id, first.id)
        XCTAssertEqual(renewed.durationMinutes, 180)
        XCTAssertEqual(renewed.doors.first(where: { $0.name == "小区东门" })?.maxUses, 3)
        try finishSheet(in: app)
        let audit = app.descendants(matching: .any).matching(identifier: "guest-audit-\(renewed.id)").firstMatch
        try reveal(audit, in: app); audit.tap()
        XCTAssertTrue(app.staticTexts["已创建"].waitForExistence(timeout: 5))
        let more = app.buttons["guest-more-\(renewed.id)"]
        try reveal(more, in: app); more.tap()
        app.buttons["设为失效"].tap()
        app.buttons["确认失效"].tap()
        XCTAssertTrue(app.staticTexts["已失效"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["已设为失效"].waitForExistence(timeout: 5))
        capture(app, "Temporary gate records and activity")
        try finishSheet(in: app)
        for (tab, title) in [("家电", "演示干衣机"), ("门锁", "演示门锁"), ("车辆", "演示车辆")] {
            app.tabBars.buttons[tab].tap()
            guard app.staticTexts[title].waitForExistence(timeout: 15) else { capture(app, "Module fixture failure"); XCTFail("\(tab) must show its resource"); return }
            capture(app, "\(tab) primary state")
        }
        app.tabBars.buttons["门禁"].tap()
        XCTAssertTrue(app.buttons["打开小区东门"].waitForExistence(timeout: 5))
        struct FixtureDevices: Decodable { struct Device: Decodable { let id: String; let createdAt: Double }; let data: [Device] }
        let (devicesData, _) = try await URLSession.shared.data(from: base.appending(path: "client/devices"))
        let currentDevice = try XCTUnwrap(JSONDecoder().decode(FixtureDevices.self, from: devicesData).data.max(by: { $0.createdAt < $1.createdAt }))
        app.buttons["连接管理"].tap()
        let identity = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "#" + currentDevice.id.suffix(4).uppercased())).firstMatch
        guard identity.waitForExistence(timeout: 5) else { capture(app, "Missing device identity"); print(app.debugDescription); XCTFail("Device identity must be visible in the connection popover"); throw ControlError.unavailable }

        capture(app, "Connection menu compact device identity")
        app.buttons["管理模块"].tap()
        guard app.navigationBars["模块"].waitForExistence(timeout: 5) else { capture(app, "Module sheet presentation failure"); XCTFail("Module management must open within the connection popover"); throw ControlError.unavailable }
        capture(app, "Shared module management")
        try finishSheet(in: app)
        var finish = URLRequest(url: base.appending(path: "fixture/dryer-state").appending(queryItems: [.init(name: "state", value: "6")]))
        finish.httpMethod = "POST"
        let (finishData, _) = try await URLSession.shared.data(for: finish)
        struct DryerControl: Decodable { struct Value: Decodable { let reads: Int }; let data: Value }
        let previousReads = try JSONDecoder().decode(DryerControl.self, from: finishData).data.reads
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["打开小区东门"].waitForExistence(timeout: 15))
        var readBack = false
        for _ in 0..<20 {
            let (data, _) = try await URLSession.shared.data(from: base.appending(path: "fixture/dryer-state"))
            if try JSONDecoder().decode(DryerControl.self, from: data).data.reads > previousReads { readBack = true; break }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(readBack, "Foreground monitoring must read the dryer before its tab opens")
        showNotifications(in: app)
        XCTAssertFalse(springboard.staticTexts["烘干中"].exists, "A completed activity must be removed after app restart")
        capture(springboard, "Finished dryer activity removed")
        XCUIDevice.shared.press(.home); app.activate()
        // Task 710 slice B: account management lives inside the
        // top-right unified menu, not as its own top-bar button.
        app.buttons["连接管理"].tap()
        XCTAssertTrue(app.buttons["账号管理"].waitForExistence(timeout: 5))
        app.buttons["账号管理"].tap()
        XCTAssertTrue(app.navigationBars["账号管理"].waitForExistence(timeout: 5))
        app.buttons["添加账号"].tap()
        XCTAssertTrue(app.textFields["手机号"].exists)
        XCTAssertTrue(app.buttons["登录"].exists)
        XCTAssertGreaterThanOrEqual(app.buttons["登录"].frame.height, 44)
        capture(app, "Account entry controls")
        try finishSheet(in: app)
    }

    @MainActor private func showNotifications(in app: XCUIApplication) {
        app.activate()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.01))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.85)))
    }

    private enum ControlError: Error { case unavailable }
    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) throws {
        guard element.waitForExistence(timeout: 5) else { capture(app, "Missing control"); XCTFail("Expected control must exist"); throw ControlError.unavailable }
        for _ in 0..<10 {
            let visibleNavigation = app.navigationBars.allElementsBoundByIndex.last(where: { $0.isHittable })
            let top = (visibleNavigation?.frame.maxY ?? app.frame.minY) + 8
            let create = app.buttons["guest-create"]
            let bottom = create.exists ? create.frame.minY - 20 : app.frame.maxY - 40
            let target = element.elementType == .stepper ? element.buttons.element(boundBy: 1) : element
            let frame = target.frame
            if target.isHittable && frame.minY >= top && frame.maxY <= bottom { return }
            let scroll = app.scrollViews.allElementsBoundByIndex.last(where: { $0.isHittable }) ?? app
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let delta: CGFloat = frame.minY < top ? 120 : -120
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: delta)))
        }
        capture(app, "Control visibility failure")
        XCTFail("Control must be visible outside navigation and the fixed action bar"); throw ControlError.unavailable
    }
    @MainActor private func finishSheet(in app: XCUIApplication) throws {
        guard let done = app.buttons.matching(identifier: "完成").allElementsBoundByIndex.last(where: { $0.isHittable }) else { XCTFail("Visible completion action required"); throw ControlError.unavailable }
        done.tap()
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
