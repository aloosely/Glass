import XCTest

final class GlassUITests: XCTestCase {
  #if targetEnvironment(simulator)
    private func workspaceFixture(sidebar: Bool = false) -> XCUIApplication {
      let app = XCUIApplication()
      app.launchArguments = ["-GlassSettingsProbe", "-oneTapClose", "NO"]
      if !sidebar { app.launchArguments.append("-GlassProbeDock") }
      app.launch()
      let choose = app.buttons[sidebar ? "Collapse sidebar" : "Choose a Notes window"]
      XCTAssertTrue(choose.waitForExistence(timeout: 12))
      return app
    }

    func testWorkspaceSwitchBack() {
      let app = workspaceFixture()
      app.buttons["Choose a Notes window"].tap()
      let packing = app.buttons["Packing list"]
      XCTAssertTrue(packing.waitForExistence(timeout: 4))
      XCTAssertEqual(packing.value as? String, "Restore")
      packing.tap()
      XCTAssertTrue(app.buttons["Notes"].waitForExistence(timeout: 4))
      XCTAssertTrue(app.buttons["Notes"].isSelected)
      app.buttons["Switch back"].tap()
      XCTAssertTrue(app.buttons["Photos"].waitForExistence(timeout: 6))
      XCTAssertTrue(app.buttons["Photos"].isSelected)
    }

    func testSidebarWindowPair() {
      let app = workspaceFixture(sidebar: true)
      let buttons = app.buttons
      XCTAssertTrue(buttons["Pacific Coast"].isSelected)
      let origin = buttons["Weekend itinerary"].frame.midY
      buttons["Weekend itinerary"].tap()
      XCTAssertTrue(buttons["Weekend itinerary"].isSelected)
      XCTAssertEqual(buttons["Weekend itinerary"].frame.midY, origin, accuracy: 1)
      buttons["Switch back"].tap()
      XCTAssertTrue(buttons["Pacific Coast"].isSelected)
      buttons["Window overview"].tap()
      XCTAssertTrue(buttons["Pair windows"].waitForExistence(timeout: 5))
      buttons["Pair windows"].tap()
      XCTAssertTrue(buttons["Tile windows"].waitForExistence(timeout: 5))
      XCTAssertFalse(buttons["Tile windows"].isEnabled)
      XCTAssertFalse(buttons["Packing list"].exists)
      buttons["Pacific Coast"].tap()
      buttons["Weekend itinerary"].tap()
      buttons["Swap sides"].tap()
      buttons["Tile windows"].tap()
      let saved = buttons["Open pair, Weekend itinerary and Pacific Coast"]
      XCTAssertTrue(saved.waitForExistence(timeout: 5))
      XCTAssertTrue(saved.isSelected)
      buttons["Coast trail"].tap()
      XCTAssertFalse(saved.isSelected)
      XCTAssertEqual(buttons["Switch back"].value as? String, "Notes + Photos")
      buttons["Switch back"].tap()
      XCTAssertTrue(saved.isSelected)
      buttons["Switch back"].tap()
      XCTAssertTrue(buttons["Coast trail"].isSelected)
      saved.tap()
      XCTAssertTrue(buttons["Weekend itinerary"].isSelected)
      buttons["Collapse sidebar"].tap()
      XCTAssertTrue(buttons["Show sidebar"].waitForExistence(timeout: 5))
      buttons["Show sidebar"].tap()
      XCTAssertTrue(saved.waitForExistence(timeout: 5))
    }

