import UIKit
import XCTest

@MainActor
final class HistoryOverviewUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testOverviewAndNavigation() throws {
        let referenceDate = Date(timeIntervalSince1970: 1_768_478_400) // January 15, 2026 at noon UTC.
        func fixtureID(_ number: Int) -> UUID {
            UUID(uuid: (0, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, UInt8(number)))
        }
        let me = Player(id: fixtureID(1), name: "Avery Sage", isMe: true)
        let guests = (1...5).map { Player(id: fixtureID(1 + $0), name: "Synthetic guest \($0)") }
        let companion = guests[2]
        let olderGuest = Player(id: fixtureID(7), name: "Synthetic older guest")

        func session(_ number: Int, _ title: String, daysAgo: Int, guest: Player? = nil,
                     winner: Player? = nil, notes: String = "") -> GameSession {
            let players = [me] + (guest.map { [$0] } ?? [])
            let entries = players.enumerated().map { index, player in
                Entry(id: fixtureID(32 + 2 * number + index), playerID: player.id, isWinner: player.id == winner?.id)
            }
            return GameSession(id: fixtureID(8 + number), game: title,
                               date: referenceDate.addingTimeInterval(-86_400 * Double(daysAgo)),
                               entries: entries, notes: notes)
        }

        let newest = session(0, "Copper Canopy", daysAgo: 1, winner: me)
        let scopedRepeat = session(7, "Copper Canopy", daysAgo: 28, guest: companion, notes: "A late-window repeat.")
        let oldest = session(11, "Harbor Atlas", daysAgo: 55, guest: guests[1])
        let sessions = [
            newest,
            session(1, "Saffron Express", daysAgo: 2, guest: guests[1], winner: me),
            session(2, "Larkspur Post", daysAgo: 3, guest: companion, winner: me),
            session(3, "Mirror Tides", daysAgo: 5, guest: guests[3], winner: me),
            session(4, "Treetop Tales", daysAgo: 8, guest: guests[4], winner: guests[4]),
            session(5, "Foxglove Pond", daysAgo: 12, guest: guests[0], winner: guests[0]),
            session(6, "Ribbon Reefs", daysAgo: 16, guest: guests[1]),
            scopedRepeat,
            session(8, " copper   canopy ", daysAgo: 31, guest: companion, winner: companion),
            session(9, "Static Skies", daysAgo: 37, guest: olderGuest),
            session(10, "Pine Hollow", daysAgo: 44, guest: guests[0]),
            oldest
        ]
        let journal = JournalData(players: [me, olderGuest] + guests, sessions: sessions.reversed())
        let app = try launch(journal, historyReferenceDate: referenceDate)
        defer { app.terminate() }

        let fullStats = app.buttons["Full stats"]
        XCTAssertTrue(fullStats.becomesHittable(within: 15))
        XCTAssertGreaterThanOrEqual(fullStats.frame.height, 44)

        let played = try app.buttons["Games played"].snapshot()
        let companions = try app.buttons["Played with"].snapshot()
        let rate = try metric("Win rate", in: app).snapshot()
        XCTAssertEqual(played.value as? String, "8")
        XCTAssertEqual(companions.value as? String, "5")
        XCTAssertEqual(rate.value as? String, "67%")
        XCTAssertGreaterThanOrEqual(played.frame.height, 44)
        XCTAssertGreaterThanOrEqual(companions.frame.height, 44)
        XCTAssertEqual(played.frame.width, companions.frame.width, accuracy: 1)
        XCTAssertEqual(played.frame.height, companions.frame.height, accuracy: 1)
        XCTAssertEqual(played.frame.minY, companions.frame.minY, accuracy: 1)
        XCTAssertEqual(played.frame.minY, rate.frame.minY, accuracy: 1)
        XCTAssertLessThan(played.frame.minX, companions.frame.minX)
        XCTAssertLessThan(companions.frame.minX, rate.frame.minX)
        XCTAssertFalse(app.buttons["Win rate"].exists)

        verifyScopedGames(in: app, scopedSession: scopedRepeat)
        verifyScopedPlayers(in: app, companion: companion, olderGuest: olderGuest, scopedSession: scopedRepeat)

        let playersTab = app.tabBars.buttons["Players"]
        playersTab.tap()
        XCTAssertTrue(playersTab.isSelected)
        XCTAssertTrue(app.staticTexts[olderGuest.name].appears(within: 8))
        XCTAssertFalse(app.staticTexts["Last 30 days"].exists)
        app.tabBars.buttons["History"].tap()
        XCTAssertTrue(fullStats.becomesHittable(within: 8))

