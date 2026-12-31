// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import XCTest

#if os(iOS)
/// A parent makes a photo scene and changes it. iOS only: the photo comes from UIPasteboard.
final class SceneEditorUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Scenario: paste a photo, name it, draw around something, type its words, press Done. The child opens
    /// the folder and taps it.
    @MainActor
    func testMakeAScene() {
        let app = launchHum(["-skipFirstRun", "-startInParent", "-demoHistory"])
        tapToolbar(app, "addMenu", label: "Add")
        labeled(app, "New photo scene…").firstMatch.tap()
        let save = app.buttons["saveScene"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        pastePhoto(app)
        XCTAssertTrue(el(app, "scenePhotoPreview").waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled, "A scene needs a name")
        let name = el(app, "sceneName")
        scrollTo(app, name)
        name.tap()
        name.typeText("Yard")
        save.tap()

        let canvas = el(app, "sceneCanvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 5), "The new scene opens")
        drag(canvas, from: CGVector(dx: 0.3, dy: 0.4), to: CGVector(dx: 0.7, dy: 0.6))
        typePhraseAndSave(app, "Ball")
        let ball = el(app, "scenePart.Ball")
        XCTAssertTrue(ball.waitForExistence(timeout: 3))
        XCTAssertTrue(el(app, "editScenePart").exists, "The new part is selected")
        shot(app, "New scene in the editor")

        finishEditing(app)
        let folder = el(app, "tile.Yard")
        scrollTo(app, folder)
        folder.tap()
        let tile = el(app, "tile.Ball")
        XCTAssertTrue(tile.waitForExistence(timeout: 3))
        tile.tap()
        XCTAssertTrue(app.buttons["Said: Ball. Say it again."].waitForExistence(timeout: 3))
    }

    /// Scenario: move and resize a part, warn when it's small, change the shape, undo, and Cancel a new part.
    @MainActor
    func testChangeAScene() {
        let app = launchHum(["-skipFirstRun", "-demoScene", "-startInParent"])
        openPark(app)
        let canvas = el(app, "sceneCanvas"), pond = el(app, "scenePart.pond")
        XCTAssertTrue(pond.waitForExistence(timeout: 3))
        let start = pond.frame
        pond.tap()
        XCTAssertTrue(el(app, "editScenePart").waitForExistence(timeout: 3))
        shot(app, "Selected part")

        drag(pond, from: CGVector(dx: 0.5, dy: 0.5), to: CGVector(dx: 0.3, dy: 0.3))
        XCTAssertLessThan(pond.frame.minX, start.minX - 5, "It moves with the drag")
        XCTAssertEqual(pond.frame.width, start.width, accuracy: 2)
        let moved = pond.frame

        XCTAssertFalse(el(app, "scenePartTooSmall").exists)
        let corner = pond.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: 6, dy: 6))
        corner.press(forDuration: 0.1, thenDragTo: pond.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.1)),
                     withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertLessThan(pond.frame.width, 44)
        XCTAssertEqual(pond.frame.minX, moved.minX, accuracy: 2, "The other corner stays")
        XCTAssertTrue(el(app, "scenePartTooSmall").waitForExistence(timeout: 2))
        shot(app, "Too small to tap")

        tapUndo(app)
        XCTAssertEqual(pond.frame.width, moved.width, accuracy: 2)
        tapUndo(app)
        XCTAssertEqual(pond.frame.minX, start.minX, accuracy: 2)

        // A drag beside the selected part draws a new one. Cancel leaves nothing behind.
        let parts = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'scenePart.'"))
        let count = parts.count
        drag(canvas, from: CGVector(dx: 0.55, dy: 0.38), to: CGVector(dx: 0.8, dy: 0.47))
        XCTAssertTrue(el(app, "spokenTextField").waitForExistence(timeout: 3))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 3))
        XCTAssertEqual(parts.count, count)
    }

    /// Opens the scene through its folder tile ("outside") on Home.
    @MainActor private func openPark(_ app: XCUIApplication) {
        if el(app, "sceneCanvas").waitForExistence(timeout: 3) { return }
        tapToolbar(app, "boardsMenu", label: "Home & folders")
        labeled(app, "Park").firstMatch.tap()
        XCTAssertTrue(el(app, "sceneCanvas").waitForExistence(timeout: 3))
    }

    @MainActor private func drag(_ element: XCUIElement, from start: CGVector, to end: CGVector) {
        element.coordinate(withNormalizedOffset: start)
            .press(forDuration: 0.1, thenDragTo: element.coordinate(withNormalizedOffset: end), withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    /// Puts a picture on the clipboard and taps the sheet's Paste button.
    @MainActor private func pastePhoto(_ app: XCUIApplication) {
        UIPasteboard.general.image = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 600)).image { context in
            UIColor.systemGreen.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
            UIColor.systemRed.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 280, y: 200, width: 240, height: 200))
        }
        let paste = app.buttons.matching(NSPredicate(format: "label == 'Paste' AND NOT (identifier BEGINSWITH 'assistantPaste')")).firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 3))
        paste.tap()
    }
}
#endif
