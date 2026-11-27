import XCTest

final class UPCPocketUITests: XCTestCase {
    @MainActor
    func testLaunchAndKeepSettingAfterColdStart() throws {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.navigationBars["UPC Pocket"].waitForExistence(timeout: 10))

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
        guard homeShortcut.waitForExistence(timeout: 10) else {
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

        guard tapNavigation(app.buttons["campus-services"].firstMatch),
              tapNavigation(app.buttons["campus-directory"].firstMatch) else { return }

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
    }

    @MainActor
    private func openLearningPlatforms(in app: XCUIApplication) -> Bool {
        guard tapNavigation(app.buttons["campus-services"].firstMatch) else { return false }
        return tapNavigation(app.buttons["learning-platforms"].firstMatch)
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
