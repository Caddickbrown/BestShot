import XCTest

/// Triage's top bar (Dan, 19 Dec): Share and a ⋯ menu holding what the grid, flag
/// and ⌘ buttons did. Run by uitests/run.sh (BESTSHOT_UI_ONLY=TriageTopBar) on a
/// fresh simulator, whose library holds Apple's sample pictures, so Triage has
/// photos. Screenshots go where MainMenuWalkthrough's do.
final class TriageTopBar: XCTestCase {
    private var run = ProcessInfo.processInfo.environment["BESTSHOT_UI_RUN"] ?? "run"
    private var out = ProcessInfo.processInfo.environment["BESTSHOT_UI_OUT"] ?? NSTemporaryDirectory()

    override func setUp() {
        continueAfterFailure = false
    }

    /// Share and ⋯ up top; the ⋯ menu has the set, Done and Commands; G and X still work.
    @MainActor
    func testTopBarIsShareAndMore() throws {
        let app = try openTriage()
        let share = app.buttons["triage.share"]
        let more = app.buttons["triage.more"]
        XCTAssertTrue(share.exists, "no Share in the top bar")
        XCTAssertTrue(more.exists, "no ⋯ in the top bar")
        XCTAssertEqual(share.label, "Share")
        XCTAssertEqual(more.label, "More")
        // The old icon buttons are in the menu now, not the bar.
        XCTAssertFalse(app.buttons["See the whole set"].exists, "the grid button is still in the bar")
        if UIDevice.current.userInterfaceIdiom == .phone {
            // (An iPad's sidebar beside Triage has its own Commands button.)
            XCTAssertFalse(app.buttons["Commands"].exists, "the ⌘ button is still in the bar")
        }
        print("[triage] keyboards on screen before the menu: \(app.keyboards.count)")
        shot("triage-1-bar")

        more.tap()
        let grid = app.buttons["triage.more.grid"]
        XCTAssertTrue(grid.waitForExistence(timeout: 5), "the ⋯ menu has no grid")
        XCTAssertTrue(app.buttons["triage.more.done"].exists, "the ⋯ menu has no Done")
        XCTAssertTrue(app.buttons["triage.more.commands"].exists, "the ⋯ menu has no Commands")
        print("[triage] keyboards on screen with the menu open: \(app.keyboards.count)")
        shot("triage-2-more")

        // The whole set, from the menu, and back with G.
        grid.tap()
        sleep(1)
        XCTAssertFalse(share.isEnabled, "Share is for the photo on screen, not the set")
        shot("triage-3-grid")
        app.typeKey("g", modifierFlags: [])
        sleep(1)
        XCTAssertTrue(share.isEnabled, "G didn't go back to the photo")

        // Done (X) opens the summary, which asks before anything goes; Esc closes it.
        app.typeKey("x", modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Session summary"].waitForExistence(timeout: 5), "X didn't open Done")
        shot("triage-4-done")
    }

    /// Share opens the system share sheet on the photo in front, and changes nothing in Triage.
    @MainActor
    func testShareOpensTheShareSheet() throws {
        let app = try openTriage()
        let position = app.staticTexts.matching(NSPredicate(format: "label MATCHES '^[0-9]+ / [0-9]+$'")).firstMatch
        let before = position.exists ? position.label : ""

        app.buttons["triage.share"].tap()
        XCTAssertTrue(shareSheet(app).waitForExistence(timeout: 20), "no share sheet")
        sleep(1)
        shot("triage-5-share")
        // Esc closes it, sharing nothing: no nudge, Triage where it was.
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        sleep(2)
        shot("triage-5b-after-esc")
        if !app.buttons["triage.share"].isHittable {
            // The sheet is the system's, in its own process, and may keep the keys: close it by hand.
            print("[triage] Esc left the share sheet up")
            let close = app.buttons.matching(NSPredicate(format: "identifier == 'header.closeButton' OR label == 'Close'")).firstMatch
            if close.exists { close.tap() } else { app.swipeDown(velocity: .fast) }
            sleep(2)
        }
        XCTAssertTrue(app.buttons["triage.share"].isHittable, "the share sheet didn't close")
        XCTAssertEqual(position.exists ? position.label : "", before, "sharing moved Triage on")
        XCTAssertFalse(app.buttons["triage.shared.delete"].exists, "a cancelled share offered Mark to delete")

        // ⇧⌘S does the same; a share that goes through (Copy) offers Mark to delete, one tap.
        app.typeKey("s", modifierFlags: [.command, .shift])
        XCTAssertTrue(shareSheet(app).waitForExistence(timeout: 20), "⇧⌘S didn't share")
        let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Copy'")).firstMatch
        if !copy.waitForExistence(timeout: 5) {
            // At the largest text sizes Copy is further down the sheet.
            shareSheet(app).swipeUp()
        }
        guard copy.waitForExistence(timeout: 5), copy.isHittable else {
            print("[triage] no Copy in reach on this share sheet: Mark to delete not checked here")
            shot("triage-6-share-key")
            return
        }
        copy.tap()
        let nudge = app.buttons["triage.shared.delete"]
        XCTAssertTrue(nudge.waitForExistence(timeout: 5), "no Mark to delete after sharing")
        XCTAssertEqual(position.label, before, "sharing moved Triage on")
        shot("triage-6-shared")
        nudge.tap()
        sleep(1)
        XCTAssertFalse(nudge.exists, "Mark to delete stayed after marking")
        XCTAssertTrue(app.descendants(matching: .any)["Bin: 1"].exists, "Mark to delete didn't mark it")
        shot("triage-7-marked")
    }

    // MARK: - Getting there

    private func openTriage() throws -> XCUIApplication {
        let env = ProcessInfo.processInfo.environment
        XCUIDevice.shared.orientation = env["BESTSHOT_UI_ORIENT"] == "landscape" ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-whatsNew.seen", "2026-11-19-glue-multicrop"]
        if let text = env["BESTSHOT_UI_TEXT"], !text.isEmpty {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", text]
        }
        app.launch()

        let show = app.buttons["Show Sidebar"].firstMatch
        if show.waitForExistence(timeout: 3) && show.isHittable { show.tap(); sleep(1) }
        let row = app.staticTexts["Triage"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the menu didn't show Triage")
        row.tap()
        sleep(2)
        allowPhotos(app)

        // A session left from an earlier test resumes; otherwise a new one starts.
        let resume = app.buttons["Resume Triage"].firstMatch
        let start = app.buttons["Start Triage"].firstMatch
        if resume.waitForExistence(timeout: 3) {
            resume.tap()
        } else {
            if !start.waitForExistence(timeout: 10) { shot("triage-0-nostart") }
            XCTAssertTrue(start.exists, "no Start Triage")
            start.tap()
        }
        let share = app.buttons["triage.share"]
        guard share.waitForExistence(timeout: 20) else {
            shot("triage-0-nostart")
            throw XCTSkip("Triage didn't start: the simulator's library may be empty")
        }
        sleep(2)
        return app
    }

    private func allowPhotos(_ app: XCUIApplication) {
        let allow = app.buttons["Allow Access"].firstMatch
        // At the largest text sizes it can be below the fold.
        if !allow.waitForExistence(timeout: 3) { app.swipeUp() }
        guard allow.waitForExistence(timeout: 2) else { return }
        allow.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let full = springboard.descendants(matching: .any)["Allow Full Access"].firstMatch
        if full.waitForExistence(timeout: 8) {
            full.tap()
            let sure = springboard.descendants(matching: .any)["Allow Full Access"].firstMatch
            if sure.waitForExistence(timeout: 3) { sure.tap() }
        }
        sleep(2)
    }

    /// The system's share sheet, however this iOS names it.
    private func shareSheet(_ app: XCUIApplication) -> XCUIElement {
        let list = app.otherElements["ActivityListView"]
        if list.exists { return list }
        return app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'ActivityListView' OR label IN {'Copy', 'Save Image', 'Save Video', 'Save 2 Items', 'AirDrop'}"))
            .firstMatch
    }

    private func shot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "\(run)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        try? shot.pngRepresentation.write(to: URL(fileURLWithPath: "\(out)/\(run)-\(name).png"))
    }
}
