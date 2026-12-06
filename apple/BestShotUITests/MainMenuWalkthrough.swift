import XCTest

/// The main menu on first launch, nothing chosen: at rest, scrolled to its end,
/// and with a place open. Run by uitests/run.sh, which sets the look, the
/// device and these (via TEST_RUNNER_):
///   BESTSHOT_UI_RUN     the configuration's name, used in the file names
///   BESTSHOT_UI_OUT     where the screenshots and notes go
///   BESTSHOT_UI_ORIENT  landscape or portrait (default portrait)
///   BESTSHOT_UI_TEXT    a text size, e.g. UICTContentSizeCategoryAccessibilityXXXL
/// It uses no photos: the menu, an empty project list and each place's start screen and an empty project.
final class MainMenuWalkthrough: XCTestCase {
    private var run = ProcessInfo.processInfo.environment["BESTSHOT_UI_RUN"] ?? "run"
    private var out = ProcessInfo.processInfo.environment["BESTSHOT_UI_OUT"] ?? NSTemporaryDirectory()
    private var notes: [String] = []

    override func setUp() {
        continueAfterFailure = true
    }

    @MainActor
    func testMainMenu() throws {
        let env = ProcessInfo.processInfo.environment
        XCUIDevice.shared.orientation = env["BESTSHOT_UI_ORIENT"] == "landscape" ? .landscapeLeft : .portrait

        let app = XCUIApplication()
        // No What's New over the menu.
        app.launchArguments += ["-whatsNew.seen", "2026-11-19-glue-multicrop"]
        if let text = env["BESTSHOT_UI_TEXT"], !text.isEmpty {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", text]
        }
        app.launch()

        let triage = app.staticTexts["Triage"].firstMatch
        XCTAssertTrue(triage.waitForExistence(timeout: 20), "the menu didn't show Triage")
        sleep(1)
        measure(app)
        saveNotes()
        shot(app, "1-home")

        // The menu's end: Projects' empty note and its New Project button.
        let list = menu(app)
        for _ in 0..<4 { list.swipeUp() }
        sleep(1)
        let newProject = app.buttons["New Project"].firstMatch
        if newProject.exists {
            let window = app.windows.firstMatch.frame
            note("New Project button bottom \(Int(newProject.frame.maxY)) of window \(Int(window.maxY)); hittable \(newProject.isHittable)")
            XCTAssertTrue(newProject.isHittable, "Projects' New Project button can't be reached")
        } else {
            note("no New Project button in the list")
        }
        shot(app, "2-scrolled")
        for _ in 0..<4 { list.swipeDown() }

        // Each place in turn, with its row chosen beside the pane (on an iPad).
        let places = ["Triage", "Organise", "Rank", "Join Videos", "Anti-Crop", "Glue", "Multi Crop", "Looks", "All Media"]
        for (i, place) in places.enumerated() {
            open(place, in: app)
            sleep(2)
            allowPhotos(app)
            shot(app, "3-\(String(format: "%02d", i))-\(place.replacingOccurrences(of: " ", with: ""))")
            back(app)
        }

        // Settings: a form of sections, as the start screens and the tools use.
        let settings = app.buttons["Settings"].firstMatch
        if settings.waitForExistence(timeout: 5) {
            settings.tap()
            sleep(2)
            shot(app, "3-09-Settings")
            let done = app.buttons["Done"].firstMatch
            if done.exists { done.tap() } else { app.swipeDown() }
            sleep(1)
        }

        // A project, empty: made from the bar's New Project.
        let add = app.buttons["New Project"].firstMatch
        if add.waitForExistence(timeout: 5) {
            add.tap()
            // The sheet's Name field, not a search field behind it.
            let field = app.textFields.matching(NSPredicate(format: "placeholderValue == 'Name'")).firstMatch
            if field.waitForExistence(timeout: 5) && field.isHittable {
                field.tap()
                field.typeText("Test project")
                app.buttons["Create"].firstMatch.tap()
                sleep(2)
                shot(app, "4-project")
                back(app)
                sleep(1)
                shot(app, "5-menu-with-project")
            }
        }

        saveNotes()
    }

    private func saveNotes() {
        try? notes.joined(separator: "\n").appending("\n")
            .write(toFile: "\(out)/\(run)-notes.txt", atomically: true, encoding: .utf8)
    }

    /// The main menu's list, not a form or grid beside it.
    private func menu(_ app: XCUIApplication) -> XCUIElement {
        let menu = app.collectionViews["main-menu"]
        return menu.exists ? menu : app.collectionViews.firstMatch
    }

    /// Opens a place from the menu, scrolling to its row first.
    private func open(_ place: String, in app: XCUIApplication) {
        // In portrait the iPad may have tucked the menu away.
        let show = app.buttons["Show Sidebar"].firstMatch
        if show.exists && show.isHittable { show.tap(); sleep(1) }
        let list = menu(app)
        let row = list.staticTexts[place].firstMatch
        var tries = 0
        while !(row.exists && row.isHittable) && tries < 4 { list.swipeUp(); tries += 1 }
        guard row.exists else { note("\(place): not in the menu"); return }
        row.tap()
    }

    /// The start screens' one permission line: allowed, so Triage and Organise
    /// show their forms. The simulator's library holds only Apple's samples.
    private func allowPhotos(_ app: XCUIApplication) {
        let allow = app.buttons["Allow Access"].firstMatch
        guard allow.exists else { return }
        allow.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let full = springboard.descendants(matching: .any)["Allow Full Access"].firstMatch
        if full.waitForExistence(timeout: 8) {
            full.tap()
            // iOS asks once more to be sure of full access.
            let sure = springboard.descendants(matching: .any)["Allow Full Access"].firstMatch
            if sure.waitForExistence(timeout: 3) { sure.tap() }
        } else {
            note("no photo access prompt found")
        }
        sleep(2)
    }

    /// Back to the menu on a phone; beside it on an iPad nothing to do.
    private func back(_ app: XCUIApplication) {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let button = app.navigationBars.buttons.element(boundBy: 0)
        if button.exists { button.tap() }
        sleep(1)
        let list = menu(app)
        for _ in 0..<3 { list.swipeDown() }
    }

    /// The sidebar's width and its rows' heights, for the notes.
    private func measure(_ app: XCUIApplication) {
        let window = app.windows.firstMatch.frame
        note("window \(Int(window.width))x\(Int(window.height))")
        for name in ["Triage", "Organise", "Rank", "Join Videos", "Looks", "All Media"] {
            let cell = app.cells.containing(.staticText, identifier: name).firstMatch
            guard cell.exists else { note("\(name): no cell"); continue }
            let f = cell.frame
            note("\(name): cell x \(Int(f.minX)) width \(Int(f.width)) height \(Int(f.height))")
        }
        let title = app.navigationBars.staticTexts["BestShot"].firstMatch
        if title.exists { note("title frame \(title.frame)") }
    }

    private func note(_ line: String) {
        notes.append(line)
        print("[walkthrough] \(line)")
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "\(run)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        try? shot.pngRepresentation.write(to: URL(fileURLWithPath: "\(out)/\(run)-\(name).png"))
    }
}