    func testSidebarSwipeStartsPairAndRemovalKeepsBothWindows() {
      let app = workspaceFixture(sidebar: true)
      let buttons = app.buttons
      let coast = buttons["Coast trail"]
      let start = coast.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5))
      let tile = buttons["Tile windows"]
      let end = start.withOffset(CGVector(dx: 165, dy: 2))
      start.press(forDuration: 0.06, thenDragTo: end)
      XCTAssertTrue(tile.waitForExistence(timeout: 6))
      XCTAssertFalse(tile.isEnabled)
      XCTAssertEqual(coast.value as? String, "Left")
      buttons["Cancel"].tap()
      XCTAssertTrue(buttons["Collapse sidebar"].waitForExistence(timeout: 5))
      XCTAssertTrue(buttons["Pacific Coast"].isSelected)
      XCTAssertFalse(buttons["Pair windows"].exists)
      start.press(forDuration: 0.06, thenDragTo: end)
      XCTAssertTrue(tile.waitForExistence(timeout: 6))
      XCTAssertEqual(coast.value as? String, "Left")
      buttons["Pacific Coast"].tap()
      XCTAssertTrue(tile.isEnabled)
      tile.tap()
      let pair = buttons["Open pair, Coast trail and Pacific Coast"]
      XCTAssertTrue(pair.waitForExistence(timeout: 5))
      XCTAssertTrue(pair.isSelected)
      buttons["Session settings"].tap()
      buttons["Apps & windows"].tap()
      let remove = buttons["Remove pair"]
      if !remove.isHittable { app.descendants(matching: .any)["switchingList"].firstMatch.swipeUp() }
      remove.tap()
      XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
      buttons["Done"].tap()
      XCTAssertTrue(coast.waitForExistence(timeout: 5))
      XCTAssertTrue(buttons["Pacific Coast"].exists)
      XCTAssertFalse(pair.exists)
    }

    func testSwitchingSettingsAndHideControls() {
      let app = workspaceFixture()
      let buttons = app.buttons
      buttons["Session settings"].tap()
      buttons["Apps & windows"].tap()
      XCTAssertTrue(buttons["Pair windows"].waitForExistence(timeout: 4))
      buttons["Back to settings"].tap()
      let hide = buttons["Hide controls"]
      if !hide.isHittable { app.descendants(matching: .any)["settingsList"].firstMatch.swipeUp() }
      hide.tap()
      XCTAssertTrue(buttons["Session settings"].waitForNonExistence(timeout: 4))
      XCTAssertFalse(buttons["Quick search"].exists)
    }

    func testWorkspaceSearch() {
      let app = workspaceFixture()
      app.buttons["Quick search"].tap()
      let search = app.textFields["Find an app or window"]
      XCTAssertTrue(search.waitForExistence(timeout: 4))
      search.tap()
      search.typeText("weekend")
      let row = app.buttons["Weekend itinerary"]
      XCTAssertTrue(row.waitForExistence(timeout: 4))
      row.tap()
      XCTAssertTrue(app.buttons["Notes"].waitForExistence(timeout: 4))
      XCTAssertTrue(app.buttons["Notes"].isSelected)
    }

    func testArrangeWindowPaletteAndDock() {
      let app = workspaceFixture()
      let choose = app.buttons["Choose a Notes window"]
      XCTAssertTrue(app.buttons["Arrange window"].waitForExistence(timeout: 4))
      app.buttons["Arrange window"].tap()
      XCTAssertTrue(app.buttons["Left half"].waitForExistence(timeout: 4))
      for label in ["Right half", "Fill", "Top left", "Top right", "Bottom left", "Bottom right",
                    "Restore size", "Center", "Zoom", "Minimize", "Close"] {
        XCTAssertTrue(app.buttons[label].isHittable, label)
      }
      app.buttons["Close"].tap()
      XCTAssertTrue(app.staticTexts["Close this window?"].waitForExistence(timeout: 4))
      app.buttons["Cancel"].firstMatch.tap()
      XCTAssertTrue(choose.waitForExistence(timeout: 4))
      app.buttons["Collapse Dock"].tap()
      XCTAssertTrue(app.buttons["Show Dock"].waitForExistence(timeout: 4))
      app.buttons["Show Dock"].tap()
      XCTAssertTrue(choose.waitForExistence(timeout: 4))
    }

    func testQuickControlsAndSettingsPages() {
      let app = XCUIApplication()
      app.launchArguments = ["-GlassSettingsProbe"]
      app.launch()
      let handle = app.buttons["Session settings"]
      XCTAssertTrue(handle.waitForExistence(timeout: 12))
      handle.tap()
      XCTAssertTrue(app.buttons["Refresh video"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["Disconnect"].isHittable)
      app.buttons["Trackpad"].tap()
      XCTAssertTrue(app.buttons["Trackpad"].isSelected)
      for title in ["Display & sound", "Input & gestures", "Connection details"] {
        let button = app.buttons[title]
        XCTAssertTrue(button.waitForExistence(timeout: 3))
        button.tap()
        let back = app.buttons["Back to settings"]
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        back.tap()
      }
      app.buttons["Reset zoom"].tap()
      XCTAssertTrue(handle.waitForExistence(timeout: 3))
      handle.tap()
      XCTAssertTrue(app.buttons["Trackpad"].isSelected)
      app.buttons["Disconnect"].tap()
      XCTAssertTrue(app.staticTexts["Glass"].waitForExistence(timeout: 5))
    }

    func testRepeatedSessionPanelScrolling() {
      let app = XCUIApplication()
      app.launchArguments = ["-GlassSettingsProbe"]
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
