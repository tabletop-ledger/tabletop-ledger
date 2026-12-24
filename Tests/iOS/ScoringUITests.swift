import XCTest

@MainActor
final class ScoringUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testNewSessionDefaultsToSingleScore() {
        let app = launch()
        defer { app.terminate() }

        let log = app.buttons["Log game"]
        XCTAssertTrue(log.appears(within: 15))
        log.tap()
        XCTAssertTrue(app.navigationBars["Log a game"].appears(within: 8))
        XCTAssertTrue(app.buttons["Single score"].isSelected)
        let breakdown = app.buttons["Score breakdown"]
        XCTAssertTrue(breakdown.exists)
        XCTAssertFalse(breakdown.isSelected)
        assertBlank(app.textFields["Score for Me"])
        XCTAssertFalse(app.buttons["Add score categories"].exists)

        // A manually created player also starts with a blank single score.
        // The separate search test uses Contacts, which this fixture denies.
        enter("  Vesper Ix  ", into: app.textFields["player-search"], in: app)
        let create = app.buttons["Create Vesper Ix"]
        XCTAssertTrue(create.becomesHittable(within: 5))
        attachEditor("GH85-Player-Search-Create", in: app)
        create.tap()
        XCTAssertTrue(app.buttons["Remove Vesper Ix"].exists)
        assertBlank(app.textFields["Score for Vesper Ix"])
    }

    func testEditingAndReopeningScoringFormats() throws {
        let nora = Player(name: "Nora Flint", isMe: true)
        let ellis = Player(name: "Ellis Reed")
        let juno = Player(name: "Juno Vale")
        let session = GameSession(
            game: "Synthetic scoring game",
            date: Date(timeIntervalSince1970: 1_700_000_000),
            entries: [
                Entry(playerID: nora.id, score: "17", isWinner: true),
                Entry(playerID: ellis.id, score: "7"),
                Entry(playerID: juno.id)
            ]
        )
        let seed = try JSONEncoder().encode(JournalData(players: [nora, ellis, juno], sessions: [session]))
        let app = launch(seed: String(decoding: seed, as: UTF8.self))
        defer { app.terminate() }

        openSession(session, in: app)
        XCTAssertTrue(app.staticTexts["17"].exists)
        XCTAssertTrue(app.staticTexts["No score"].exists)
        openEditor(in: app)
        let singleScore = app.textFields["Score for Nora Flint"]
        XCTAssertEqual(singleScore.value as? String, "17")
        selectScoreFormat("Score breakdown", in: app)
        XCTAssertTrue(app.buttons["Add score categories"].exists)
        XCTAssertFalse(app.buttons["Nora Flint"].exists, "There is no disclosure without categories")
        addCategory(in: app)

        let base = app.textFields["Base subtotal for Nora Flint"]
        assertBlank(base)
        // One bad field checks both UI routes to the error. The model suite covers
        // parsing, ordering, clearing and changing formats with inactive scores.
        enter("-\n", into: base, in: app)
        let error = app.staticTexts["Enter a whole number."]
        XCTAssertTrue(error.appears(within: 5))
        XCTAssertEqual(app.buttons["Nora Flint"].value as? String, "Expanded, total No score")
        tap(app.buttons["Juno Vale"], in: app)
        XCTAssertFalse(base.exists)
        assertBlank(app.textFields["Base subtotal for Juno Vale"])
        selectScoreFormat("Single score", in: app, expectSelection: false)
        XCTAssertFalse(singleScore.exists)
        XCTAssertTrue(app.buttons["Score breakdown"].isSelected)
        XCTAssertTrue(base.becomesHittable(within: 5), "Switching opens the card with the error")
        app.tapSaveSession()
        XCTAssertTrue(app.navigationBars["Edit session"].exists)
        XCTAssertTrue(base.becomesHittable(within: 5), "Save reveals the invalid field")
        enter("32\n", into: base, in: app, replacing: "-")
        XCTAssertTrue(error.disappears(within: 5))
        XCTAssertEqual(app.buttons["Nora Flint"].value as? String, "Expanded, total 32")
        XCTAssertEqual(app.buttons["Ellis Reed"].value as? String, "Collapsed, total No score")
        XCTAssertEqual(app.buttons["Winner for Nora Flint"].value as? String, "Selected")
        XCTAssertEqual(app.buttons["Winner for Ellis Reed"].value as? String, "Unselected")
        tap(app.buttons["Winner for Ellis Reed"], in: app)
        tap(app.buttons["Remove Ellis Reed"], in: app)
        let alert = app.alerts["Remove player?"]
        XCTAssertTrue(alert.buttons["Remove player"].becomesHittable(within: 5))
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Ellis Reed")).firstMatch.exists)
        alert.buttons["Cancel"].tap()
        XCTAssertEqual(app.buttons["Winner for Ellis Reed"].value as? String, "Selected")

        app.tapSaveSession()
        assertBreakdownSummary(in: app)
        reopen(app)
        openSession(session, in: app)
        assertBreakdownSummary(in: app)
        openEditor(in: app)
        XCTAssertTrue(app.buttons["Score breakdown"].isSelected)
        XCTAssertTrue(app.buttons["Manage categories"].exists)
        XCTAssertEqual(app.buttons["Nora Flint"].value as? String, "Expanded, total 32")
        XCTAssertEqual(base.value as? String, "32")

        // Only the UI can verify that confirming removal dismisses the expanded card.
        tap(app.buttons["Remove Nora Flint"], in: app)
        let confirm = alert.buttons["Remove player"]
        XCTAssertTrue(confirm.becomesHittable(within: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons["Nora Flint"].disappears(within: 5))
        XCTAssertFalse(base.exists)
        XCTAssertEqual(app.buttons["Ellis Reed"].value as? String, "Collapsed, total No score")
    }

    func testReadOnlyScorecard() throws {
        let players = [Player(name: "Ivy", isMe: true), Player(name: "Sol"), Player(name: "Ren")]
        let base = ScoreCategory(name: "Routes")
        let extra = ScoreCategory(name: "Adjustments")
        let session = GameSession(game: "Willow Run", entries: [
            Entry(playerID: players[0].id, isWinner: true, subtotals: [base.id: "24", extra.id: "-2"]),
            Entry(playerID: players[1].id, subtotals: [base.id: "18", extra.id: "0"]),
            Entry(playerID: players[2].id, subtotals: [base.id: "21"])
        ], scoreFormat: .breakdown, scoreCategories: [base, extra])
        let seed = try JSONEncoder().encode(JournalData(players: players, sessions: [session]))
        let app = launch(seed: String(decoding: seed, as: UTF8.self))
        defer { app.terminate() }
        reopen(app)
        openSession(session, in: app)
        let detail = app.scrollViews["session-detail-scroll"]
        for label in ["Ivy, Adjustments, -2", "Sol, Adjustments, 0", "Ren, Adjustments, No score entered"] {
            XCTAssertTrue(detail.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch.exists)
        }
    }

    func testReceivedScorecard() throws {
        let players = ["Ivy", "Sol", "Ren", "Max", "Jo", "Lin"].map { Player(name: $0) }
        let routes = ScoreCategory(name: "Forest paths and connecting routes")
        let bonus = ScoreCategory(name: "Bonus")
        let entries = players.enumerated().map { index, player in
            Entry(playerID: player.id, isWinner: index < 2,
                  subtotals: [routes.id: index < 2 ? "30" : "22", bonus.id: index == 2 ? "" : "4"])
        }
        let session = GameSession(game: "Willow Run", entries: entries, scoreFormat: .breakdown,
                                  scoreCategories: [routes, bonus])
        let owner = JournalData(players: players, sessions: [session])
        let app = XCUIApplication()
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = "temporary"
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] = UUID().uuidString
        app.launchEnvironment["TABLETOP_LEDGER_TEST_INVITATION"] = "1"
        app.launchEnvironment["TABLETOP_LEDGER_TEST_INVITED_GROUP"] = try JSONEncoder().encode(owner).base64EncodedString()
        app.launch()
        defer { app.terminate() }
        let accept = app.alerts["Session invitation"].buttons["Accept invitation"]
        XCTAssertTrue(accept.becomesHittable(within: 15))
        accept.tap()
        XCTAssertTrue(app.staticTexts["shared-game"].appears(within: 10))
        let label = NSPredicate(format: "label == %@", "Ren, Bonus, No score entered")
        XCTAssertTrue(app.descendants(matching: .any).matching(label).firstMatch.exists)
    }

    private func addCategory(in app: XCUIApplication) {
        let categories = openCategories(in: app)
        enter(" Base ", into: app.textFields["New category name"], in: app)
        tap(app.buttons["Add"].firstMatch, in: app)

        let done = categories.buttons["Done"]
        let name = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "Category name")).firstMatch
        XCTAssertEqual(name.value as? String, "Base")
        enter("", into: name, in: app, replacing: "Base")
        XCTAssertTrue(done.wait(for: \.isEnabled, toEqual: false, timeout: 5))
        name.typeText("Base")
        XCTAssertTrue(done.wait(for: \.isEnabled, toEqual: true, timeout: 5))

        tap(app.buttons["Remove Base"], in: app)
        let alert = app.alerts["Remove category?"]
        XCTAssertTrue(alert.buttons["Remove category"].becomesHittable(within: 5))
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Base")).firstMatch.exists)
        alert.buttons["Cancel"].tap()
        done.tap()
        XCTAssertTrue(app.buttons["Manage categories"].appears(within: 5))
    }

    private func launch(seed: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = "temporary"
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] = UUID().uuidString
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_JSON"] = seed
        app.launch()
        return app
    }

    private func reopen(_ app: XCUIApplication) {
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "TABLETOP_LEDGER_TEST_JOURNAL_JSON")
        app.launch()
    }

    private func openSession(_ session: GameSession, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let row = app.descendants(matching: .any).matching(identifier: "history-session-\(session.id.uuidString)").firstMatch
        XCTAssertTrue(row.appears(within: 15), file: file, line: line)
        tap(row, in: app, file: file, line: line)
        XCTAssertTrue(app.navigationBars[session.game].appears(within: 8), file: file, line: line)
    }

    private func openEditor(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        app.openSessionActionsMenu(file: file, line: line)
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.becomesHittable(within: 8), file: file, line: line)
        edit.tap()
        XCTAssertTrue(app.scrollViews["session-editor-scroll"].appears(within: 8), file: file, line: line)
    }

    private func openCategories(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let editor = app.scrollViews["session-editor-scroll"]
        let manage = editor.buttons["Add score categories"]
        let bar = editorNavigationBar(in: app)
        XCTAssertTrue(manage.appears(within: 8), file: file, line: line)
        // XCTest can mark the edge of a row hittable even when its center is
        // under the translucent navigation bar. Scroll it clear before tapping.
        let safeTop = max(editor.frame.minY, bar.frame.maxY) + 18
        let safeBottom = editor.frame.maxY - 18
        let target = (safeTop + safeBottom) / 2
        for _ in 0..<6 {
            let frame = manage.frame
            if manage.isHittable && frame.minY >= safeTop && frame.maxY <= safeBottom { break }
            let start = editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.50))
            let delta = min(max(target - frame.midY, -250), 250)
            let end = start.withOffset(CGVector(dx: 0, dy: delta))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(manage.isHittable && manage.frame.minY >= safeTop && manage.frame.maxY <= safeBottom,
                      "Add score categories must be completely visible in the editor", file: file, line: line)
        manage.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let categories = app.navigationBars["Score categories"]
        XCTAssertTrue(categories.appears(within: 5), file: file, line: line)
        return categories
    }

    private func editorNavigationBar(in app: XCUIApplication) -> XCUIElement {
        app.navigationBars.matching(NSPredicate(
            format: "identifier IN %@", ["Edit session", "Log a game"]
        )).firstMatch
    }

    private func selectScoreFormat(_ title: String, in app: XCUIApplication, expectSelection: Bool = true,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let viewport = app.scrollViews["session-editor-scroll"]
        // The full-screen editor can leave the saved detail in XCTest's
        // accessibility snapshot. Both screens have a Players & scores heading.
        let segment = viewport.buttons[title]
        let heading = viewport.staticTexts["Players & scores"]
        let editorBar = editorNavigationBar(in: app)
        XCTAssertTrue(editorBar.appears(within: 8), file: file, line: line)
        let top = editorBar.frame.maxY + 18
        // Keep the segmented control below the translucent navigation bar.
        for _ in 0..<3 {
            let distance = top - heading.frame.minY
            if abs(distance) < 12 { break }
            let start = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.48))
            let end = start.withOffset(CGVector(dx: 0, dy: min(max(distance, -270), 270)))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        reveal(segment, in: app, file: file, line: line)
        segment.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertEqual(segment.isSelected, expectSelection, file: file, line: line)
    }

    private func assertBreakdownSummary(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts["32"].appears(within: 8), file: file, line: line)
        XCTAssertFalse(app.staticTexts["7"].exists, file: file, line: line)
        XCTAssertTrue(app.staticTexts["Juno Vale"].exists, file: file, line: line)
        XCTAssertEqual(app.staticTexts.matching(identifier: "No score").count, 2, file: file, line: line)
        XCTAssertFalse(app.staticTexts["17"].exists, file: file, line: line)
        XCTAssertEqual(app.staticTexts.matching(identifier: "Winner").count, 2, file: file, line: line)
    }

    private func tap(_ control: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        reveal(control, in: app, file: file, line: line)
        control.tap()
    }
}

