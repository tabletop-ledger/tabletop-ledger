import XCTest

@MainActor
final class SessionFiltersUITests: XCTestCase {
    func testCombinesDraftFiltersAndRecoversFromNoMatches() throws {
        continueAfterFailure = false
        let me = Player(name: "Test Host", isMe: true)
        let guest = Player(name: "Ivy Moss")
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        let myWin = Entry(playerID: me.id, isWinner: true)
        let guestWin = Entry(playerID: guest.id, isWinner: true)
        let shared = GameSession(game: "Cobalt Orchard", date: today, entries: [myWin, guestWin], notes: "A shared victory")
        let journal = JournalData(players: [me, guest], sessions: [
            shared,
            GameSession(game: " cobalt  orchard ", date: yesterday, entries: [myWin, guestWin]),
            GameSession(game: "Cobalt Orchard", date: today, entries: [myWin]),
            GameSession(game: "Cobalt Orchard", date: today, entries: [Entry(playerID: me.id), Entry(playerID: guest.id)]),
            GameSession(game: "Cobalt Orchard", date: today, entries: [guestWin]),
            GameSession(game: "Blue Trestle", date: today, entries: [Entry(playerID: me.id), guestWin])
        ])

        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] = UUID().uuidString
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = try JSONEncoder().encode(journal).base64EncodedString()
        app.launch()
        defer { app.terminate() }

        let allSessions = app.buttons["open-all-sessions"]
        XCTAssertTrue(allSessions.appears(within: 12))
        if !allSessions.isHittable { app.swipeUp() }
        allSessions.tap()
        let resultCount = app.staticTexts["session-result-count"]
        let filters = app.buttons["session-filters"]
        let apply = app.buttons["apply-session-filters"]
        let reset = app.buttons["reset-draft-filters"]
        let clear = app.buttons["clear-session-filters"]
        assertLabel("6 logged sessions", on: resultCount)
        assertLabel("Filter sessions", on: filters)
        let initialFilterValue = filters.value as? String
        XCTAssertFalse(clear.exists)

        filters.tap()
        XCTAssertFalse(reset.isEnabled)
        app.buttons["edit-filter-game"].tap()
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("orch")
        XCTAssertTrue(app.buttons["Blue Trestle"].disappears(within: 5))
        app.buttons["Cobalt Orchard"].tap()

        let editOutcome = app.buttons["edit-filter-outcome"]
        editOutcome.tap()
        app.buttons["Wins"].tap()

        app.buttons["edit-filter-player"].tap()
        app.buttons["Ivy Moss"].tap()

        let editDate = app.buttons["edit-filter-date"]
        let dateRange = app.buttons["Date Range"]
        let lastWeek = app.buttons["Last Week"]
        let dateApply = app.buttons["apply-date-filter"]
        let dateReset = app.buttons["reset-date-filter"]
        let from = app.descendants(matching: .any).matching(identifier: "date-range-from").firstMatch
        let through = app.descendants(matching: .any).matching(identifier: "date-range-through").firstMatch

        editDate.tap()
        XCTAssertFalse(dateReset.isEnabled)
        XCTAssertFalse(from.exists)
        XCTAssertFalse(through.exists)
        XCTAssertFalse(app.buttons["Any date"].exists)
        XCTAssertTrue(app.buttons["Last Month"].exists)
        XCTAssertTrue(app.buttons["Last Year"].exists)

        lastWeek.tap()
        XCTAssertTrue(lastWeek.becomesSelected(within: 5))
        XCTAssertFalse(from.exists)
        XCTAssertFalse(through.exists)
        assertLabel("Apply", on: dateApply)
        dateApply.tap()
        XCTAssertEqual(editDate.value as? String, "Last Week")

        editDate.tap()
        XCTAssertTrue(lastWeek.isSelected)
        dateRange.tap()
        XCTAssertTrue(dateRange.becomesSelected(within: 5))
        XCTAssertTrue(from.appears(within: 5))
        XCTAssertTrue(through.exists)
        dateApply.tap()
        assertLabel("Show 1 session", on: apply)
        apply.tap()
        assertLabel("1 of 6 sessions", on: resultCount)
        let appliedFilterValue = filters.value as? String

        app.buttons["all-sessions-session-\(shared.id.uuidString)"].tap()
        XCTAssertTrue(app.staticTexts["A shared victory"].appears(within: 8))
        app.navigationBars[shared.game].buttons.firstMatch.tap()
        assertLabel("1 of 6 sessions", on: resultCount)

        filters.tap()
        editDate.tap()
        XCTAssertTrue(dateRange.isSelected)
        dateReset.tap()
        XCTAssertTrue(from.disappears(within: 5))
        XCTAssertFalse(through.exists)
        XCTAssertFalse(dateRange.isSelected)
        app.navigationBars["Play date"].buttons.firstMatch.tap()
        assertLabel("Show 1 session", on: apply)

        editDate.tap()
        dateReset.tap()
        dateApply.tap()
        assertLabel("Show 2 sessions", on: apply)

        reset.tap()
        assertLabel("Show 6 sessions", on: apply)
        XCTAssertFalse(reset.isEnabled)
        app.navigationBars["Filter sessions"].buttons["Cancel"].tap()
        assertLabel("1 of 6 sessions", on: resultCount)

        let playerChip = app.buttons["remove-filter-player"]
        assertLabel("Remove player filter, Ivy Moss", on: playerChip)
        playerChip.tap()
        assertLabel("2 of 6 sessions", on: resultCount)
        let afterRemovingChip = filters.value as? String

        filters.tap()
        editOutcome.tap()
        app.buttons["Losses"].tap()
        assertLabel("Show 0 sessions", on: apply)
        apply.tap()
        assertLabel("0 of 6 sessions", on: resultCount)
        XCTAssertTrue(app.staticTexts["No matching sessions"].exists)
        XCTAssertTrue(app.buttons["remove-filter-game"].exists)
        XCTAssertTrue(clear.exists)

        app.buttons["Edit filters"].tap()
        editOutcome.tap()
        app.buttons["Any outcome"].tap()
        apply.tap()
        assertLabel("4 of 6 sessions", on: resultCount)
        clear.tap()
        assertLabel("6 logged sessions", on: resultCount)
        XCTAssertFalse(clear.exists)
        XCTAssertEqual([initialFilterValue, appliedFilterValue, afterRemovingChip, filters.value as? String],
                       ["0 active filters", "4 active filters", "3 active filters", "0 active filters"])
    }

    private func assertLabel(_ expected: String, on element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.hasLabel(expected, within: 10),
                      "Expected \(expected), got \(element.label)", file: file, line: line)
    }
}
