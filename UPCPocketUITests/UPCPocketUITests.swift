import XCTest

final class UPCPocketUITests: XCTestCase {
    @MainActor
    func testLaunchAndKeepSettingAfterColdStart() throws {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.staticTexts["home-brand"].waitForExistence(timeout: 10))
        for (identifier, title) in [("home-tab", "首页"), ("timetable-tab", "课表"),
                                   ("campus-services", "服务"), ("focus-tab", "专注")] {
            XCTAssertTrue(tabButton(identifier, title: title, in: app).waitForExistence(timeout: 5), "Missing tab: \(title)")
        }

        let homeScreenshot = XCTAttachment(screenshot: app.screenshot())
        homeScreenshot.name = "upc-pocket-home"
        homeScreenshot.lifetime = .keepAlways
        add(homeScreenshot)

        guard openSelfTest(in: app) else { return }

        let build = app.staticTexts["build-number"]
        XCTAssertTrue(build.exists)
        XCTAssertNotNil(build.label.range(of: #"^构建号 [1-9][0-9]*$"#, options: .regularExpression))

        let toggle = app.switches["update-check-toggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let initialValue = try XCTUnwrap(toggle.value as? String)
        guard ["0", "1"].contains(initialValue) else {
            XCTFail("Unexpected accessibility value for the test switch: \(initialValue)")
            return
        }
        let changedValue = initialValue == "0" ? "1" : "0"
        tapSwitch(toggle)
        waitForSwitch(toggle, toShow: changedValue)

        app.terminate()
        app.launch()

        guard openSelfTest(in: app) else { return }
        let restoredToggle = app.switches["update-check-toggle"].firstMatch
        XCTAssertTrue(restoredToggle.waitForExistence(timeout: 10))
        waitForSwitch(restoredToggle, toShow: changedValue)
        if restoredToggle.value as? String != initialValue {
            tapSwitch(restoredToggle)
            waitForSwitch(restoredToggle, toShow: initialValue)
        }
    }

    @MainActor
    func testLearningPlatformPinPersistsAfterColdStart() throws {
        let app = XCUIApplication()
        app.launch()

        guard openLearningPlatforms(in: app) else { return }
        XCTAssertTrue(app.navigationBars["学习平台"].waitForExistence(timeout: 5))

        for identifier in ["zhidao", "weizhen", "yuketang", "ketangpai", "upc", "upc-help"] {
            let link = app.descendants(matching: .any)
                .matching(identifier: "learning-link-\(identifier)").firstMatch
            XCTAssertTrue(reveal(link, in: app), "Missing learning link: \(identifier)")
        }

        let pin = app.switches["pin-learning-platforms"].firstMatch
        guard reveal(pin, in: app, swipingUp: false) else {
            XCTFail("The learning-platform pin switch is missing")
            return
        }
        let initialValue = try XCTUnwrap(pin.value as? String)
        guard ["0", "1"].contains(initialValue) else {
            XCTFail("Unexpected accessibility value for the pin switch: \(initialValue)")
            return
        }

        // Preserve the device's existing preference even if a later assertion fails.
        defer {
            app.terminate()
            app.launch()
            if openLearningPlatforms(in: app) {
                let restoredPin = app.switches["pin-learning-platforms"].firstMatch
                if restoredPin.waitForExistence(timeout: 5) {
                    if restoredPin.value as? String != initialValue {
                        tapSwitch(restoredPin)
                    }
                    waitForSwitch(restoredPin, toShow: initialValue)
                } else {
                    XCTFail("Could not restore the original learning-platform pin preference")
                }
            }
        }

        // Exercise a new saved value even when the service was already pinned.
        if initialValue == "1" {
            tapSwitch(pin)
            waitForSwitch(pin, toShow: "0")
        }
        tapSwitch(pin)
        waitForSwitch(pin, toShow: "1")

        app.terminate()
        app.launch()

        let homeShortcut = app.buttons["pinned-learning-platforms"].firstMatch
        guard reveal(homeShortcut, in: app) else {
            XCTFail("The saved learning-platform shortcut did not return after cold start")
            return
        }
        homeShortcut.tap()
        XCTAssertTrue(app.navigationBars["学习平台"].waitForExistence(timeout: 5))
        let savedPin = app.switches["pin-learning-platforms"].firstMatch
        XCTAssertTrue(savedPin.waitForExistence(timeout: 5))
        waitForSwitch(savedPin, toShow: "1")
    }

    @MainActor
    func testCampusDirectorySearchOpensOfficeDetails() {
        let app = XCUIApplication()
        app.launch()

        guard openServices(in: app),
              tapService("campus-directory", in: app) else { return }

        let search = app.textFields["campus-directory-search"].firstMatch
        guard search.waitForExistence(timeout: 5) else {
            XCTFail("The campus-directory search field is missing")
            return
        }
        search.tap()
        search.typeText("0532-86983086")

        let office = app.buttons["directory-office-admissions-620f0d0a5c"].firstMatch
        guard tapNavigation(office) else { return }
        XCTAssertTrue(app.navigationBars["本科招生办公室"].waitForExistence(timeout: 5))

        // Inspect the local contact action without opening the dialer or a website.
        let phone = app.descendants(matching: .any)
            .matching(identifier: "directory-phone-053286983086").firstMatch
        XCTAssertTrue(reveal(phone, in: app))

        let map = app.buttons["在校园地图查看"].firstMatch
        guard reveal(map, in: app, swipingUp: false) else {
            XCTFail("The admissions office has no campus map action")
            return
        }
        map.tap()
        let destination = app.buttons["campus-map-search"].firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 10))
        XCTAssertTrue(destination.label.contains("行政楼"))
        guard tapNavigation(app.buttons["campus-map-plan"].firstMatch) else { return }
        XCTAssertTrue(app.buttons["开始导航"].firstMatch.waitForExistence(timeout: 12))
    }

