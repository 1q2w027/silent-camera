import XCTest

final class GalleryTests: XCTestCase {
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
      if allow.waitForExistence(timeout: 3) { allow.tap() }
      let share = app.buttons["Share"]
      XCTAssertTrue(share.waitForExistence(timeout: 6))
      let photo = app.descendants(matching: .any)["Photo layout"].firstMatch
      XCTAssertTrue(photo.waitForExistence(timeout: 12))
      XCTAssertEqual(photo.frame.midX, app.frame.midX, accuracy: 1)
      print("Gallery initial layout ms:", photo.value ?? "?")
      let screenshot = XCTAttachment(screenshot: app.screenshot())
      screenshot.lifetime = .keepAlways
      add(screenshot)
      let current = app.cells.matching(
        NSPredicate(format: "label BEGINSWITH 'Item ' AND selected == true")
      ).firstMatch.label
      app.swipeRight()
      let changed = NSPredicate(
        format: "label BEGINSWITH 'Item ' AND selected == true AND label != %@", current)
      XCTAssertTrue(app.cells.matching(changed).firstMatch.waitForExistence(timeout: 3))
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
        XCTAssertEqual(photo.frame.midX, app.frame.midX, accuracy: 1)
        app.buttons["Back to camera"].tap()
      }
    #else
      throw XCTSkip("Uses the simulator sample photo library only.")
    #endif
  }
}

extension GalleryTests {
  @MainActor func testCameraControls() throws {
    #if targetEnvironment(simulator)
      let app = XCUIApplication()
      app.launch()
      let photo = app.buttons["Take photo"]
      XCTAssertTrue(photo.waitForExistence(timeout: 5))
      app.buttons["VIDEO"].tap()
      XCTAssertTrue(app.buttons["Record"].waitForExistence(timeout: 2))
      app.buttons["PHOTO"].tap()
      XCTAssertTrue(photo.waitForExistence(timeout: 2))
      app.buttons["Camera Controls"].tap()
      app.buttons["Timer"].firstMatch.tap()
      app.buttons["3s"].tap()
      XCTAssertTrue(photo.waitForExistence(timeout: 2))
      app.buttons["Switch camera"].tap()
      XCTAssertFalse(app.buttons["Zoom 1"].exists)
      let selfie = app.buttons["Selfie Zoom"]
      XCTAssertTrue(selfie.waitForExistence(timeout: 3))
      XCTAssertEqual(selfie.value as? String, "Zoomed in")
      selfie.tap()
      XCTAssertEqual(selfie.value as? String, "Zoomed out")
      selfie.tap()
      XCTAssertEqual(selfie.value as? String, "Zoomed in")
      app.buttons["Switch camera"].tap()
      XCTAssertTrue(app.buttons["Zoom 1"].waitForExistence(timeout: 2))
      app.buttons["Zoom 2"].tap()
      app.buttons["Depth"].tap()
      XCTAssertTrue(app.buttons["PORTRAIT"].exists)
      app.buttons["PANO"].tap()
      XCTAssertTrue(app.buttons["Start panorama"].waitForExistence(timeout: 3))
      app.buttons["PORTRAIT"].tap()
      app.buttons["PHOTO"].tap()
      app.buttons["Camera Controls"].tap()
      let dismiss = app.buttons["Dismiss Camera Controls"]
      XCTAssertTrue(dismiss.waitForExistence(timeout: 3))
      dismiss.tap()
      XCTAssertTrue(photo.waitForExistence(timeout: 3))
    #endif
  }
}

extension GalleryTests {
  @MainActor func testZoomAndOrientation() throws {
    #if targetEnvironment(simulator)
      let app = XCUIApplication()
      app.launch()
      let phone = XCUIDevice.shared
      defer { phone.orientation = .portrait }
      let one = app.buttons["Zoom 1"]
      XCTAssertTrue(one.waitForExistence(timeout: 5))
      let center = app.frame.midX
      for (n, v) in [
        ("2", "2×"), ("3", "3×"), (".5", ".5×"), ("1", "1×"), ("1", "1.2×"), ("1", "1.5×"),
        ("1", "1×"),
      ] {
        let button = app.buttons["Zoom " + n]
        button.tap()
        XCTAssertEqual(button.value as? String, v)
        let centered = NSPredicate { object, _ in
          guard let item = object as? XCUIElement else { return false }
          return abs(item.frame.midX - center) <= 1
        }
        let settled = XCTNSPredicateExpectation(predicate: centered, object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 1.5), .completed)
      }
      for orientation in [UIDeviceOrientation.landscapeLeft, .landscapeRight, .portrait] {
        phone.orientation = orientation
        XCTAssertTrue(one.exists)
        XCTAssertEqual(one.frame.midX, center, accuracy: 1)
      }
      one.press(forDuration: 0.5)
      XCTAssertTrue(one.waitForExistence(timeout: 4))
      XCTAssertEqual(one.value as? String, "1×")
    #endif
  }
}

extension GalleryTests {
  @MainActor func testShutterGestures() throws {
    #if targetEnvironment(simulator)
      let app = XCUIApplication()
      app.launchArguments = ["-simulateShutter"]
      app.launch()
      let shutter = app.buttons["Take photo"]
      XCTAssertTrue(shutter.waitForExistence(timeout: 4))
      shutter.press(forDuration: 0.7)
      XCTAssertTrue(shutter.waitForExistence(timeout: 3))
      app.buttons["Timer"].tap()
      app.buttons["5s"].tap()
      shutter.tap()
      let cancel = app.buttons["Cancel timer"]
      XCTAssertTrue(cancel.waitForExistence(timeout: 2))
      cancel.tap()
      XCTAssertTrue(shutter.waitForExistence(timeout: 2))
    #endif
  }
}

extension GalleryTests {
  @MainActor func testPhotoControlsAndDrag() {
    #if targetEnvironment(simulator)
      let app = XCUIApplication()
      app.launch()
      XCTAssertTrue(app.buttons["Zoom 1"].waitForExistence(timeout: 5))
      app.buttons["Zoom 1"].tap()
      app.buttons["35 mm"].tap()
      XCTAssertEqual(app.buttons["Zoom 1"].value as? String, "1.5×")
      for choice in ["Auto", "On", "Off"] {
        app.buttons["Flash"].tap()
        let option = app.buttons["Flash " + choice]
        XCTAssertTrue(option.wait(for: \.isHittable, toEqual: true, timeout: 2))
        option.tap()
        XCTAssertEqual(app.buttons["Flash"].value as? String, choice)
      }
      app.buttons["Styles"].tap()
      app.swipeLeft()
      XCTAssertTrue(app.buttons["Rich"].isSelected)
      app.buttons["Reset Styles"].tap()
      XCTAssertTrue(app.buttons["Standard"].isSelected)
      app.buttons["Dismiss Styles"].tap()
      for (from, to, dx) in [("PHOTO", "PORTRAIT", -86.0), ("PORTRAIT", "PHOTO", 86.0)] {
        let start = app.buttons[from].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: dx, dy: 0)))
        XCTAssertTrue(app.buttons[to].isSelected)
      }
    #endif
  }
}
