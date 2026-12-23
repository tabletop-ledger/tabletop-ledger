import XCTest
import UIKit

@MainActor
final class SessionEditorUITests: XCTestCase {
    private let me = Player(name: "Me", isMe: true)

    func testPhotoGallerySaveDiscardAndPaging() throws {
        // Reach both detail layouts without saving a series of progressively smaller drafts.
        let photo = SessionPhoto(data: UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12)).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 12, height: 12))
        })
        let single = GameSession(game: "One photo", entries: [Entry(playerID: me.id)], photos: [photo])
        let empty = GameSession(game: "Synthetic Photo Session", entries: [Entry(playerID: me.id)])
        let app = try launch(JournalData(players: [me], sessions: [single, empty]),
                             environment: ["TABLETOP_LEDGER_TEST_PHOTOS": "1"])
        let editor = app.scrollViews["session-editor-scroll"]
        let editorCount = editor.staticTexts["session-photo-count"]
        let detail = app.scrollViews["session-detail-scroll"]
        let savedCount = detail.staticTexts["session-photo-count"]

        openSession(single, in: app)
        XCTAssertTrue(savedCount.hasLabel("1 attached", within: 8))
        XCTAssertFalse(detail.scrollViews["session-photo-strip"].exists)
        XCTAssertEqual(detail.buttons["Photo 1"].identifier, "session-photo-\(photo.id.uuidString)")
        detail.buttons["Photo 1"].tap()
        XCTAssertTrue(app.navigationBars["1 of 1"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Previous photo"].exists)
        XCTAssertFalse(app.buttons["Next photo"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars[single.game].waitForExistence(timeout: 8))
        app.returnToHistoryFromSession()

        openSession(empty, in: app)
        XCTAssertTrue(detail.staticTexts["Players & scores"].waitForExistence(timeout: 8))
        XCTAssertFalse(savedCount.exists)
        XCTAssertFalse(detail.staticTexts["Session photos"].exists)
        editSession(in: app)
        XCTAssertTrue(editorCount.hasLabel("Optional", within: 8))
        editor.buttons["Choose photos"].tap()
        XCTAssertTrue(editorCount.hasLabel("2 attached", within: 8))
        let firstPhoto = editor.buttons["Photo 1"]
        let secondPhoto = editor.buttons["Photo 2"]
        let first = firstPhoto.identifier
        let second = secondPhoto.identifier
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(firstPhoto.isSelected)
        XCTAssertFalse(secondPhoto.isSelected)

        let secondActions = editor.buttons["Actions for photo 2"]
        let setMain = app.buttons["Set as Main Image"]
        let delete = app.buttons["Delete Image"]
        secondActions.tap()
        XCTAssertTrue(setMain.becomesHittable(within: 5))
        XCTAssertTrue(delete.isEnabled)
        attachScreenshot(of: app, named: "GH123-Set-Main")
        setMain.tap()
        XCTAssertTrue(secondPhoto.becomesSelected(within: 5))
        XCTAssertFalse(firstPhoto.isSelected)
        XCTAssertEqual(secondActions.value as? String, "Main image")
        let camera = editor.buttons["Take photo"]
        XCTAssertTrue(camera.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        camera.tap()
        XCTAssertTrue(editorCount.hasLabel("3 attached", within: 8))
        let third = editor.buttons["Photo 3"].identifier
        XCTAssertNotEqual(third, second)
        XCTAssertTrue(secondPhoto.isSelected)
        XCTAssertEqual(firstPhoto.identifier, first)
        XCTAssertEqual(secondPhoto.identifier, second)
        attachScreenshot(of: app, named: "GH122-Session-Photo-Editor")

        app.tapSaveSession()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars[empty.game].waitForExistence(timeout: 8))
        XCTAssertTrue(savedCount.hasLabel("3 attached", within: 8))
        XCTAssertEqual(detail.buttons["Photo 1"].identifier, first)
        XCTAssertEqual(detail.buttons["Photo 2"].identifier, second)
        XCTAssertEqual(detail.buttons["Photo 3"].identifier, third)
        XCTAssertFalse(detail.buttons["Actions for photo 1"].exists)
        attachScreenshot(of: app, named: "GH122-Saved-Session-Gallery")
        detail.buttons["Photo 3"].tap()
        XCTAssertTrue(app.navigationBars["3 of 3"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Next photo"].isEnabled)
        let previous = app.buttons["Previous photo"]
        XCTAssertTrue(previous.becomesHittable(within: 8))
        previous.tap()
        XCTAssertTrue(app.navigationBars["2 of 3"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Next photo"].isEnabled)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars[empty.game].waitForExistence(timeout: 8))

        app.terminate()
        app.launchEnvironment.removeValue(forKey: "TABLETOP_LEDGER_TEST_JOURNAL_JSON")
        app.launch()
        let recent = recentSession(empty.game, in: app)
        XCTAssertTrue(recent.becomesHittable(within: 15))
        let rowID = "all-sessions-session-\(empty.id.uuidString)"
        attachScreenshot(of: app, named: "GH123-History")
        let seeAll = app.buttons["See all 2 sessions"]
        reveal(seeAll, in: app)
        seeAll.tap()
        let row = app.descendants(matching: .any).matching(identifier: rowID).firstMatch
        XCTAssertTrue(row.becomesHittable(within: 8))
        attachScreenshot(of: app, named: "GH123-All-Sessions")
        row.tap()

        // Check the reopened cover, its menu and removal fallback in the same draft.
        // Store regressions exercise non-cover deletion and exact discard-byte preservation.
        editSession(in: app)
        XCTAssertTrue(secondPhoto.becomesSelected(within: 5))
        XCTAssertEqual(secondPhoto.identifier, second)
        secondActions.tap()
        let current = app.buttons["Currently the Main Image"]
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertFalse(current.isEnabled)
        XCTAssertFalse(setMain.exists)
        XCTAssertTrue(delete.becomesHittable(within: 5))
        attachScreenshot(of: app, named: "GH123-Current-Main")
        delete.tap()
        XCTAssertTrue(editorCount.hasLabel("2 attached", within: 8))
        XCTAssertTrue(firstPhoto.isSelected)
        XCTAssertEqual(firstPhoto.identifier, first)
        XCTAssertEqual(secondPhoto.identifier, third)
        discardChanges(in: app)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars[empty.game].buttons["session-actions"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(savedCount.hasLabel("3 attached", within: 8))
        XCTAssertEqual(detail.buttons["Photo 2"].identifier, second)
    }

    func testExpansionsForLinkedRecentAndOfflineEdit() throws {
        let link = BGDBReference(id: "maple", yearPublished: 2025)
        let prior = GameSession(game: "Maple Hollow", bgdb: link,
                                expansions: [SessionExpansion(bgdbID: "1", name: "Garden Market")],
                                date: .distantPast, entries: [Entry(playerID: me.id)])
        let app = try launch(JournalData(players: [me], sessions: [prior]), environment: [
            "TABLETOP_LEDGER_TEST_EXPANSIONS": """
            {"data":{"id":"maple","relations":{"expansions":[
                {"id":"1","name":"Garden Market"}, {"id":"2","name":"Lantern Walk"},
                {"id":"3","name":"Riverboats"}, {"id":"4","name":"Spring Festival"},
                {"id":"5","name":"Winter Lights"}
            ]}}}
            """
        ])
        let log = app.buttons["Log game"]
        XCTAssertTrue(log.becomesHittable(within: 10))
        log.tap()
        let title = app.textFields["Game name"]
        XCTAssertTrue(title.becomesHittable(within: 8))
        title.tap()
        app.buttons["Maple Hollow (2025)"].tap()
        let row = app.buttons["Expansions played"]
        XCTAssertTrue(row.becomesHittable(within: 8))
        XCTAssertEqual(row.value as? String, "Optional")
        captureExpansions(app, "row")
        row.tap()
        let lantern = app.buttons["Lantern Walk"]
        XCTAssertTrue(lantern.becomesHittable(within: 8))
        XCTAssertFalse(app.buttons["Garden Market"].isSelected)
        XCTAssertTrue(app.links["Data from theboardgamedb.com"].exists)
        lantern.tap()
        app.buttons["Riverboats"].tap()
        XCTAssertTrue(lantern.isSelected)
        XCTAssertTrue(app.buttons["Riverboats"].isSelected)
        captureExpansions(app, "picker")
        app.buttons["Done"].tap()
        XCTAssertTrue(row.becomesHittable(within: 8))
        XCTAssertEqual(row.value as? String, "2 selected, Lantern Walk, Riverboats")
        captureExpansions(app, "selected")
        app.tapSaveSession()
        let detail = app.scrollViews["session-detail-scroll"]
        XCTAssertTrue(detail.staticTexts["Lantern Walk, Riverboats"].appears(within: 8))

        app.terminate()
        app.launchEnvironment.removeValue(forKey: "TABLETOP_LEDGER_TEST_JOURNAL_JSON")
        app.launchEnvironment["TABLETOP_LEDGER_TEST_EXPANSIONS"] = "offline"
        app.launch()
        openSession(prior, in: app) // The first row with this title is the newly logged play.
        editSession(in: app)
        XCTAssertTrue(row.becomesHittable(within: 8))
        row.tap()
        XCTAssertTrue(lantern.becomesSelected(within: 8))
        XCTAssertTrue(app.staticTexts["You’re offline. Your saved expansions are still here."].exists)
        app.buttons["Riverboats"].tap()
        enter("Solstice Pack\n", into: app.textFields["Expansion name"], in: app)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["2 selected"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(row.becomesHittable(within: 8))
        XCTAssertEqual(row.value as? String, "2 selected, Lantern Walk, Solstice Pack")
        row.tap()
        XCTAssertTrue(lantern.becomesSelected(within: 8))
        captureExpansions(app, "offline")
        lantern.tap()
        app.navigationBars["Expansions played"].buttons["Cancel"].tap()
        XCTAssertTrue(row.becomesHittable(within: 8))
        XCTAssertEqual(row.value as? String, "2 selected, Lantern Walk, Solstice Pack")
        app.tapSaveSession()
        XCTAssertTrue(detail.staticTexts["Lantern Walk, Solstice Pack"].appears(within: 8))
        captureExpansions(app, "detail")
    }

    func testEmptyExpansionsAndManualTitle() throws {
        let app = try launch(JournalData(players: [me]), environment: [
            "TABLETOP_LEDGER_TEST_CATALOG": #"{"data":[{"kind":"game","id":"bay","name":"Willow Bay"}]}"#,
            "TABLETOP_LEDGER_TEST_EXPANSIONS": #"{"data":{"id":"bay","relations":{"expansions":[]}}}"#
        ])
        let log = app.buttons["Log game"]
        XCTAssertTrue(log.becomesHittable(within: 10))
        log.tap()
        let title = app.textFields["Game name"]
        XCTAssertTrue(title.becomesHittable(within: 8))
        enter("Wi", into: title, in: app)
        let game = app.buttons["Willow Bay"]
        XCTAssertTrue(game.becomesHittable(within: 8))
        game.tap()
        let row = app.buttons["Expansions played"]
        XCTAssertTrue(row.becomesHittable(within: 8))
        row.tap()
        let empty = app.staticTexts["No expansions listed for this game."]
        XCTAssertTrue(empty.appears(within: 8))
        XCTAssertFalse(app.buttons["Add"].isEnabled)
        captureExpansions(app, "empty")
        let name = app.textFields["Expansion name"]
        enter("Lighthouse", into: name, in: app)
        app.buttons["Add"].tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(row.becomesHittable(within: 8))
        XCTAssertEqual(row.value as? String, "1 selected, Lighthouse")
        enter("Orchard\n", into: title, in: app, replacing: "Willow Bay")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        XCTAssertEqual(row.value as? String, "Optional")
        row.tap()
        XCTAssertTrue(name.becomesHittable(within: 8))
        XCTAssertFalse(empty.exists)
        enter("The Mill\n", into: name, in: app)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        app.buttons["Done"].tap()
        app.tapSaveSession()
        declineFirstSaveSync(in: app)
        XCTAssertTrue(app.scrollViews["session-detail-scroll"].staticTexts["The Mill"].appears(within: 8))
    }

    private func declineFirstSaveSync(in app: XCUIApplication) {
        let decline = app.buttons["Not now"]
        XCTAssertTrue(decline.becomesHittable(within: 8))
        decline.tap()
        XCTAssertTrue(decline.waitForNonExistence(timeout: 5))
    }

    private func captureExpansions(_ app: XCUIApplication, _ state: String) {
        captureEvidence("expansions-\(state)", screenshot: app.screenshot())
    }

    func testCatalogSelectionAndLinkedRecent() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = UUID().uuidString
        app.launchEnvironment["TABLETOP_LEDGER_TEST_ANALYTICS"] = "record"
        app.launchEnvironment["TABLETOP_LEDGER_TEST_CATALOG"] = """
        {"data":[
            {"kind":"expansion","id":"extra","name":"Dune Extra"},
            {"kind":"game","id":"edition-a","name":"Dune","yearPublished":2019},
            {"kind":"game","id":"edition-b","name":"Dune","yearPublished":1979},
            {"kind":"game","id":"edition-c","name":"Dune","yearPublished":1984}
        ]}
        """
        app.launch()
        defer { app.terminate() }

        let title = app.textFields["Game name"]
        let choice = app.buttons["Dune (1979)"]
        func startEntry() {
            let log = app.buttons["Log game"]
            XCTAssertTrue(log.becomesHittable(within: 10))
            log.tap()
            XCTAssertTrue(title.becomesHittable(within: 8))
            title.tap()
        }
        func chooseEdition() {
            XCTAssertTrue(choice.becomesHittable(within: 5))
            choice.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
            XCTAssertEqual(title.value as? String, "Dune")
            XCTAssertFalse(choice.exists)
        }

        startEntry()
        XCTAssertTrue(app.staticTexts["Searches go to The Board Game Database."].appears(within: 5))
        title.typeText("Du")
        XCTAssertTrue(choice.appears(within: 5))
        XCTAssertTrue(app.buttons["Dune (2019)"].exists)
        XCTAssertTrue(app.buttons["Dune (1984)"].exists)
        XCTAssertFalse(app.buttons["Dune Extra"].exists)
        XCTAssertTrue(app.links["Data from theboardgamedb.com"].exists)
        attachScreenshot(of: app, named: "CatalogSuggestions")
        chooseEdition()
        app.tapSaveSession()
        declineFirstSaveSync(in: app)
        XCTAssertTrue(app.navigationBars["Dune"].appears(within: 8))

        app.returnToHistoryFromSession()
        startEntry()
        title.typeText("Dusk")
        XCTAssertTrue(choice.becomesHittable(within: 5))
        app.keyboards.firstMatch.buttons["Done"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
        app.tapSaveSession()
        XCTAssertTrue(app.navigationBars["Dusk"].appears(within: 8))

        app.terminate()
        app.launchEnvironment.removeValue(forKey: "TABLETOP_LEDGER_TEST_CATALOG")
        app.launchEnvironment["TABLETOP_LEDGER_VERIFY_ANALYTICS"] = [
            "session_draft_started/manual", "session_created/manual/catalog_search",
            "catalog_search_summary/selected", "session_opened/after_save",
            "feature_prompt/sync/shown", "feature_prompt/sync/skip",
            "session_draft_started/manual", "session_created/manual/manual/results_shown",
            "catalog_search_summary/results_shown", "session_opened/after_save"
        ].joined(separator: ",")
        app.launch()
        startEntry()
        XCTAssertTrue(app.staticTexts["Recent games"].appears(within: 5))
        XCTAssertFalse(app.buttons["Dune (2019)"].exists)
        // This is the actual Recents selection, without typing a query. The
        // Foundation catalog suite verifies saving the chosen link and analytics.
        chooseEdition()
    }

    func testRecentTitlesAndManualEntry() throws {
        let riverglass = GameSession(game: "Riverglass Relay", entries: [Entry(playerID: me.id)])
        // Exercise the wrapping layout on a phone without a second suggestion flow.
        let glasswind = GameSession(game: "Glasswind Orchard and the Moonlit Market", entries: [Entry(playerID: me.id)])
        let app = try launch(JournalData(players: [me], sessions: [riverglass, glasswind]))
        let logGame = app.buttons["Log game"]
        XCTAssertTrue(logGame.becomesHittable(within: 10))
        logGame.tap()
        let title = app.textFields["Game name"]
        let recentGames = app.staticTexts["Recent games"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(title.becomesHittable(within: 8))
        XCTAssertFalse(recentGames.exists)
        title.tap()
        XCTAssertTrue(keyboard.appears(within: 5))
        XCTAssertTrue(recentGames.appears(within: 5))
        title.typeText("gLaSs")
        let suggestion = app.buttons[riverglass.game]
        XCTAssertTrue(suggestion.becomesHittable(within: 5))
        let other = app.buttons[glasswind.game]
        XCTAssertTrue(other.becomesHittable(within: 5))
        XCTAssertFalse(suggestion.frame.intersects(other.frame))
        suggestion.tap()
        XCTAssertEqual(title.value as? String, riverglass.game)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 15), "Selecting a title should dismiss the keyboard")
        XCTAssertFalse(recentGames.exists)

        let manualTitle = "Atlas of Glass"
        enter(manualTitle, into: title, in: app, replacing: riverglass.game)
        XCTAssertTrue(recentGames.waitForNonExistence(timeout: 5), "An unmatched title should hide suggestions")
        let done = keyboard.buttons["Done"]
        XCTAssertTrue(done.becomesHittable(within: 5))
        done.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 15), "Done should dismiss the keyboard")
        XCTAssertEqual(title.value as? String, manualTitle)
        app.tapSaveSession()
        let detail = app.navigationBars[manualTitle]
        XCTAssertTrue(detail.staticTexts[manualTitle].appears(within: 8))
        app.returnToHistoryFromSession()
        XCTAssertTrue(app.buttons["See all 3 sessions"].appears(within: 8))
        for name in [manualTitle, riverglass.game, glasswind.game] {
            XCTAssertTrue(recentSession(name, in: app).exists)
        }
    }

    private func connectionFixture(_ mode: String, largeText: Bool = false) throws -> (XCUIApplication, GameSession) {
        let host = Player(name: "Rowan Pine", isMe: true)
        let first = Player(name: "Cora Moss")
        let guest = Player(name: "Cora Moss")
        let third = Player(name: "Finch Reed")
        let session = GameSession(game: "Orchard Paths", entries: [
            Entry(playerID: host.id, score: "42"), Entry(playerID: guest.id, score: "57", isWinner: true),
            Entry(playerID: third.id, score: "38")
        ], rating: 4)
        let fourth = Player(name: "Ember Lake")
        var sessions = [session]
        if mode == "requests" {
            for (index, player) in [third, fourth].enumerated() {
                sessions.append(GameSession(game: index == 0 ? "Pine Harbor" : "Wildflower Trail",
                                            date: Calendar.current.date(byAdding: .day, value: -7 * (index + 1), to: session.date)!,
                                            entries: [Entry(playerID: host.id, score: "52", isWinner: true),
                                                      Entry(playerID: player.id, score: "39")]))
            }
        }
        let app = try launch(JournalData(players: [host, first, guest, third, fourth], sessions: sessions),
                             environment: ["TABLETOP_LEDGER_TEST_CONNECTIONS": mode,
                                           "TABLETOP_LEDGER_TEST_CONTACTS": #"["Cora Lake"]"#], largeText: largeText)
        return (app, session)
    }

    func testConnectionPickerAndInviteReview() throws {
        let (app, _) = try connectionFixture("connected")
        let logGame = app.buttons["Log game"]
        XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 15))
        logGame.tap()
        XCTAssertTrue(app.navigationBars["Log a game"].waitForExistence(timeout: 8))
        enter("Fern Garden\n", into: app.textFields["Game name"], in: app)
        enter("44\n", into: app.textFields["Score for Rowan Pine"], in: app)
        let search = app.textFields["player-search"]
        reveal(search, in: app)
        search.tap()
        let connected = app.buttons["Add Cora Moss (2)"]
        let other = app.buttons["Add Cora Moss (1)"]
        XCTAssertTrue(connected.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(connected.value as? String, "Connected for sharing")
        XCTAssertEqual(other.value as? String, "Played before")
        attachScreenshot(of: app, named: "issue-118-recent")
        search.typeText("Cora")
        let contact = app.buttons["Add Cora Lake"]
        XCTAssertTrue(contact.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(contact.value as? String, "Contacts")
        XCTAssertEqual(connected.value as? String, "Connected for sharing")
        XCTAssertEqual(other.value as? String, "Played before")
        XCTAssertEqual(app.buttons.matching(identifier: "Add Cora Moss (2)").count, 1)
        attachScreenshot(of: app, named: "issue-118-picker")
        connected.tap()
        XCTAssertTrue(app.textFields["Score for Cora Moss (2)"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["invite-connected-player"].exists)
        enter("Cora", into: search, in: app)
        let chosen = app.buttons["Cora Moss (2)"]
        XCTAssertTrue(chosen.waitForExistence(timeout: 6))
        XCTAssertFalse(chosen.isEnabled)
        search.typeText("\n")
        enter("51\n", into: app.textFields["Score for Cora Moss (2)"], in: app)
        app.buttons["Winner for Cora Moss (2)"].tap()
        app.tapSaveSession()
        let invite = app.buttons["invite-to-session"]
        XCTAssertTrue(invite.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertFalse(app.buttons["invite-connected-player"].exists)
        XCTAssertFalse(app.buttons["manage-session-access"].exists)
        attachScreenshot(of: app, named: "issue-118-saved-invite")
        invite.tap()
        XCTAssertTrue(app.navigationBars["Invite to session"].waitForExistence(timeout: 8))
        let review = app.buttons["group-invitations"]
        let player = app.buttons["invite-player-1"]
        XCTAssertTrue(player.label.contains("Connected"))
        XCTAssertFalse(review.isEnabled)
        player.tap()
        XCTAssertTrue(app.buttons["invite-suggest-1"].isSelected)
        XCTAssertFalse(app.textFields["invite-email-1"].exists)
        review.tap()
        let bar = app.navigationBars["Review invitations"]
        XCTAssertTrue(bar.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Cora Moss (2)"].exists)
        XCTAssertTrue(app.staticTexts["“Did you play as Cora Moss?”"].exists)
        XCTAssertTrue(app.staticTexts["Player 2 · Score 51"].exists)
        attachScreenshot(of: app, named: "issue-217-suggestion")
        XCTAssertEqual(app.buttons["create-invitations"].label, "Create 1 invitation")
        bar.buttons.firstMatch.tap()
        XCTAssertTrue(review.wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.buttons["invite-viewer-1"].tap()
        review.tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["View only"].exists)
        XCTAssertFalse(app.staticTexts["“Did you play as Cora Moss?”"].exists)
        XCTAssertEqual(app.buttons["create-invitations"].label, "Create 1 invitation")
        attachScreenshot(of: app, named: "issue-217-view-only")
        bar.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["invite-viewer-1"].isSelected)
        app.buttons["invite-suggest-1"].tap()
        XCTAssertTrue(app.buttons["invite-suggest-1"].isSelected)
        XCTAssertFalse(app.buttons["Choose someone else"].exists)
        app.navigationBars["Invite to session"].buttons.firstMatch.tap()
        XCTAssertTrue(invite.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["manage-session-access"].exists)
    }

    func testContactNamesakeRequiresExplicitReuse() throws {
        let player = Player(name: "Noor Finch")
        let saved = GameSession(game: "River Market", entries: [Entry(playerID: me.id), Entry(playerID: player.id)])
        let app = try launch(JournalData(players: [me, player], sessions: [saved]),
                             environment: ["TABLETOP_LEDGER_TEST_CONNECTIONS": "connected",
                                           "TABLETOP_LEDGER_TEST_CONTACTS": #"["Noor Finch"]"#])
        let logGame = app.buttons["Log game"]
        XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 15))
        logGame.tap()
        XCTAssertTrue(app.navigationBars["Log a game"].waitForExistence(timeout: 8))
        enter("River Walk\n", into: app.textFields["Game name"], in: app)
        enter("Noor", into: app.textFields["player-search"], in: app)
        let contact = app.buttons.matching(NSPredicate(format: "label == %@ AND value == %@", "Add Noor Finch", "Contacts")).firstMatch
        XCTAssertTrue(contact.wait(for: \.isHittable, toEqual: true, timeout: 6))
        contact.tap()
        let different = app.buttons["Add as a different player"]
        XCTAssertTrue(different.wait(for: \.isHittable, toEqual: true, timeout: 6))
        different.tap()
        XCTAssertTrue(app.textFields["Score for Noor Finch (2)"].waitForExistence(timeout: 6))
        app.tapSaveSession()
        XCTAssertTrue(app.buttons["invite-to-session"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["invite-connected-player"].exists)
    }

    func testDecliningConnectionKeepsRecapAndStatsChoice() throws {
        let (app, _) = try connectionFixture("confirm")
        let row = app.buttons["history-shared-session"]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        reveal(row, in: app)
        row.tap()
        let decline = app.buttons["Decline"]
        XCTAssertTrue(decline.wait(for: \.isHittable, toEqual: true, timeout: 8))
        decline.tap()
        XCTAssertTrue(decline.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Shared session"].exists)
        XCTAssertTrue(app.staticTexts["Birch Isles"].exists)
        XCTAssertTrue(app.buttons["count-shared-session"].exists)
        XCTAssertFalse(app.buttons["stop-counting"].exists)
    }

    func testAskForConnectionAfterAcceptance() throws {
        let (app, session) = try connectionFixture("ask")
        openSession(session, in: app)
        app.buttons["invite-to-session"].tap()
        let ask = app.buttons["Ask to connect"]
        XCTAssertTrue(ask.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(app.staticTexts["Remember Cora Moss (2)?"].exists)
        attachScreenshot(of: app, named: "issue-118-ask")
        ask.tap()
        XCTAssertTrue(app.staticTexts["Pending"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["Cancel request for Cora Moss (2)"].exists)
        XCTAssertFalse(ask.exists)
        attachScreenshot(of: app, named: "issue-220-session")
        XCTAssertTrue(app.buttons["manage-session-access"].exists)
        app.navigationBars["Invite to session"].buttons.firstMatch.tap()
        app.returnToHistoryFromSession()
        openConnections(in: app, incoming: false)
        XCTAssertFalse(ask.exists)
        let cancel = app.buttons["Cancel request for Cora Moss (2)"]
        XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 6))
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 6))
    }

    private func openConnections(in app: XCUIApplication, incoming: Bool) {
        let me = app.tabBars.buttons["Me"]
        XCTAssertTrue(me.wait(for: \.isHittable, toEqual: true, timeout: 12))
        me.tap()
        XCTAssertEqual(me.value as? String ?? "", "")
        if incoming { attachScreenshot(of: app, named: "issue-220-me") }
        app.openSharingSettings()
    }

    func testManualRequestRemainsAfterDismissingSuggestionAndCancelsFromSession() throws {
        let (app, session) = try connectionFixture("ask")
        openSession(session, in: app)
        app.buttons["invite-to-session"].tap()
        let later = app.buttons["Not now"]
        XCTAssertTrue(later.wait(for: \.isHittable, toEqual: true, timeout: 6))
        later.tap()
        XCTAssertFalse(app.buttons["Ask to connect"].exists)
        app.navigationBars["Invite to session"].buttons.firstMatch.tap()
        app.returnToHistoryFromSession()
        openConnections(in: app, incoming: false)
        let ask = app.buttons["Ask to connect"]
        XCTAssertTrue(ask.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.staticTexts["Cora Moss (2)"].exists)
        XCTAssertTrue(app.staticTexts["Player 2 · Score 57 · Winner"].exists)
        ask.tap()
        let cancel = app.buttons["Cancel request for Cora Moss (2)"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        XCTAssertFalse(ask.exists)
        app.navigationBars["Sharing connections"].buttons.firstMatch.tap()
        XCTAssertEqual(app.buttons["sharing-connections"].value as? String ?? "", "")
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        app.tabBars.buttons["History"].tap()
        openSession(session, in: app)
        app.buttons["invite-to-session"].tap()
        XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 5))
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["manage-session-access"].exists)
    }

    func testReplyFromMeClearsBadgeWithoutChangingRecapParticipation() throws {
        let (app, _) = try connectionFixture("requests")
        openConnections(in: app, incoming: true)
        let connect = app.buttons["Connect"]
        XCTAssertTrue(connect.wait(for: \.isHittable, toEqual: true, timeout: 6))
        XCTAssertTrue(app.staticTexts["Hazel Brooke wants to remember you as Rowan for future invites."].exists)
        XCTAssertTrue(app.buttons["View recap for Birch Isles"].exists)
        XCTAssertTrue(app.buttons["Decline"].exists)
        attachScreenshot(of: app, named: "issue-220-reply")
        connect.tap()
        XCTAssertTrue(connect.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Needs your reply"].exists)
        XCTAssertTrue(app.buttons["Disconnect from Hazel Brooke"].exists)
        app.navigationBars["Sharing connections"].buttons.firstMatch.tap()
        let settingsLink = app.buttons["sharing-connections"]
        XCTAssertTrue(settingsLink.waitForExistence(timeout: 6))
        XCTAssertEqual(settingsLink.value as? String ?? "", "")
        attachScreenshot(of: app, named: "issue-220-resolved")
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        app.tabBars.buttons["History"].tap()
        let row = app.buttons["history-shared-session"]
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        reveal(row, in: app)
        row.tap()
        XCTAssertTrue(app.buttons["count-shared-session"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Decline"].exists)
    }

    func testDeclineInlineAtAccessibilitySize() throws {
        let (app, _) = try connectionFixture("requests", largeText: true)
        openConnections(in: app, incoming: false)
        let decline = app.buttons["Decline"]
        let connect = app.buttons["Connect"]
        XCTAssertTrue(decline.waitForExistence(timeout: 8))
        reveal(decline, in: app)
        XCTAssertGreaterThanOrEqual(decline.frame.height, 44)
        XCTAssertLessThan(decline.frame.maxY, connect.frame.minY)
        XCTAssertLessThanOrEqual(connect.frame.maxX, app.frame.maxX)
        decline.tap()
        XCTAssertTrue(decline.waitForNonExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["Needs your reply"].exists)
        XCTAssertTrue(app.buttons["Ask to connect"].exists)
        app.navigationBars["Sharing connections"].buttons.firstMatch.tap()
        let link = app.buttons["sharing-connections"]
        XCTAssertTrue(link.waitForExistence(timeout: 6))
        XCTAssertEqual(link.value as? String ?? "", "")
    }

    func testDeclineFromLinkedRecapClearsMeAndPreservesOutgoingRequests() throws {
        let (app, _) = try connectionFixture("requests")
        openConnections(in: app, incoming: true)
        app.buttons["View recap for Birch Isles"].tap()
        XCTAssertTrue(app.navigationBars["Shared session"].waitForExistence(timeout: 6))
        app.buttons["Decline"].tap()
        XCTAssertTrue(app.buttons["Decline"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["count-shared-session"].exists)
        app.navigationBars["Shared session"].buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Players you can ask"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["Needs your reply"].exists)
        XCTAssertTrue(app.buttons["Ask to connect"].exists)
        let cancel = app.buttons["Cancel request for Finch Reed"]
        XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 6))
        attachScreenshot(of: app, named: "issue-220-ask")
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 6))
        app.navigationBars["Sharing connections"].buttons.firstMatch.tap()
        XCTAssertEqual(app.buttons["sharing-connections"].value as? String ?? "", "")
    }

    func testConnectAndDisconnectWithoutCounting() throws {
        let (app, _) = try connectionFixture("confirm")
        let row = app.buttons["history-shared-session"]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        reveal(row, in: app)
        row.tap()
        let connect = app.buttons["Connect"]
        XCTAssertTrue(connect.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(app.buttons["Decline"].exists)
        attachScreenshot(of: app, named: "issue-118-confirm")
        connect.tap()
        XCTAssertTrue(connect.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["count-shared-session"].exists)
        XCTAssertFalse(app.buttons["stop-counting"].exists)
        app.navigationBars["Shared session"].buttons.firstMatch.tap()

        let players = app.tabBars.buttons["Players"]
        XCTAssertTrue(players.wait(for: \.isHittable, toEqual: true, timeout: 8))
        players.tap()
        let connected = app.buttons["Cora Moss (2)"]
        XCTAssertTrue(connected.waitForExistence(timeout: 8))
        XCTAssertTrue(connected.images["link"].exists)
        XCTAssertTrue(connected.staticTexts["Connected for sharing"].exists)
        let count = connected.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '1 '")).firstMatch.label
        XCTAssertEqual(connected.value as? String, "Connected for sharing, \(count)")
        XCTAssertTrue(app.buttons["Cora Moss (1), 0 games together"].exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "Connected for sharing").count, 1)

        let profile = app.tabBars.buttons["Me"]
        XCTAssertTrue(profile.wait(for: \.isHittable, toEqual: true, timeout: 8))
        profile.tap()
        app.buttons["profile-settings"].tap()
        app.buttons["sharing-connections"].tap()
        let owner = app.buttons["Disconnect from Cora Moss (2)"]
        let guest = app.buttons["Disconnect from Owner of Birch Isles"]
        XCTAssertTrue(owner.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(guest.isHittable)
        attachScreenshot(of: app, named: "issue-118-disconnect")
        guest.tap()
        XCTAssertTrue(guest.waitForNonExistence(timeout: 5))
        XCTAssertTrue(owner.exists)
        owner.tap()
        XCTAssertTrue(owner.waitForNonExistence(timeout: 5))
        // The accepted invitation stays eligible for a fresh, explicit request from Me.
        XCTAssertTrue(app.buttons["Ask to connect"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Players you invite"].exists)
        XCTAssertFalse(app.staticTexts["People who invite you"].exists)
        XCTAssertFalse(app.staticTexts["Sent requests"].exists)

        app.navigationBars["Sharing connections"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        XCTAssertTrue(players.wait(for: \.isHittable, toEqual: true, timeout: 8))
        players.tap()
        let disconnected = app.buttons["Cora Moss (2), \(count)"]
        XCTAssertTrue(disconnected.waitForExistence(timeout: 8))
        XCTAssertFalse(disconnected.staticTexts["Connected for sharing"].exists)
        XCTAssertFalse(disconnected.images["link"].exists)
    }

    func testPlayerSearchAddsContactAndJournalPlayer() throws {
        let guest = Player(name: "Calla Moss")
        let session = GameSession(game: "Synthetic roster", entries: [Entry(playerID: me.id, score: "17")])
        let app = try launch(JournalData(players: [me, guest], sessions: [session]),
                             environment: ["TABLETOP_LEDGER_TEST_CONTACTS": #"["Callum Alder"]"#])
        openSession(session, in: app)
        editSession(in: app)
        let score = app.textFields["Score for Me"]
        XCTAssertEqual(score.value as? String, "17")
        enter("71\n", into: score, in: app, replacing: "17")
        addPlayersFromSearch(in: app)
        app.tapSaveSession()
        XCTAssertTrue(app.scrollViews["session-editor-scroll"].waitForNonExistence(timeout: 8))
        let detail = app.scrollViews["session-detail-scroll"]
        XCTAssertTrue(detail.staticTexts["71"].waitForExistence(timeout: 8))
        XCTAssertTrue(detail.staticTexts["Callum Alder"].exists)
        XCTAssertTrue(detail.staticTexts["Calla Moss"].exists)
        XCTAssertEqual(detail.staticTexts.matching(identifier: "No score").count, 2)
    }

    private func addPlayersFromSearch(in app: XCUIApplication) {
        let search = app.textFields["player-search"]
        let keyboard = app.keyboards.firstMatch
        enter("  cAl  ", into: search, in: app)
        let journalMatch = app.buttons["Add Calla Moss"]
        let contactMatch = app.buttons["Add Callum Alder"]
        XCTAssertTrue(journalMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(contactMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(journalMatch.value as? String, "Played before")
        XCTAssertEqual(contactMatch.value as? String, "Contacts")
        attachEditor("GH85-Player-Search-Matches", in: app)

        contactMatch.tap()
        assertBlank(app.textFields["Score for Callum Alder"])
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10))
        assertBlank(search)

        enter("callum", into: search, in: app)
        let inGame = app.buttons["Callum Alder"]
        XCTAssertTrue(inGame.waitForExistence(timeout: 5))
        XCTAssertEqual(inGame.value as? String, "In this game")
        XCTAssertFalse(inGame.isEnabled)
        XCTAssertEqual(app.buttons.matching(identifier: "Callum Alder").count, 1)
        app.buttons["Clear player search"].tap()
        XCTAssertTrue(keyboard.exists)
        assertBlank(search)
        XCTAssertTrue(journalMatch.exists)
        search.typeText("\n")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10))
        XCTAssertFalse(journalMatch.exists)

        enter("moss", into: search, in: app)
        XCTAssertTrue(journalMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        journalMatch.tap()
        assertBlank(app.textFields["Score for Calla Moss"])
    }

    private func launch(_ journal: JournalData, environment: [String: String] = [:],
                        largeText: Bool = false) throws -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if largeText { app.launchArguments.append("--test-accessibility-text-size") }
        app.launchEnvironment = environment
        // Seed once so relaunches exercise the journal saved by the editor.
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = "temporary"
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_JSON"] = String(decoding: try JSONEncoder().encode(journal), as: UTF8.self)
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] = UUID().uuidString
        app.launch()
        addTeardownBlock { app.terminate() }
        return app
    }

    private func openSession(_ session: GameSession, in app: XCUIApplication) {
        let row = recentSession(session.game, in: app)
        XCTAssertTrue(row.appears(within: 15))
        reveal(row, in: app)
        row.tap()
        XCTAssertTrue(app.navigationBars[session.game].appears(within: 8))
    }

    private func recentSession(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                                  "history-session-", "\(title),"))
            .firstMatch
    }

    private func discardChanges(in app: XCUIApplication) {
        app.buttons["Cancel"].tap()
        app.buttons["Discard changes"].tap()
    }

    private func editSession(in app: XCUIApplication) {
        app.openSessionActionsMenu()
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.becomesHittable(within: 8))
        edit.tap()
        XCTAssertTrue(app.navigationBars["Edit session"].appears(within: 8))
    }

    private func attachScreenshot(of app: XCUIApplication, named name: String) {
        captureEvidence(name, screenshot: app.screenshot())
    }
}
