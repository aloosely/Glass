import XCTest

final class GlassUITests: XCTestCase {
  #if targetEnvironment(simulator)
    func testRepeatedSessionPanelScrolling() {
      let app = XCUIApplication()
      app.launchArguments = ["-GlassSettingsProbe", "-hideSessionShortcut", "NO"]
      app.launch()
      let handle = app.buttons["Session settings"]
      let done = app.buttons["Done"]
      for _ in 0..<5 {
        guard handle.waitForExistence(timeout: 10) else { return XCTFail("No settings control") }
        handle.tap()
        guard done.waitForExistence(timeout: 4) else { return XCTFail("Panel did not open") }
        let list = app.descendants(matching: .any)["settingsList"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 3))
        list.swipeUp()
        list.swipeDown()
        XCTAssertEqual(app.sheets.count, 0)
        XCTAssertEqual(app.state, .runningForeground)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 3))
      }
    }
  #endif

  func testDiscoveryAndOptions() {
    let app = XCUIApplication()
    app.launch()
    let heading = app.staticTexts["Glass"]
    XCTAssertTrue(heading.waitForExistence(timeout: 20))
    let options = app.buttons["Connection options"]
    XCTAssertTrue(options.waitForExistence(timeout: 10))
    options.tap()
    let refresh = app.buttons["Refresh"]
    XCTAssertTrue(refresh.waitForExistence(timeout: 5))
    refresh.tap()
    XCTAssertTrue(heading.exists)
    XCTAssertFalse(app.buttons["Disconnect"].exists)
  }
}