    @MainActor
    func testWidgetLinksOpenNativeDestinations() throws {
        let app = XCUIApplication()
        let destinations = [
            ("tasks", app.navigationBars["待办"]),
            ("today", app.staticTexts["today-courses"]),
            ("balance", app.navigationBars["校园卡余额"]),
            ("week", tabButton("timetable-tab", title: "课表", in: app)),
            ("power", app.navigationBars["宿舍电费"])
        ]
        for (kind, destination) in destinations {
            let url = try XCTUnwrap(URL(string: "upcpocket://widget/" + kind))
            app.open(url)
            if kind == "week" {
                XCTAssertTrue(destination.waitForExistence(timeout: 8) && destination.isSelected)
            } else {
                XCTAssertTrue(destination.waitForExistence(timeout: 8), "Widget destination missing: \(kind)")
            }
        }
    }

    @MainActor
    func testGuzhenkouElectricityStaysOnPowerPage() throws {
        let app = XCUIApplication()
        app.open(try XCTUnwrap(URL(string: "upcpocket://widget/power")))
        let powerPage = app.navigationBars["宿舍电费"]
        XCTAssertTrue(powerPage.waitForExistence(timeout: 8))

        let guzhenkou = app.segmentedControls.buttons["古镇口"].firstMatch
        guard tapNavigation(guzhenkou) else { return }
        let embeddedPage = app.staticTexts["power.guzhenkou.page"]
        XCTAssertTrue(embeddedPage.waitForExistence(timeout: 5))
        XCTAssertTrue(powerPage.isHittable)

        let tangdaowan = app.segmentedControls.buttons["唐岛湾"].firstMatch
        guard tapNavigation(tangdaowan) else { return }
        XCTAssertTrue(app.buttons["查询剩余电量"].waitForExistence(timeout: 5))
        XCTAssertFalse(embeddedPage.exists)
        XCTAssertFalse(app.staticTexts["学校电费页面要求先完成微信授权，当前无法直接查询。"].exists)
    }

