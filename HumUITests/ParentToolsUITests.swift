// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import XCTest

/// The rest of grown-up mode: Paste phrases, the AI helper, export, Guided Access and Settings.
final class ParentToolsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Scenario: the parent pastes the phrases their child says. Each line becomes one whole tile;
    /// praise and phrases already on the board are left out, with a note.
    @MainActor
    func testPastePhrases() {
        let app = launchHum(["-skipFirstRun", "-startInParent"])
        el(app, "addMenu").tap()
        app.buttons["Paste phrases…"].firstMatch.tap()
        let editor = app.textViews["Phrases, one per line"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        editor.typeText("To infinity and beyond!\nGood job\nNo thank you\nAll aboard!")
        let add = app.buttons["Add 2"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 3), "Only the two new, non-praise phrases are offered")
        add.tap()
        XCTAssertTrue(el(app, "editTile.To infinity and beyond").waitForExistence(timeout: 3), "The whole phrase is one tile")
        XCTAssertTrue(el(app, "editTile.All aboard").exists)
        tapUndo(app)
        XCTAssertTrue(el(app, "editTile.All aboard").waitForNonExistence(timeout: 3), "Adding pasted phrases is one undo step")
        XCTAssertFalse(el(app, "editTile.To infinity and beyond").exists)
    }

    /// Scenario: the AI helper starts off. It explains itself and turns on with one tap; it can't
    /// run with an empty request.
    @MainActor
    func testAIHelperStartsOffAndExplainsItself() throws {
        let app = launchHum(["-skipFirstRun", "-startInParent"])
        // On iPhone the button sits in the toolbar's More menu.
        try XCTSkipUnless(tapToolbarIfPresent(app, "aiHelper", label: "Help me set up"),
                          "No Apple Intelligence on this device, so the helper is hidden")
        XCTAssertTrue(el(app, "turnOnAI").waitForExistence(timeout: 3), "The helper is off until a parent turns it on")
        el(app, "turnOnAI").tap()
        let suggest = app.buttons["Suggest tiles"].firstMatch
        if suggest.waitForExistence(timeout: 3) {
            XCTAssertFalse(suggest.isEnabled, "Nothing to send yet")
        } else {
            // On a device where the model isn't ready, the reason shows instead.
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'Apple Intelligence'")).firstMatch.exists)
        }
        let mayBeWrong = el(app, "ai.mayBeWrong")
        scrollTo(app, mayBeWrong)
        XCTAssertTrue(mayBeWrong.exists, "The helper says suggestions can be wrong and nothing is added until chosen")
    }

    /// Scenario: setup explains Guided Access on iPhone/iPad, so grown-up mode doesn't repeat it.
    @MainActor
    func testGuidedAccessIsExplainedOnce() {
        let app = launchHum()
        el(app, "firstRun.start").tap()
        for _ in 0..<3 { app.buttons["Next"].firstMatch.tap() }
        let card = app.staticTexts["Keep your child in Hum"]
        scrollTo(app, card)
        XCTAssertTrue(card.exists, "The Extras step explains Guided Access")
        app.buttons["Next"].firstMatch.tap()
        el(app, "firstRun.starter").tap()
        XCTAssertTrue(el(app, "editGate").waitForExistence(timeout: 5))
        el(app, "editGate").press(forDuration: 5)
        XCTAssertTrue(el(app, "exitParentMode").waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts["Tip: lock the app with Guided Access"].waitForExistence(timeout: 2),
                       "Grown-up mode doesn't repeat the tip")
    }

    /// Scenario: Export all boards opens the system's share sheet.
    @MainActor
    func testExportOpensTheShareSheet() {
        let app = launchHum(["-skipFirstRun", "-startInParent"])
        tapToolbar(app, "setupSharing", label: "Share & sync")
        el(app, "exportAll").tap()
        // The share sheet runs in another process; its parts still show up here.
        let sheet = app.otherElements["ActivityListView"].firstMatch
        let saveToFiles = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Save to Files'")).firstMatch
        let opened = sheet.waitForExistence(timeout: 15) || saveToFiles.exists
        _ = saveToFiles.waitForExistence(timeout: 3)  // let it finish sliding up for the screenshot
        shot(app, "export share sheet")
        XCTAssertTrue(opened, "Export opens the share sheet (AirDrop, Messages, Save to Files…), not only Files")
    }

    /// Scenario: Send with AirDrop opens the share sheet in one tap, with the boards already in it.
    @MainActor
    func testSendWithAirDropOpensTheShareSheet() {
        let app = launchHum(["-skipFirstRun", "-startInParent"])
        tapToolbar(app, "setupSharing", label: "Share & sync")
        el(app, "sendAirDrop").tap()
        let sheet = app.otherElements["ActivityListView"].firstMatch
        let saveToFiles = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Save to Files'")).firstMatch
        let opened = sheet.waitForExistence(timeout: 15) || saveToFiles.exists
        shot(app, "send with airdrop")
        XCTAssertTrue(opened, "One tap opens the share sheet (AirDrop first), no export step")
    }

    /// Scenario: Send with AirDrop shows "Preparing…" at once (the file takes a moment), and it can be
    /// cancelled. The export is slowed down on purpose for this test.
    @MainActor
    func testSendWithAirDropShowsPreparingAtOnce() {
        let app = launchHum(["-skipFirstRun", "-startInParent", "-uiTestingSlowExport"])
        tapToolbar(app, "setupSharing", label: "Share & sync")
        let send = el(app, "sendAirDrop")
        send.tap()
        let preparing = el(app, "airDropPreparing")
        XCTAssertTrue(preparing.waitForExistence(timeout: 1), "Preparing shows right away, the screen doesn't freeze")
        XCTAssertFalse(send.isEnabled, "no second tap while it's preparing")
        shot(app, "send with airdrop preparing")
        el(app, "airDropCancel").tap()
        XCTAssertTrue(send.waitForExistence(timeout: 2) && send.isEnabled)
        XCTAssertFalse(preparing.exists)
    }

    /// Scenario: Receive from a nearby device waits for a sender and names this device.
    @MainActor
    func testReceiveFromANearbyDeviceWaits() {
        let app = launchHum(["-skipFirstRun", "-startInParent"])
        tapToolbar(app, "setupSharing", label: "Share & sync")
        el(app, "receiveNearby").tap()
        let waiting = app.staticTexts["Waiting for a device…"]
        XCTAssertTrue(waiting.waitForExistence(timeout: 10), "The Receive screen waits for a sender")
        shot(app, "receive from a nearby device")
    }

    /// Scenario: Settings has no developer screens or jargon (HUM-022).
    @MainActor
    func testSettingsHaveNoDeveloperSection() {
        let app = launchHum(["-skipFirstRun", "-startInParent"])
        tapToolbar(app, "settings", label: "Settings")
        let about = el(app, "settings.about")
        scrollTo(app, about)
        XCTAssertTrue(about.exists)
        XCTAssertFalse(app.staticTexts["For developers"].exists)
        XCTAssertFalse(app.buttons["Tap-to-sound latency"].exists)
    }

    /// Scenario: Settings → About Hum shows the version, the "Important" note, the links and the credits.
    @MainActor
    func testAboutHumOpensFromSettings() {
        let app = launchHum(["-skipFirstRun", "-startInParent"])
        tapToolbar(app, "settings", label: "Settings")
        let about = el(app, "settings.about")
        scrollTo(app, about)
        about.tap()
        let privacy = el(app, "about.privacy")
        XCTAssertTrue(privacy.waitForExistence(timeout: 5), "About Hum opens from Settings")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Version'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Hum is a communication tool'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["Help and support"].exists)
        let credits = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'ARASAAC'")).firstMatch
        scrollTo(app, credits)
        XCTAssertTrue(credits.exists, "The symbol credits are on About Hum")
        shot(app, "about hum")
    }

    /// Scenario: the parent scrolls Settings and Share & sync and can still close them. On the iPhone Duo's
    /// outer screen the top bar shrank away on scroll and took Done with it.
    @MainActor
    func testDoneStaysReachableAfterScrolling() {
        let app = launchHum(["-skipFirstRun", "-startInParent"])
        for (id, title) in [("settings", "Settings"), ("setupSharing", "Share & sync")] {
            tapToolbar(app, id, label: title)
            let bar = app.navigationBars[title]
            XCTAssertTrue(bar.waitForExistence(timeout: 3))
            app.swipeUp()
            app.swipeUp()
            shot(app, "\(title) after scrolling")
            let done = bar.buttons["Done"]
            XCTAssertTrue(done.exists && done.isHittable, "\(title)'s Done must stay on screen after scrolling")
            if id == "settings" {
                let about = el(app, "settings.about")
                scrollTo(app, about)
                about.tap()
                XCTAssertTrue(el(app, "about.privacy").waitForExistence(timeout: 5))
                app.swipeUp()
                goBack(app, from: title)
                XCTAssertTrue(bar.waitForExistence(timeout: 3), "About Hum's Back must stay on screen after scrolling")
            }
            done.tap()
            XCTAssertTrue(bar.waitForNonExistence(timeout: 3))
        }
    }

    /// Scenario: the parent writes how a name should sound, sees it on the list, and deletes it again.
    @MainActor
    func testPronunciationList() {
        let app = launchHum(["-skipFirstRun", "-startInParent"])
        tapToolbar(app, "settings", label: "Settings")
        let row = el(app, "settings.pronunciation")
        scrollClearOfBottomBar(app, row)
        row.tap()
        XCTAssertTrue(el(app, "pronunciation.add").waitForExistence(timeout: 5))
        el(app, "pronunciation.add").tap()
        let word = app.textFields["pronunciation.word"].firstMatch
        XCTAssertTrue(word.waitForExistence(timeout: 5))
        let save = app.buttons["pronunciation.save"].firstMatch
        XCTAssertTrue(save.exists)
        XCTAssertFalse(save.isEnabled, "Nothing to save yet")
        word.tap()
        word.typeText("Siobhan")
        app.textFields["pronunciation.sayAs"].firstMatch.tap()
        app.textFields["pronunciation.sayAs"].firstMatch.typeText("shih-vawn")
        shot(app, "pronunciation editor")
        save.tap()
        let entry = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Siobhan' AND label CONTAINS 'shih-vawn'")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "The word is on the list, with how it's said")
        shot(app, "pronunciation list")
        entry.tap()
        XCTAssertTrue(app.navigationBars["Change a word"].waitForExistence(timeout: 5))
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(entry.waitForNonExistence(timeout: 5))
    }

    /// Scenario: switching the appearance to Dark changes the child's screen at once.
    @MainActor
    func testAppearanceDark() {
        let app = launchHum(["-skipFirstRun", "-startInParent"])
        tapToolbar(app, "settings", label: "Settings")
        let appearance = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Appearance'")).firstMatch
        scrollTo(app, appearance)
        appearance.tap()
        app.buttons["Dark"].firstMatch.tap()
        closeSheet(app)
        finishEditing(app)
        shot(app, "child after choosing dark")
        XCTAssertTrue(el(app, "tile.hi").exists)
    }
}