        let recentRows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "history-session-"))
            .allElementsBoundByIndex
        let recentSnapshots = try recentRows.map { try $0.snapshot() }
        let expectedIdentifiers = sessions.prefix(3).map { "history-session-\($0.id.uuidString)" }
        XCTAssertEqual(recentSnapshots.map(\.identifier), expectedIdentifiers)
        XCTAssertTrue(recentSnapshots[0].label.hasSuffix("1 player"))
        XCTAssertTrue(recentSnapshots[1].label.hasSuffix("2 players"))
        recentRows[0].tap()

        let detail = app.navigationBars[newest.game]
        XCTAssertTrue(detail.appears(within: 8))
        XCTAssertTrue(detail.staticTexts[newest.game].exists)
        XCTAssertFalse(app.scrollViews.staticTexts[newest.game].exists)
        detail.buttons["Back"].tap()

        let seeAll = app.buttons["See all 12 sessions"]
        XCTAssertTrue(seeAll.becomesHittable(within: 8))
        seeAll.tap()
        let allSessions = app.navigationBars["All Sessions"]
        XCTAssertTrue(allSessions.appears(within: 8))
        XCTAssertTrue(app.staticTexts["12 logged sessions"].exists)
        let oldestRow = app.staticTexts[oldest.game]
        for _ in 0..<4 {
            if oldestRow.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        XCTAssertTrue(oldestRow.isHittable)
        allSessions.buttons["Back"].tap()

        let logGame = app.buttons["Log game"]
        XCTAssertTrue(logGame.becomesHittable(within: 8))
        logGame.tap()
        XCTAssertTrue(app.navigationBars["Log a game"].appears(within: 8))
        XCTAssertTrue(app.buttons["Remove \(me.name)"].exists)
    }

    func testFullStatsReturnsToProfileRoot() throws {
        let me = Player(name: "Avery Sage", isMe: true)
        let session = GameSession(game: "Copper Canopy", entries: [Entry(playerID: me.id)])
        let app = try launch(JournalData(players: [me], sessions: [session]))
        defer { app.terminate() }

        let fullStats = app.buttons["Full stats"]
        XCTAssertTrue(fullStats.becomesHittable(within: 15))
        let meTab = app.tabBars.buttons["Me"]
        let historyTab = app.tabBars.buttons["History"]
        meTab.tap()
        let profile = app.navigationBars[me.name]
        XCTAssertTrue(profile.appears(within: 8))

        let allSessions = app.descendants(matching: .any).matching(identifier: "profile-all-sessions").firstMatch
        for _ in 0..<6 where !allSessions.isHittable { app.swipeUp(velocity: .fast) }
        XCTAssertTrue(allSessions.isHittable)
        allSessions.tap()
        XCTAssertTrue(app.navigationBars["All Sessions"].appears(within: 8))

        let sessionRow = app.descendants(matching: .any)
            .matching(identifier: "all-sessions-session-\(session.id.uuidString)").firstMatch
        XCTAssertTrue(sessionRow.becomesHittable(within: 8))
        sessionRow.tap()
        let detail = app.navigationBars[session.game]
        XCTAssertTrue(detail.appears(within: 8))

        historyTab.tap()
        XCTAssertTrue(fullStats.becomesHittable(within: 8))
        meTab.tap()
        XCTAssertTrue(detail.appears(within: 8))

        historyTab.tap()
        XCTAssertTrue(fullStats.becomesHittable(within: 8))
        fullStats.tap()
        XCTAssertTrue(profile.appears(within: 8))
        XCTAssertTrue(app.staticTexts["All time"].becomesHittable(within: 8))
        XCTAssertTrue(meTab.isSelected)
    }

    func testEmptyOverviewAtAccessibilitySize() throws {
        let app = try launch(JournalData(), contentSize: .accessibilityMedium)
        defer { app.terminate() }

        let heading = app.staticTexts["Last 30 days"]
        XCTAssertTrue(heading.appears(within: 15))
        let fullStats = app.buttons["Full stats"]
        let played = app.buttons["Games played"]
        let companions = app.buttons["Played with"]
        let rate = metric("Win rate", in: app)
        XCTAssertEqual(played.value as? String, "0")
        XCTAssertEqual(companions.value as? String, "0")
        XCTAssertEqual(rate.value as? String, "—")
        XCTAssertLessThan(heading.frame.maxY, fullStats.frame.minY)
        XCTAssertLessThan(played.frame.maxY, companions.frame.minY)
        XCTAssertLessThan(companions.frame.maxY, rate.frame.minY)
        XCTAssertTrue(app.staticTexts["No sessions yet"].exists)
        XCTAssertTrue(app.buttons["See all 0 sessions"].exists)

        XCTAssertTrue(played.isHittable)
        played.tap()
        let games = app.navigationBars["Games Played"]
        XCTAssertTrue(games.appears(within: 8))
        XCTAssertTrue(app.staticTexts["Last 30 days"].exists)
        XCTAssertTrue(app.staticTexts["No games yet"].exists)
        games.buttons.firstMatch.tap()
        for _ in 0..<3 where !companions.isHittable { app.swipeUp() }
        XCTAssertTrue(companions.isHittable)
        companions.tap()
        XCTAssertTrue(app.navigationBars["Players"].appears(within: 8))
        XCTAssertTrue(app.staticTexts["Last 30 days"].exists)
        XCTAssertTrue(app.staticTexts["Your gaming circle"].exists)
    }

    private func verifyScopedGames(in app: XCUIApplication, scopedSession: GameSession) {
        let tile = app.buttons["Games played"]
        tile.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.2)).tap()
        let games = app.navigationBars["Games Played"]
        XCTAssertTrue(games.appears(within: 8))
        XCTAssertTrue(app.staticTexts["Last 30 days"].exists)
        XCTAssertTrue(app.staticTexts["7 titles"].exists)
        XCTAssertFalse(app.buttons["game.static skies"].exists)

        let copper = app.buttons["game.copper canopy"]
        XCTAssertEqual(copper.value as? String, "2 sessions, 100% win rate")
        copper.tap()
        let history = app.navigationBars["Copper Canopy"]
        XCTAssertTrue(history.appears(within: 8))
        XCTAssertTrue(app.staticTexts["2 sessions, 100% win rate"].exists)
        let rows = app.buttons.matching(identifier: "game-session")
        let sessionRows = rows.allElementsBoundByIndex
        XCTAssertEqual(sessionRows.map { $0.value as? String },
                       ["1 player, Win", "2 players, No winner recorded"])
        sessionRows[1].tap()
        let detail = app.navigationBars[scopedSession.game]
        XCTAssertTrue(detail.buttons["session-actions"].appears(within: 8))
        XCTAssertTrue(app.staticTexts[scopedSession.notes].exists)
        detail.buttons.firstMatch.tap()
        XCTAssertTrue(rows.element(boundBy: 1).appears(within: 8))
        history.buttons.firstMatch.tap()
        games.buttons.firstMatch.tap()
        XCTAssertTrue(tile.becomesHittable(within: 8))
        XCTAssertTrue(app.tabBars.buttons["History"].isSelected)
    }

    private func verifyScopedPlayers(in app: XCUIApplication, companion: Player, olderGuest: Player,
                                     scopedSession: GameSession) {
        let tile = app.buttons["Played with"]
        XCTAssertTrue(tile.isHittable)
        tile.tap()
        let players = app.navigationBars["Players"]
        XCTAssertTrue(players.appears(within: 8))
        XCTAssertTrue(app.staticTexts["Last 30 days"].exists)
        XCTAssertFalse(app.staticTexts[olderGuest.name].exists)

        let row = app.cells.containing(.staticText, identifier: companion.name).firstMatch
        XCTAssertTrue(row.staticTexts["2 games together"].exists)
        row.tap()
        let player = app.navigationBars[companion.name]
        XCTAssertTrue(player.appears(within: 8))
        XCTAssertTrue(app.staticTexts["Last 30 days"].exists)
        XCTAssertEqual(metric("Games played", in: app).value as? String, "2")
        XCTAssertEqual(metric("Win rate", in: app).value as? String, "0%")
        XCTAssertTrue(app.staticTexts["You won 1 · \(companion.name) won 0"].exists)
        XCTAssertFalse(app.buttons["player.games-played"].exists)
        XCTAssertFalse(app.buttons["Played with"].exists)

        let sessions = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "player-session-"))
        let session = sessions["player-session-\(scopedSession.id.uuidString)"]
        for _ in 0..<4 {
            if session.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        XCTAssertTrue(session.isHittable)
        XCTAssertEqual(sessions.count, 2)
        session.tap()
        let detail = app.navigationBars[scopedSession.game]
        XCTAssertTrue(detail.appears(within: 8))
        XCTAssertTrue(app.staticTexts[scopedSession.notes].exists)
        detail.buttons.firstMatch.tap()
        player.buttons.firstMatch.tap()
        players.buttons.firstMatch.tap()
        XCTAssertTrue(tile.becomesHittable(within: 8))
        XCTAssertTrue(app.tabBars.buttons["History"].isSelected)
    }

    private func metric(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func launch(_ journal: JournalData, contentSize: UIContentSizeCategory = .large,
                        historyReferenceDate: Date? = nil) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName", contentSize.rawValue]
        app.launchEnvironment = [
            "TABLETOP_LEDGER_TEST_JOURNAL": try JSONEncoder().encode(journal).base64EncodedString(),
            "TABLETOP_LEDGER_TEST_JOURNAL_ID": UUID().uuidString
        ]
        if let historyReferenceDate {
            app.launchEnvironment["TABLETOP_LEDGER_TEST_HISTORY_DATE"] = String(historyReferenceDate.timeIntervalSince1970)
        }
        app.launch()
        return app
    }
}