    @MainActor
    func testTangdaowanRechargeEstimateUsesSchoolPrice() throws {
        let app = XCUIApplication()
        app.open(try XCTUnwrap(URL(string: "upcpocket://widget/power")))
        guard tapNavigation(app.segmentedControls.buttons["唐岛湾"].firstMatch) else { return }
        let preview = app.buttons["power.recharge.preview"].firstMatch
        XCTAssertTrue(reveal(preview, in: app))
        guard tapNavigation(preview) else { return }
        let minimum = app.buttons["power.recharge.amount.30"]
        XCTAssertTrue(reveal(minimum, in: app))
        guard tapNavigation(minimum) else { return }
        let estimate = app.staticTexts["power.recharge.estimate"]
        XCTAssertTrue(reveal(estimate, in: app))
        XCTAssertTrue(estimate.label.contains("54.55"))
    }

    @MainActor
    func testSchoolServiceEntryPoints() {
        let app = XCUIApplication()
        app.launch()
        guard tapNavigation(tabButton("timetable-tab", title: "课表", in: app)) else { return }
        XCTAssertTrue(app.buttons["timetable.connect"].firstMatch.waitForExistence(timeout: 5))
        guard tapNavigation(tabButton("home-tab", title: "首页", in: app)) else { return }
        let card = app.buttons["home-card-balance"].firstMatch
        XCTAssertTrue(reveal(card, in: app))
        guard tapNavigation(card) else { return }
        let entry = app.descendants(matching: .any).matching(identifier: "school-card.open").firstMatch
        guard tapNavigation(entry) else { return }
        let close = app.buttons["school-card.web.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor
    func testCampusAccountConnectionsAreInHomeSettings() {
        let app = XCUIApplication()
        app.launch()

        guard tapNavigation(app.buttons["home-settings"].firstMatch),
              tapNavigation(app.buttons["学校账号"].firstMatch) else { return }
        XCTAssertTrue(app.buttons["school-account.sign-in"].waitForExistence(timeout: 5))
        for service in ["portal", "shiguang", "card"] {
            let connection = app.descendants(matching: .any)
                .matching(identifier: "school-account.connection.\(service)").firstMatch
            XCTAssertTrue(connection.waitForExistence(timeout: 5), "Missing account connection for \(service)")
        }
    }

    @MainActor
    func testHomeSchoolAccountAndGradesEntry() {
        let app = XCUIApplication()
        app.launch()
        guard tapNavigation(app.buttons["home-school-account"].firstMatch) else { return }
        XCTAssertTrue(app.buttons["school-account.sign-in"].waitForExistence(timeout: 5))

        app.terminate()
        app.launch()
        guard openServices(in: app), tapService("campus-service-grades", in: app) else { return }
        XCTAssertTrue(app.navigationBars["成绩与学分"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["grades.sign-in"].exists)
        XCTAssertTrue(app.buttons["打开校方成绩页"].exists)
    }

    @MainActor
    func testClassroomAndLibraryHaveInAppControls() {
        let app = XCUIApplication()
        app.launch()
        let classrooms = app.buttons["home-service-classrooms"].firstMatch
        XCTAssertTrue(reveal(classrooms, in: app))
        classrooms.tap()
        XCTAssertTrue(app.navigationBars["空闲教室"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["上午"].firstMatch.exists)
        let period = app.buttons["第 3 节"].firstMatch
        XCTAssertTrue(reveal(period, in: app))
        period.tap()
        XCTAssertTrue(period.isSelected)
        let query = app.buttons["查询空闲教室"].firstMatch
        XCTAssertTrue(reveal(query, in: app))
        app.terminate()
        app.launch()
        let library = app.buttons["home-service-library"].firstMatch
        XCTAssertTrue(reveal(library, in: app))
        library.tap()
        XCTAssertTrue(app.navigationBars["图书馆"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["座位图与按时段找座"].firstMatch.exists)
        XCTAssertTrue(app.buttons["古镇口东区座位"].firstMatch.exists)
        XCTAssertTrue(app.buttons["求是座位"].firstMatch.exists)
    }

    @MainActor
    func testTasksAndFocusSurviveColdStart() throws {
        let app = XCUIApplication()
        app.launch()
        let title = "Study " + String(UUID().uuidString.prefix(6))
        guard tapNavigation(app.buttons["task.open"].firstMatch),
              tapNavigation(app.buttons["task.add"].firstMatch) else { return }
        let field = app.textFields["task.title"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(title)
        guard tapNavigation(app.buttons["task.save"].firstMatch) else { return }
        let toggle = app.buttons["task.toggle." + title].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))

        app.terminate()
        app.launch()
        guard tapNavigation(app.buttons["task.open"].firstMatch),
              tapNavigation(toggle) else { return }

        app.terminate()
        app.launch()
        guard tapNavigation(tabButton("focus-tab", title: "专注", in: app)),
              tapNavigation(app.buttons["focus.start"].firstMatch) else { return }
        app.terminate()
        app.launch()
        guard tapNavigation(tabButton("focus-tab", title: "专注", in: app)),
              tapNavigation(app.buttons["focus.pause"].firstMatch) else { return }
        XCTAssertTrue(app.buttons["focus.start"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    private func openSelfTest(in app: XCUIApplication) -> Bool {
        guard tapNavigation(app.buttons["home-settings"].firstMatch) else { return false }
        guard reveal(app.switches["update-check-toggle"].firstMatch, in: app) else {
            XCTFail("The persisted update check could not be reached in Settings")
            return false
        }
        return true
    }

    @MainActor
    private func tabButton(_ identifier: String, title: String, in app: XCUIApplication) -> XCUIElement {
        app.tabBars.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", identifier, title)).firstMatch
    }

    @MainActor
    private func openServices(in app: XCUIApplication) -> Bool {
        guard tapNavigation(tabButton("campus-services", title: "服务", in: app)) else { return false }
        let search = app.searchFields["搜索服务"].firstMatch
        guard search.waitForExistence(timeout: 5) else {
            XCTFail("The campus services search field is missing")
            return false
        }
        return true
    }

    @MainActor
    private func tapService(_ identifier: String, in app: XCUIApplication) -> Bool {
        let service = app.buttons[identifier].firstMatch
        guard reveal(service, in: app) else {
            XCTFail("The service is missing: \(identifier)")
            return false
        }
        service.tap()
        return true
    }

    @MainActor
    private func openLearningPlatforms(in app: XCUIApplication) -> Bool {
        openServices(in: app) && tapService("learning-platforms", in: app)
    }

    @MainActor
    private func reveal(
        _ element: XCUIElement, in app: XCUIApplication, swipingUp: Bool = true
    ) -> Bool {
        for attempt in 0..<5 {
            if element.waitForExistence(timeout: 1), element.isHittable { return true }
            guard attempt < 4 else { break }
            if swipingUp {
                app.swipeUp()
            } else {
                app.swipeDown()
            }
        }
        return false
    }

    @MainActor
    private func tapNavigation(
        _ element: XCUIElement,
        file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        guard element.waitForExistence(timeout: 10) else {
            XCTFail("Navigation entry is missing: \(element.identifier)", file: file, line: line)
            return false
        }
        element.tap()
        return true
    }

    @MainActor
    private func tapSwitch(_ toggle: XCUIElement) {
        // SwiftUI can expose the entire row as the switch. Tap the visible control.
        toggle.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
    }

    @MainActor
    private func waitForSwitch(
        _ toggle: XCUIElement, toShow value: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", value),
            object: toggle
        )
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, file: file, line: line)
    }
}
