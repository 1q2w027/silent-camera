import XCTest

final class GalleryTests: XCTestCase {
  #if targetEnvironment(simulator)
    @MainActor func testOpeningPreviewIsCentered() {
      let app = XCUIApplication()
      app.launchArguments = ["-testOpeningPreview"]
      app.launch()
      app.buttons["Open photos"].tap()
      let preview = app.images["Opening preview"]
      XCTAssertTrue(preview.waitForExistence(timeout: 4))
      XCTAssertEqual(preview.frame.midX, app.frame.midX, accuracy: 1)
      XCTAssertLessThan(preview.frame.height, app.frame.height - 200)
      XCTAssertEqual(preview.frame.width, preview.frame.height * 393 / 852, accuracy: 1)
      XCTAssertGreaterThan(preview.frame.minY, app.buttons["Back to camera"].frame.maxY)
    }
  #endif

  @MainActor func testGallery() throws {
    #if targetEnvironment(simulator)
      let app = XCUIApplication()
      app.resetAuthorizationStatus(for: .photos)
      app.launchArguments = ["-largeLibrary"]
      app.launch()
      let open = app.buttons["Open photos"]
      XCTAssertTrue(open.waitForExistence(timeout: 5))
      open.tap()
      let spring = XCUIApplication(bundleIdentifier: "com.apple.springboard")
      let allow = spring.buttons["Allow Full Access"]
      if allow.waitForExistence(timeout: 5) {
        allow.tap()
        if !allow.waitForNonExistence(timeout: 2) { allow.tap() }
      }
      let share = app.buttons["Share"]
      XCTAssertTrue(share.waitForExistence(timeout: 6))
      let photo = app.descendants(matching: .any)["Photo layout"].firstMatch
      XCTAssertTrue(photo.waitForExistence(timeout: 12))
      XCTAssertEqual(photo.frame.midX, app.frame.midX, accuracy: 1)
      XCTAssertFalse(app.descendants(matching: .any)["Loading media"].exists)
      let insetHeight = photo.frame.height
      photo.tap()
      XCTAssertTrue(share.waitForNonExistence(timeout: 3))
      XCTAssertGreaterThan(photo.frame.height, insetHeight)
      photo.tap()
      XCTAssertTrue(share.waitForExistence(timeout: 3))
      XCTAssertEqual(photo.frame.height, insetHeight, accuracy: 1)
      print("Gallery initial layout ms:", photo.value ?? "?")
      let screenshot = XCTAttachment(screenshot: app.screenshot())
      screenshot.lifetime = .keepAlways
      add(screenshot)
      let selected = app.cells.matching(
        NSPredicate(format: "label BEGINSWITH 'Item ' AND selected == true")
      ).firstMatch
      XCTAssertEqual(selected.frame.midX, app.frame.midX, accuracy: 1)
      let current = selected.label
      app.swipeRight()
      let changed = NSPredicate(
        format: "label BEGINSWITH 'Item ' AND selected == true AND label != %@", current)
      XCTAssertTrue(app.cells.matching(changed).firstMatch.waitForExistence(timeout: 3))
      XCTAssertEqual(selected.frame.midX, app.frame.midX, accuracy: 1)
      let strip = app.collectionViews.firstMatch
      strip.swipeRight()
      let distant = strip.cells.element(boundBy: 1)
      let label = distant.label
      distant.tap()
      XCTAssertTrue(
        app.cells.matching(NSPredicate(format: "label == %@ AND selected == true", label))
          .firstMatch.waitForExistence(timeout: 3))
      let info = app.buttons["Information"]
      XCTAssertTrue(info.exists)
      info.tap()
      XCTAssertTrue(
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'pixels'")).firstMatch
          .waitForExistence(timeout: 3))
      app.buttons["Done"].tap()
      app.buttons["Back to camera"].tap()
      XCTAssertTrue(open.waitForExistence(timeout: 4))
      for _ in 0..<3 {
        open.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 12))
        let ms = Int(photo.value as? String ?? "") ?? Int.max
        print("Gallery repeated layout ms:", ms)
        XCTAssertLessThan(ms, 300)
        XCTAssertEqual(selected.frame.midX, app.frame.midX, accuracy: 1)
        XCTAssertEqual(photo.frame.midX, app.frame.midX, accuracy: 1)
        app.buttons["Back to camera"].tap()
        XCTAssertTrue(open.waitForExistence(timeout: 4))
      }
    #else
      throw XCTSkip("Uses the simulator sample photo library only.")
    #endif
  }
}