// These waits start with a single accessibility query and back off if the
// desired state has not arrived. Keep transition-specific queries scoped to
// the new screen (or the particular control that should disappear).
@MainActor
extension XCUIElement {
    func appears(within timeout: TimeInterval) -> Bool {
        UITestWaitPolicy.until(timeout: timeout) { exists }
    }

    func disappears(within timeout: TimeInterval) -> Bool {
        UITestWaitPolicy.until(timeout: timeout) { !exists }
    }

    func becomesHittable(within timeout: TimeInterval) -> Bool {
        UITestWaitPolicy.until(timeout: timeout) { isHittable }
    }

    func becomesSelected(within timeout: TimeInterval) -> Bool {
        UITestWaitPolicy.until(timeout: timeout) { exists && isSelected }
    }

    func hasLabel(_ expected: String, within timeout: TimeInterval) -> Bool {
        UITestWaitPolicy.until(timeout: timeout) { exists && label == expected }
    }
}

@MainActor
extension XCTestCase {
    func enter(_ text: String, into field: XCUIElement, in app: XCUIApplication, replacing previous: String = "",
               file: StaticString = #filePath, line: UInt = #line) {
        reveal(field, in: app, file: file, line: line)
        if previous.isEmpty {
            field.tap()
        } else {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.73, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), file: file, line: line)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count) + text)
    }

    func reveal(_ control: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(control.exists, control.debugDescription, file: file, line: line)
        guard !control.isHittable else { return }
        let scroll = app.scrollViews.firstMatch
        let viewport = scroll.isHittable ? scroll : app
        for _ in 0..<8 where !control.isHittable {
            let scrollDown = control.frame.midY > viewport.frame.midY
            let start = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: scrollDown ? 0.72 : 0.30))
            let end = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: scrollDown ? 0.30 : 0.72))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(control.isHittable, control.debugDescription, file: file, line: line)
    }

    func attachEditor(_ name: String, in app: XCUIApplication) {
        captureEvidence(name, screenshot: app.screenshot())
    }

    func assertBlank(_ field: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(field.exists, field.debugDescription, file: file, line: line)
        let value = field.value as? String ?? ""
        XCTAssertTrue(value.isEmpty || value == field.placeholderValue, "Expected a blank \(field.label), found \(value)", file: file, line: line)
    }
}
