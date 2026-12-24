import XCTest

@MainActor
final class ProfileNavigationTests: XCTestCase {
    func testPlayedWithSelectsPlayersTab() throws {
        let me = Player(name: "Me", isMe: true)
        let dana = Player(name: "Synthetic Dana")
        let kai = Player(name: "Synthetic Kai")
        let rowan = Player(name: "Synthetic Rowan")
        let journal = JournalData(players: [me, dana, kai, rowan], sessions: [
            GameSession(game: "Synthetic game", entries: [
                Entry(playerID: me.id), Entry(playerID: dana.id), Entry(playerID: kai.id)
            ]),
            GameSession(game: "Synthetic rematch", entries: [
                Entry(playerID: me.id), Entry(playerID: dana.id)
            ]),
            GameSession(game: "Synthetic game without me", entries: [
                Entry(playerID: kai.id), Entry(playerID: rowan.id)
            ])
        ])

        let app = try launch(with: journal)
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.appears(within: 10))
        XCTAssertTrue(tabBar.buttons["History"].isSelected)
        XCTAssertTrue(app.buttons["Played with"].appears(within: 5))

        openPlayersFromProfile(in: app, count: 2)
        XCTAssertTrue(app.staticTexts[dana.name].appears(within: 5))
        XCTAssertTrue(app.staticTexts[kai.name].exists)
        XCTAssertTrue(app.staticTexts[rowan.name].exists)
    }

    private func launch(with journal: JournalData) throws -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = String(
            decoding: try JSONEncoder().encode(journal), as: UTF8.self
        )
        app.launch()
        return app
    }

    private func openPlayersFromProfile(in app: XCUIApplication, count: Int) {
        let profileTab = app.tabBars.buttons["Me"]
        XCTAssertTrue(profileTab.appears(within: 10))
        profileTab.tap()
        XCTAssertTrue(profileTab.isSelected)
        XCTAssertTrue(app.staticTexts["Your stats"].exists)

        let stat = app.buttons["Played with"]
        XCTAssertTrue(stat.appears(within: 5))
        XCTAssertEqual(stat.label, "Played with")
        XCTAssertEqual(stat.value as? String, String(count))
        XCTAssertTrue(stat.isHittable)
        stat.tap()

        XCTAssertTrue(app.navigationBars["Players"].appears(within: 5))
        XCTAssertTrue(app.tabBars.buttons["Players"].isSelected)
    }
}
