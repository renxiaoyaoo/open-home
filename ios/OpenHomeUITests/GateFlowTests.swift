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
        openDoor.tap()
        guard app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "小区东门：开门请求已确认")).firstMatch.waitForExistence(timeout: 10) else { XCTFail("Confirmed result must be visible"); return }
        capture(app, "Confirmed opening feedback")
        var failureControl = URLRequest(url: base.appending(path: "fixture/open-result").appending(queryItems: [.init(name: "fail", value: "1")]))
        failureControl.httpMethod = "POST"
        let (_, controlResponse) = try await URLSession.shared.data(for: failureControl)
        XCTAssertEqual((controlResponse as? HTTPURLResponse)?.statusCode, 200)
        openDoor.tap()
        guard app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "小区东门：模拟开门失败")).firstMatch.waitForExistence(timeout: 10) else { XCTFail("Failure must remain visible without success feedback"); return }
        capture(app, "Failed opening feedback")
        failureControl.url = base.appending(path: "fixture/open-result").appending(queryItems: [.init(name: "fail", value: "0")])
        _ = try await URLSession.shared.data(for: failureControl)
        app.buttons["临时通行"].tap()
        XCTAssertTrue(app.navigationBars["配送临时通行"].waitForExistence(timeout: 5))
        struct FixtureDoors: Decodable { struct Door: Decodable { let id: String; let name: String }; let data: [Door] }
        let (doorData, _) = try await URLSession.shared.data(from: base.appending(path: "doors"))
        let fixtureDoors = try JSONDecoder().decode(FixtureDoors.self, from: doorData).data
        for name in ["小区东门", "小区西门", "一单元门"] {
            let id = try XCTUnwrap(fixtureDoors.first(where: { $0.name == name })?.id)
            let toggle = app.switches["guest-door-\(id)"].firstMatch
            guard toggle.waitForExistence(timeout: 3) else { XCTFail("Door selection must be accessible"); return }
            toggle.switches.firstMatch.tap()
            guard app.switches["guest-entrance-\(id)"].waitForExistence(timeout: 3) else { capture(app, "Door selection failure"); XCTFail("Selected door must expose its entrance option"); return }
        }
        for name in ["小区东门", "小区西门"] {
            let id = try XCTUnwrap(fixtureDoors.first(where: { $0.name == name })?.id)
            app.switches["guest-entrance-\(id)"].switches.firstMatch.tap()
        }
        let duration = app.sliders["guest-duration"]
        if !duration.exists { app.swipeUp() }
        XCTAssertTrue(duration.waitForExistence(timeout: 5))
        XCTAssertTrue((duration.value as? String)?.contains("1.5") == true)
        duration.adjust(toNormalizedSliderPosition: 0.75)
        app.buttons["生成通行链接"].tap()
        XCTAssertTrue(app.buttons["分享通行链接"].waitForExistence(timeout: 15))
        capture(app, "Delivery grant created")
        struct FixtureGrant: Decodable { let id: String; let durationMinutes: Int }
        struct FixtureGrants: Decodable { let data: [FixtureGrant] }
        let (firstGrantData, _) = try await URLSession.shared.data(from: base.appending(path: "guest-grants"))
        let firstGrant = try XCTUnwrap(JSONDecoder().decode(FixtureGrants.self, from: firstGrantData).data.first)
        XCTAssertEqual(firstGrant.durationMinutes, 150)
        let regenerate = app.buttons["guest-regenerate-\(firstGrant.id)"]
        for _ in 0..<5 {
            if regenerate.isHittable { break }
            app.swipeUp()
        }
        guard regenerate.isHittable else { capture(app, "Regeneration button not visible"); XCTFail("Created grant must expose regeneration"); return }
        regenerate.tap()
        var newGrant: FixtureGrant?
        for _ in 0..<20 {
            let (data, _) = try await URLSession.shared.data(from: base.appending(path: "guest-grants"))
            newGrant = try JSONDecoder().decode(FixtureGrants.self, from: data).data.first
            if newGrant?.id != firstGrant.id { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertNotEqual(newGrant?.id, firstGrant.id)
        XCTAssertEqual(newGrant?.durationMinutes, 150)
        capture(app, "Regenerated delivery link")
        app.swipeUp()
        let revoke = app.buttons["立即失效"].firstMatch
        XCTAssertTrue(revoke.waitForExistence(timeout: 5)); revoke.tap()
        app.sheets.buttons["立即失效"].tap()
        XCTAssertTrue(app.staticTexts["已撤销"].waitForExistence(timeout: 10))
        app.buttons["审计日志"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["已创建"].waitForExistence(timeout: 5))
        capture(app, "Revoked delivery grant audit")
        app.buttons["完成"].tap()
        for (tab, title) in [("家电", "演示干衣机"), ("门锁", "演示门锁"), ("车辆", "演示车辆")] {
            app.tabBars.buttons[tab].tap()
            guard app.staticTexts[title].waitForExistence(timeout: 15) else { capture(app, "Module fixture failure"); XCTFail("\(tab) must show its resource"); return }
            capture(app, "\(tab) primary state")
        }
        app.tabBars.buttons["门禁"].tap()
        XCTAssertTrue(app.buttons["打开小区东门"].waitForExistence(timeout: 5))
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
