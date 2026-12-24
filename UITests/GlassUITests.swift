import XCTest

final class GlassUITests: XCTestCase {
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
