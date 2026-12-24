import UIKit
import XCTest

@MainActor
final class IPadSessionUITests: XCTestCase {
    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Requires an iPad Simulator")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        #else
        throw XCTSkip("Uses a disposable iPad Simulator")
        #endif
    }

    private func launch(invitation: Bool = false) throws -> (XCUIApplication, GameSession) {
        let host = Player(name: "Robin", isMe: true)
        let guest = Player(name: "Rowan")
        let latest = GameSession(game: "Copper Canopy", date: Date.now.addingTimeInterval(-86400),
                                 entries: [Entry(playerID: host.id, score: "87", isWinner: true),
                                           Entry(playerID: guest.id, score: "80")],
                                 rating: 5, notes: "The last forest tile completed a trail across the board.")
        let older = GameSession(game: "Harbor Atlas", date: Date.now.addingTimeInterval(-4 * 86400),
                                entries: [Entry(playerID: host.id, score: "32"),
                                          Entry(playerID: guest.id, score: "35", isWinner: true)],
                                rating: 4, notes: "We tied on ships. The lighthouse made the difference.")
        let journal = JournalData(players: [host, guest], sessions: [older, latest])
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = "temporary"
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] = UUID().uuidString
        if invitation { app.launchEnvironment["TABLETOP_LEDGER_TEST_INVITATION"] = "1" }
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_JSON"] = String(decoding: try JSONEncoder().encode(journal), as: UTF8.self)
        app.launch()
        if invitation {
            let accept = app.alerts["Session invitation"].buttons["Accept invitation"]
            XCTAssertTrue(accept.becomesHittable(within: 15))
            accept.tap()
        }
        XCTAssertTrue(app.buttons["Log game"].becomesHittable(within: 15))
        return (app, older)
    }

    func testPrimaryNavigationWithSharedAndLocalSessions() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let (app, local) = try launch(invitation: true)
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }

        // iPad's floating tabs expose nested buttons without a TabBar ancestor.
        let history = app.buttons["History"].firstMatch
        let players = app.buttons["Players"].firstMatch
        let me = app.buttons["Me"].firstMatch
        let shared = app.buttons["history-shared-session"]
        let sharedActions = app.buttons["shared-session-actions"]
        let game = app.staticTexts["shared-game"]
        XCTAssertTrue(sharedActions.becomesHittable(within: 8))
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertTrue(shared.isSelected)
        XCTAssertLessThanOrEqual(shared.frame.maxX, game.frame.minX)
        XCTAssertEqual(game.label, "Lantern Grove")
        XCTAssertTrue(app.staticTexts["Read-only session"].exists)
        XCTAssertFalse(app.buttons["session-actions"].exists)
        captureEvidence("Shared from invitation", screenshot: XCUIScreen.main.screenshot())
        players.tap()
        XCTAssertTrue(app.navigationBars["Players"].appears(within: 8))
        history.tap()
        XCTAssertTrue(shared.becomesSelected(within: 8))

        let recent = app.buttons["history-session-\(local.id.uuidString)"]
        recent.tap()
        XCTAssertTrue(app.buttons["session-actions"].becomesHittable(within: 8))
        XCTAssertTrue(app.staticTexts[local.notes].exists)
        captureEvidence("Local from History", screenshot: XCUIScreen.main.screenshot())
        me.tap()
        XCTAssertTrue(app.buttons["profile-settings"].appears(within: 8))
        history.tap()
        XCTAssertTrue(recent.becomesSelected(within: 8))

        shared.tap()
        XCTAssertTrue(sharedActions.becomesHittable(within: 8))
        XCUIDevice.shared.orientation = .portrait
        XCTAssertLessThan(app.frame.width, app.frame.height)
        XCTAssertEqual(game.label, "Lantern Grove")
        XCTAssertTrue(sharedActions.isHittable)
        captureEvidence("Shared from History", screenshot: XCUIScreen.main.screenshot())
        me.tap()
        XCTAssertTrue(app.buttons["profile-settings"].appears(within: 8))
    }

    func testBrowseAndFilterAcrossRotation() throws {
        let (app, older) = try launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let detail = app.scrollViews["session-detail-scroll"]
        let recent = app.buttons["history-session-\(older.id.uuidString)"]
        recent.tap()
        XCTAssertTrue(detail.staticTexts[older.notes].appears(within: 8))
        captureEvidence("History", screenshot: XCUIScreen.main.screenshot())
        XCTAssertLessThanOrEqual(recent.frame.maxX, detail.staticTexts[older.notes].frame.minX)

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertTrue(recent.isSelected)
        XCTAssertTrue(detail.staticTexts[older.notes].exists)
        app.buttons["open-all-sessions"].tap()
        let count = app.staticTexts["session-result-count"]
        XCTAssertTrue(count.hasLabel("2 logged sessions", within: 8))
        XCTAssertLessThanOrEqual(count.frame.maxX, detail.staticTexts[older.notes].frame.minX)
        app.buttons["session-filters"].tap()
        app.buttons["edit-filter-outcome"].tap()
        app.buttons["Wins"].tap()
        app.buttons["apply-session-filters"].tap()
        XCTAssertTrue(count.hasLabel("1 of 2 sessions", within: 8))
        XCTAssertTrue(app.navigationBars["Copper Canopy"].appears(within: 8))
        XCTAssertFalse(detail.staticTexts[older.notes].exists)
        captureEvidence("Filtered", screenshot: XCUIScreen.main.screenshot())
        app.buttons["clear-session-filters"].tap()
        app.buttons["all-sessions-session-\(older.id.uuidString)"].tap()
        XCTAssertTrue(detail.staticTexts[older.notes].appears(within: 8))
        XCTAssertEqual(count.label, "2 logged sessions")
    }

    func testLogEditAndReopenLocally() throws {
        let (app, older) = try launch()
        defer { app.terminate() }
        app.buttons["Log game"].tap()
        let name = app.textFields["Game name"]
        XCTAssertTrue(name.becomesHittable(within: 8))
        name.tap()
        name.typeText("River Market\n")
        let winner = app.buttons["Winner for Robin"]
        XCTAssertGreaterThan(winner.frame.minX, name.frame.maxX)
        captureEvidence("Editor", screenshot: XCUIScreen.main.screenshot())
        app.tapSaveSession()
        let saved = app.navigationBars["River Market"]
        XCTAssertTrue(saved.appears(within: 8))
        app.openSessionActionsMenu()
        app.buttons["Edit"].tap()
        XCTAssertTrue(winner.becomesHittable(within: 8))
        winner.tap()
        app.tapSaveSession()
        let detail = app.scrollViews["session-detail-scroll"]
        XCTAssertTrue(detail.staticTexts["Winner"].appears(within: 8))

        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_JSON"] = nil
        app.launch()
        XCTAssertTrue(saved.appears(within: 15))
        XCTAssertTrue(detail.staticTexts["Winner"].exists)
        app.buttons["history-session-\(older.id.uuidString)"].tap()
        XCTAssertTrue(detail.staticTexts[older.notes].appears(within: 8))
        app.buttons["Full stats"].tap()
        let all = app.buttons["profile-all-sessions"]
        XCTAssertTrue(all.becomesHittable(within: 8))
        XCTAssertEqual(all.value as? String, "3 logged sessions")
        captureEvidence("Me", screenshot: XCUIScreen.main.screenshot())
        all.tap()
        XCTAssertTrue(app.staticTexts["session-result-count"].hasLabel("3 logged sessions", within: 8))
    }
}
