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
