import XCTest
import UIKit

@MainActor
final class SessionRecapUITests: XCTestCase {
    private let players = [
        Player(name: "Arden Pike", isMe: true),
        Player(name: "Wren Bramble-Northwind Hollowell"),
        Player(name: "Sorrel Lane"),
        Player(name: "Mika Flint")
    ]

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testEditingFromRecentAndAllSessionsReturnsToHistoryRoot() throws {
        let recent = makeSession(game: "Mosslight Routes", scores: ["", "65"])
        let oldest = makeSession(game: "Harbor Lanterns", scores: ["", "65"], daysEarlier: 3)
        let sessions = [
            recent,
            makeSession(game: "Fern Hollow", scores: ["60"], daysEarlier: 1),
            makeSession(game: "Glasswing Ferry", scores: ["75"], daysEarlier: 2),
            oldest
        ]
        let app = try launch(journalWith: sessions)
        openSavedSession(recent, in: app)
        editWinnerAndAssertReturnToHistory(recent, isWinner: true, sessionCount: sessions.count, in: app)

        XCTAssertFalse(historyRow(for: oldest, in: app).exists, "The oldest session should be outside Recent")
        let seeAll = app.buttons["See all \(sessions.count) sessions"]
        XCTAssertTrue(seeAll.wait(for: \.isHittable, toEqual: true, timeout: 8))
        seeAll.tap()
        openSessionFromAllSessions(oldest, in: app)
        editWinnerAndAssertReturnToHistory(oldest, isWinner: true, sessionCount: sessions.count, in: app)
    }

    func testEditingFromPlayerHistoryAndProfileReturnsToHistoryRoot() throws {
        let session = makeSession(game: "Mosslight Routes", scores: ["81", "65"])
        let app = try launch(journalWith: [session])
        let playersTab = app.tabBars.buttons["Players"]
        XCTAssertTrue(playersTab.wait(for: \.isHittable, toEqual: true, timeout: 15))
        playersTab.tap()
        app.staticTexts[players[1].name].tap()
        app.buttons["player-session-\(session.id.uuidString)"].tap()

        editWinnerAndAssertReturnToHistory(session, isWinner: true, in: app)

        app.tabBars.buttons["Me"].tap()
        XCTAssertTrue(app.navigationBars[players[0].name].waitForExistence(timeout: 8))

        let allSessions = app.descendants(matching: .any).matching(identifier: "profile-all-sessions").firstMatch
        XCTAssertTrue(app.revealBySwipingUp(allSessions, maxSwipes: 6), "Expected the Profile session list link")
        allSessions.tap()
        openSessionFromAllSessions(session, in: app)
        editWinnerAndAssertReturnToHistory(session, isWinner: false, in: app)
    }

    func testPlayAgainAndManualSaveOpenNewDetailsAndReturnToHistory() throws {
        let session = makeSession(game: "Mosslight Routes", scores: ["72", "65"])
        let app = try launch(journalWith: [session], analytics: "record", persistJournal: true)
        openSavedSession(session, in: app)

        tapSessionAction("Play Again", in: app)
        let editor = app.navigationBars["Log a game"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.buttons["Cancel"].tap()
        app.buttons["Discard changes"].tap()

        assertSessionDetail(session.game, in: app)
        XCTAssertTrue(app.staticTexts["72"].exists)

        tapSessionAction("Play Again", in: app)
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.buttons["Cancel"].tap()
        let keepEditing = app.alerts["Discard unsaved changes?"].buttons["Keep editing"]
        XCTAssertTrue(keepEditing.wait(for: \.isHittable, toEqual: true, timeout: 8))
        keepEditing.tap()
        XCTAssertTrue(editor.buttons["Cancel"].wait(for: \.isHittable, toEqual: true, timeout: 8))
        app.tapSaveSession()

        assertSessionDetail(session.game, in: app)
        XCTAssertTrue(app.staticTexts["No score"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["72"].exists)
        assertBackReturnsToHistory(sessionCount: 2, in: app)

        let logGame = app.buttons["Log game"]
        logGame.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.buttons["Cancel"].tap()
        app.buttons["Discard changes"].tap()
        XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 8))

        logGame.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(editor.waitForExistence(timeout: 8), "Expected the draft to stay open after backgrounding")

        let manualGameTitle = "Synthetic game"
        let title = app.textFields["Game name"]
        XCTAssertTrue(title.wait(for: \.isHittable, toEqual: true, timeout: 8))
        title.tap()
        title.typeText(manualGameTitle + "\n")
        app.tapSaveSession()
        assertSessionDetail(manualGameTitle, in: app)
        assertBackReturnsToHistory(sessionCount: 3, in: app)

        app.terminate()
        app.launchEnvironment.removeValue(forKey: "TABLETOP_LEDGER_TEST_JOURNAL_JSON")
        app.launchEnvironment["TABLETOP_LEDGER_VERIFY_ANALYTICS"] = [
            "session_opened/history",
            "play_again_used", "session_draft_started/play_again",
            "catalog_search_summary/not_searched", "session_editor_discarded/play_again/game_lookup",
            "play_again_used", "session_draft_started/play_again",
            "session_created/play_again/play_again", "catalog_search_summary/not_searched",
            "session_opened/after_save",
            "session_draft_started/manual", "catalog_search_summary/not_searched",
            "session_editor_discarded/manual/game_lookup",
            "session_draft_started/manual", "session_created/manual/manual/not_searched",
            "catalog_search_summary/not_searched", "session_opened/after_save"
        ].joined(separator: ",")
        app.launch()
        XCTAssertTrue(app.buttons["Log game"].wait(for: \.isHittable, toEqual: true, timeout: 15),
                      "Expected the app to verify the recorded PostHog events on launch")
        XCTAssertTrue(app.buttons["See all 3 sessions"].exists)
    }

    private func gallerySession() throws -> GameSession {
        var session = makeSession(game: "Cedar Crossing", scores: ["84", "71"], winners: [0])
        session.entries[1].playerID = players[2].id
        session.notes = ""
        for number in 0..<3 { try session.appendPhoto(boardPhoto(variant: number)) }
        session.coverPhotoID = session.photos.last?.id
        return session
    }

    private func flipPhotoToggle(in app: XCUIApplication) {
        let row = app.switches["include-all-photos"].firstMatch
        let control = row.switches.firstMatch
        (control.exists ? control : row).tap()
    }

    func testSharedGalleryInvitationHandlesEmptyAndSinglePhotoSessions() throws {
        let empty = makeSession(game: "River Market", scores: ["51"], winners: [0])
        let single = makeSession(game: "Juniper Grove", scores: ["31"], winners: [0], photo: boardPhoto(), daysEarlier: 1)
        let app = try launch(journalWith: [empty, single])
        defer { app.terminate() }
        let invite = app.descendants(matching: .any).matching(identifier: "invite-to-session").firstMatch
        let preview = app.navigationBars["Invite to session"]
        let toggle = app.switches["include-all-photos"].firstMatch

        openSavedSession(empty, in: app)
        invite.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        XCTAssertFalse(toggle.exists)
        XCTAssertFalse(app.buttons["group-invitations"].isEnabled)
        preview.buttons.firstMatch.tap()
        app.returnToHistoryFromSession()

        openSavedSession(single, in: app)
        invite.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        XCTAssertTrue(app.revealBySwipingUp(toggle, maxSwipes: 3))
        XCTAssertEqual(toggle.value as? String, "0")
        flipPhotoToggle(in: app)
        XCTAssertTrue(app.staticTexts["Anyone who accepts can see this photo and any you add later."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["group-invitations"].isEnabled)
    }

    func testSharedGalleryInvitationIsInlineAndOptIn() throws {
        let session = try gallerySession()
        let app = try launch(journalWith: [session])
        defer { app.terminate() }
        openSavedSession(session, in: app)
        app.descendants(matching: .any).matching(identifier: "invite-to-session").firstMatch.tap()
        let toggle = app.switches["include-all-photos"].firstMatch
        let preview = app.descendants(matching: .any).matching(identifier: "invitation-photo-preview").firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        XCTAssertTrue(app.revealBySwipingUp(toggle, maxSwipes: 3))
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(preview.exists)
        capture("issue-32-invite-off")
        flipPhotoToggle(in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["group-invitations"].isEnabled)
        XCTAssertTrue(app.staticTexts["Anyone who accepts can see all 3 photos and any you add later."].exists)
        capture("issue-32-invite-on")
        flipPhotoToggle(in: app)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
    }

    func testSharedGalleryManageAndWarnBeforeSaving() throws {
        let session = try gallerySession()
        let app = try launch(journalWith: [session], gallery: "owner")
        defer { app.terminate() }
        openSavedSession(session, in: app)
        app.buttons["invite-to-session"].tap()
        XCTAssertTrue(app.buttons["manage-session-access"].waitForExistence(timeout: 5))
        let manage = app.buttons["manage-session-photos"]
        XCTAssertTrue(manage.wait(for: \.isHittable, toEqual: true, timeout: 8))
        manage.tap()
        let apply = app.buttons["apply-photo-sharing"]
        XCTAssertTrue(app.switches["include-all-photos"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(apply.isEnabled)
        flipPhotoToggle(in: app)
        XCTAssertTrue(apply.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(apply.label, "Stop sharing photos")
        capture("issue-32-manage")
        apply.tap()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 6))
        XCTAssertTrue(manage.label.contains("Off"))
        manage.tap()
        flipPhotoToggle(in: app)
        XCTAssertEqual(apply.label, "Share all 3 photos")
        apply.tap()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 6))
        XCTAssertTrue(manage.label.contains("On"))
        app.navigationBars["Invite to session"].buttons.firstMatch.tap()
        openEditor(in: app)
        let notice = app.descendants(matching: .any).matching(identifier: "new-shared-photos-notice").firstMatch
        XCTAssertFalse(notice.exists)
        app.buttons["Take photo"].tap()
        let save = app.buttons["Save and share 1 new photo"]
        let editor = app.scrollViews["session-editor-scroll"]
        XCTAssertTrue(editor.revealBySwipingUp(save, maxSwipes: 4))
        XCTAssertTrue(notice.isHittable)
        capture("issue-32-editor")
        save.tap()
        assertSessionDetail(session.game, in: app)
    }

    func testSharedGalleryOfflinePhotosBrowseReadOnly() throws {
        let session = try gallerySession()
        let app = try launch(journalWith: [session], gallery: "offline")
        defer { app.terminate() }
        let shared = app.buttons["history-shared-session"]
        XCTAssertTrue(shared.wait(for: \.isHittable, toEqual: true, timeout: 15))
        shared.tap()
        let first = app.buttons["shared-photo-1"]
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(app.buttons["shared-photo-2"].exists)
        XCTAssertTrue(app.buttons["shared-photo-3"].isHittable)
        XCTAssertTrue(app.staticTexts["You’re offline"].exists)
        XCTAssertTrue(app.staticTexts["Read-only session"].exists)
        XCTAssertFalse(app.buttons["manage-session-photos"].exists)
        capture("issue-32-offline")
        first.tap()
        let next = app.buttons["Next photo"]
        XCTAssertTrue(next.wait(for: \.isHittable, toEqual: true, timeout: 5))
        next.tap()
        XCTAssertTrue(app.navigationBars["2 of 2"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Delete Image"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    private func firstShare(connected: Bool = false, coWinners: Bool = false) throws -> (XCUIApplication, GameSession) {
        let roster = JournalData().players + [Player(name: "Briar"), Player(name: "Finch"), Player(name: "Robin")]
        let entries = zip(roster, ["81", coWinners ? "81" : "76", "70", "69"]).enumerated().map { index, pair in
            Entry(playerID: pair.0.id, score: pair.1, isWinner: index == 0 || (coWinners && index == 1))
        }
        let session = GameSession(game: "Cedar Crossing", entries: entries,
                                  notes: coWinners ? "Synthetic private rematch notes" : "")
        var sessions = [session]
        if connected {
            sessions.insert(GameSession(game: "Pine Valley", date: .now.addingTimeInterval(-86400),
                                        entries: entries), at: 0)
        }
        let app = try launch(journalWith: sessions, roster: roster,
                             environment: connected ? ["TABLETOP_LEDGER_TEST_CONNECTIONS": "connected"] : [:])
        openSavedSession(session, in: app)
        return (app, session)
    }

    private func openInvitationPreview(in app: XCUIApplication) {
        let preview = app.buttons["preview-invitation"]
        XCTAssertTrue(preview.becomesHittable(within: 8))
        preview.tap()
        XCTAssertTrue(app.navigationBars["What they’ll see"].appears(within: 5))
    }

    func testFirstInviteUsesSavedNameInPreviewsAndRecipientJournal() throws {
        let (app, session) = try firstShare(coWinners: true)
        let hostID = try XCTUnwrap(app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_ID"])
        app.buttons["invite-to-session"].tap()
        let change = app.buttons["Change name"]
        XCTAssertTrue(change.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertFalse(app.buttons["preview-invitation"].exists)
        capture("issue-204-name-sheet")
        change.tap()
        let name = app.textFields["share-display-name"]
        let save = app.buttons["Save and preview"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        name.typeText(" ")
        XCTAssertFalse(save.isEnabled)
        name.typeText(XCUIKeyboardKey.delete.rawValue + "Sage ")
        XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 5))
        capture("issue-204-edit-name")
        save.tap()

        let create = app.buttons["group-invitations"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        XCTAssertFalse(create.isEnabled)
        openInvitationPreview(in: app)
        let preview = app.scrollViews["invitation-preview"]
        XCTAssertEqual(preview.staticTexts["shared-game"].label, session.game)
        let row = preview.descendants(matching: .any).matching(identifier: "shared-score-row-0").firstMatch
        XCTAssertTrue(row.label.contains("1. Sage"))
        XCTAssertTrue(row.label.contains("81"))
        XCTAssertTrue(row.label.contains("Co-winner"))
        XCTAssertFalse(preview.staticTexts[session.notes].exists, "Private notes must not appear in the invitation preview")
        capture("issue-204-invite")
        app.navigationBars["What they’ll see"].buttons.firstMatch.tap()
        let close = app.navigationBars["Invite to session"].buttons.firstMatch
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5))
        close.tap()
        assertSessionDetail(session.game, in: app)
        XCTAssertTrue(app.staticTexts["Sage"].exists)
        openPreview(in: app)
        XCTAssertTrue(app.images["recap-preview-image"].label.contains("Sage. 81. Co-winner."))
        capture("issue-204-image")
        app.terminate()

        let recipient = try launch(journalWith: [], invitation: true, roster: JournalData().players,
                                   environment: ["TABLETOP_LEDGER_TEST_INVITING_JOURNAL_ID": hostID])
        let accept = recipient.alerts["Session invitation"].buttons["Accept invitation"]
        XCTAssertTrue(accept.wait(for: \.isHittable, toEqual: true, timeout: 15))
        accept.tap()
        XCTAssertTrue(recipient.staticTexts["Read-only session"].waitForExistence(timeout: 8))
        XCTAssertEqual(recipient.staticTexts["shared-game"].label, session.game)
        let received = recipient.descendants(matching: .any).matching(identifier: "shared-score-row-0").firstMatch
        XCTAssertTrue(received.label.contains("Sage"))
        XCTAssertFalse(recipient.buttons["Change name"].exists)
        XCTAssertFalse(recipient.buttons["invite-to-session"].exists)
        capture("issue-204-recipient")
    }

    func testFirstImageShareUsesNewProfileNameBeforeRendering() throws {
        let (app, session) = try firstShare()
        tapSessionAction("Share recap", in: app)
        let change = app.buttons["Change name"]
        XCTAssertTrue(change.wait(for: \.isHittable, toEqual: true, timeout: 8))
        change.tap()
        let field = app.textFields["share-display-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Hazel")
        app.buttons["Save and preview"].tap()
        XCTAssertTrue(app.buttons["share-recap-image"].wait(for: \.isHittable, toEqual: true, timeout: 12))
        XCTAssertTrue(app.images["recap-preview-image"].label.contains("Hazel. 81. Winner."))
        XCTAssertFalse(app.switches["include-session-photo"].exists, "No photo to opt into on this recap")
        app.buttons["close-recap-preview"].tap()
        assertSessionDetail(session.game, in: app)
        app.returnToHistoryFromSession()
        app.tabBars.buttons["Me"].tap()
        XCTAssertTrue(app.navigationBars["Hazel"].waitForExistence(timeout: 8))
    }

    func testShareNameCancelThenSkipPersistsAcrossRelaunchAndRoutes() throws {
        let (app, session) = try firstShare()
        app.buttons["invite-to-session"].tap()
        let change = app.buttons["Change name"]
        XCTAssertTrue(change.waitForExistence(timeout: 8))
        change.tap()
        let name = app.textFields["share-display-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.typeText("Unsaved")
        app.buttons["cancel-share-name"].tap()
        XCTAssertTrue(app.buttons["invite-to-session"].wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(app.staticTexts["Unsaved"].exists)

        tapSessionAction("Share recap", in: app)
        let skip = app.buttons["Continue without changing"]
        XCTAssertTrue(skip.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(app.images["recap-preview-image"].exists)
        skip.tap()
        let preview = app.images["recap-preview-image"]
        XCTAssertTrue(preview.waitForExistence(timeout: 12))
        XCTAssertTrue(preview.label.contains("Me. 81. Winner."))
        XCTAssertTrue(app.buttons["share-recap-image"].isHittable)
        app.terminate()

        app.launchEnvironment["TABLETOP_LEDGER_VERIFY_JOURNAL"] = "1"
        app.launch()
        openSavedSession(session, in: app)
        app.buttons["invite-to-session"].tap()
        openInvitationPreview(in: app)
        let row = app.descendants(matching: .any).matching(identifier: "shared-score-row-0").firstMatch
        XCTAssertTrue(row.label.contains("1. Me"))
        XCTAssertFalse(change.exists)
    }

    func testShareNameKeepsConnectedInviteAfterGoingBackAndSkipping() throws {
        let (app, _) = try firstShare(connected: true)
        app.buttons["invite-to-session"].tap()
        let change = app.buttons["Change name"]
        XCTAssertTrue(change.waitForExistence(timeout: 8))
        change.tap()
        XCTAssertTrue(app.textFields["share-display-name"].waitForExistence(timeout: 5))
        app.buttons["Back"].firstMatch.tap()
        app.buttons["Continue without changing"].tap()
        let player = app.buttons["invite-player-1"]
        let review = app.buttons["group-invitations"]
        XCTAssertTrue(player.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(player.label.contains("Briar"))
        XCTAssertTrue(player.label.contains("Connected"))
        XCTAssertFalse(player.isSelected)
        XCTAssertFalse(review.isEnabled)
        player.tap()
        XCTAssertTrue(app.buttons["invite-suggest-1"].isSelected)
        XCTAssertFalse(app.textFields["invite-email-1"].exists)
        review.tap()
        let create = app.buttons["create-invitations"]
        XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(create.label, "Create 1 invitation")
        XCTAssertTrue(app.staticTexts["“Did you play as Briar?”"].exists)
        XCTAssertFalse(app.alerts["Create private invitation?"].exists)
    }

    func testShareSheetCancellationKeepsPhotoSelectionAndSavedJournal() throws {
        let session = makeSession(game: "Mosslight Routes", scores: ["72", "72", "65", " \t "],
                                  winners: [0, 1], photo: boardPhoto())
        let app = try launch(journalWith: [session], analytics: "consent")
        let skip = app.buttons["Skip for now"]
        XCTAssertTrue(skip.becomesHittable(within: 10))
        skip.tap()
        XCTAssertTrue(skip.waitForNonExistence(timeout: 8))
        openSavedSession(session, in: app)

        tapSessionAction("Share recap", in: app)
        let image = app.images["recap-preview-image"]
        let includePhoto = app.switches["include-session-photo"]
        let share = app.buttons["share-recap-image"]
        let summary = "Mosslight Routes. Arden Pike. 72. Co-winner. Wren Bramble-Northwind Hollowell. 72. Co-winner. Sorrel Lane. 65. Mika Flint. No score."
        XCTAssertTrue(image.wait(for: \.label, toEqual: "\(summary) Session photo excluded", timeout: 12),
                      "Expected the rendered recap with its complete photo-off summary")
        XCTAssertTrue(share.becomesHittable(within: 12))
        XCTAssertEqual(includePhoto.value as? String, "0")

        // SwiftUI may expose the native switch inside the accessibility row.
        let photoSwitch = includePhoto.switches.firstMatch
        let toggleControl = photoSwitch.exists ? photoSwitch : includePhoto
        XCTAssertTrue(toggleControl.becomesHittable(within: 8))
        toggleControl.tap()
        let photoEnabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "1"), object: includePhoto
        )
        XCTAssertEqual(XCTWaiter.wait(for: [photoEnabled], timeout: 8), .completed,
                       "The recap should include the photo only after explicit opt-in.")
        XCTAssertTrue(image.label.hasSuffix(". Session photo included"))

        share.tap()
        let shareSheet = app.otherElements["ShareSheet.RemoteContainerView"].firstMatch
        XCTAssertTrue(shareSheet.waitForExistence(timeout: 12), "Expected the native iOS share sheet")
        dismissShareSheet(shareSheet, in: app)
        XCTAssertTrue(share.becomesHittable(within: 8), "Expected the preview after cancelling the share sheet")
        XCTAssertEqual(includePhoto.value as? String, "1")
        XCTAssertTrue(image.label.hasSuffix(". Session photo included"))

        app.buttons["close-recap-preview"].tap()
        XCTAssertTrue(app.navigationBars[session.game].waitForExistence(timeout: 8))
        tapSessionAction("Share recap", in: app)
        XCTAssertTrue(includePhoto.waitForExistence(timeout: 8))
        XCTAssertEqual(includePhoto.value as? String, "0")
        XCTAssertTrue(image.label.hasSuffix(". Session photo excluded"))
        app.buttons["close-recap-preview"].tap()
        assertSessionDetail(session.game, in: app)
        XCTAssertTrue(app.staticTexts[session.notes].exists)

        assertBackReturnsToHistory(sessionCount: 1, in: app)
        let sharedLink = app.descendants(matching: .any).matching(identifier: "open-shared-with-me").firstMatch
        XCTAssertFalse(sharedLink.exists)
        XCTAssertFalse(app.buttons["history-shared-session"].exists)

        // Launch replaces the running app and verifies the existing scratch file.
        app.launchEnvironment["TABLETOP_LEDGER_VERIFY_JOURNAL"] = "1"
        app.launch()
        XCTAssertTrue(historyRow(for: session, in: app).becomesHittable(within: 15),
                      "Expected the seed session after the app verified the saved journal bytes")
        XCTAssertFalse(app.staticTexts["Share analytics?"].exists)
    }

    private func launchInbox(textSize: UIContentSizeCategory = .large) throws -> XCUIApplication {
        var recent = makeSession(game: "Fern Castle", scores: ["42", "30", "25", "31"], winners: [0])
        recent.date = .now
        var prior = makeSession(game: "Frost Hollow", scores: ["40", "61"], winners: [1])
        prior.date = Calendar.current.date(byAdding: .day, value: -2, to: .now)!
        let app = XCUIApplication()
        let journal = JournalData(players: players, sessions: [recent, prior])
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName", textSize.rawValue]
        app.launchEnvironment = [
            "TABLETOP_LEDGER_TEST_JOURNAL": try JSONEncoder().encode(journal).base64EncodedString(),
            "TABLETOP_LEDGER_TEST_JOURNAL_ID": UUID().uuidString,
            "TABLETOP_LEDGER_TEST_INBOX": "1"
        ]
        app.launch()
        return app
    }

    private func launchAutomatic(_ mode: String, large: Bool = false) throws -> XCUIApplication {
        let roster = [Player(name: "Sage Reed", isMe: true), Player(name: "Kai Rowan"),
                      Player(name: "Finley Park"), Player(name: "Eden Cole"), Player(name: "Alex Grove")]
        let session = GameSession(game: "Oak Island", date: .now, entries: roster.map { Entry(playerID: $0.id) })
        let app = try launch(journalWith: [session], roster: roster,
                             textSize: large ? .accessibilityExtraLarge : nil,
                             environment: ["TABLETOP_LEDGER_TEST_AUTOMATIC": mode])
        if mode == "editor" {
            let saved = historyRow(for: session, in: app)
            XCTAssertTrue(saved.waitForExistence(timeout: 15))
            XCTAssertTrue(app.revealBySwipingUp(saved, maxSwipes: 4))
            saved.tap()
            tapSessionAction("Play Again", in: app)
            XCTAssertTrue(app.navigationBars["Log a game"].waitForExistence(timeout: 8))
        } else {
            let inbox = app.tabBars.buttons["Inbox"]
            XCTAssertTrue(inbox.wait(for: \.isHittable, toEqual: true, timeout: 15))
            inbox.tap()
        }
        return app
    }

    func testRetryOnlyEligiblePendingRecipients() throws {
        let roster = [Player(name: "Sage Reed", isMe: true), Player(name: "Kai Rowan"),
                      Player(name: "Finley Park"), Player(name: "Eden Cole")]
        let games = ["Oak Island", "Maple Crossing"].map { game in
            GameSession(game: game, date: .now, entries: roster.map { Entry(playerID: $0.id) })
        }
        let app = try launch(journalWith: games, roster: roster, environment: ["TABLETOP_LEDGER_TEST_AUTOMATIC": "retry"])
        let row = historyRow(for: games[1], in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        XCTAssertTrue(app.revealBySwipingUp(row, maxSwipes: 4))
        row.tap()
        let retry = app.buttons["Retry sharing"]
        XCTAssertTrue(app.revealBySwipingUp(retry, maxSwipes: 5))
        XCTAssertTrue(app.staticTexts["Retry only for Kai Rowan."].exists)
        captureInbox("retry", issue: 121)
        retry.tap()
        let receipts = app.buttons.matching(identifier: "Remove access")
        XCTAssertTrue(receipts.firstMatch.waitForExistence(timeout: 6))
        XCTAssertEqual(receipts.count, 1)
        XCTAssertFalse(retry.exists)
    }

    func testAutomaticInlineSelectionAndSave() throws {
        let app = try launchAutomatic("editor")
        let save = app.buttons["Save & share with 3 players"]
        let form = app.scrollViews["session-editor-scroll"].firstMatch
        XCTAssertTrue(form.revealBySwipingUp(save, maxSwipes: 5))
        let skip = app.buttons["Eden Cole"]
        XCTAssertTrue(skip.isHittable)
        XCTAssertFalse(app.buttons["Alex Grove"].isHittable)
        skip.tap()
        let selected = app.buttons["Save & share with 2 players"]
        XCTAssertTrue(selected.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertEqual(skip.value as? String, "Skipped")
        captureInbox("03-inline", issue: 121)
        let toggle = app.switches["share-this-recap"].firstMatch
        toggle.tap()
        XCTAssertTrue(app.buttons["Save session"].waitForExistence(timeout: 4))
        toggle.tap()
        XCTAssertTrue(selected.wait(for: \.isHittable, toEqual: true, timeout: 4))
        selected.tap()
        let receipts = app.buttons.matching(identifier: "Remove access")
        XCTAssertTrue(receipts.firstMatch.waitForExistence(timeout: 6))
        XCTAssertEqual(receipts.count, 2)
        receipts.firstMatch.tap()
        let dialog = app.sheets.firstMatch
        XCTAssertTrue(dialog.buttons["Remove access"].waitForExistence(timeout: 5))
        dialog.buttons["Remove access"].tap()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 4))
        XCTAssertEqual(receipts.count, 1)
    }

    func testAutomaticPrivateSaveAtLargeText() throws {
        let app = try launchAutomatic("editor", large: true)
        let toggle = app.switches["share-this-recap"].firstMatch
        let form = app.scrollViews["session-editor-scroll"].firstMatch
        XCTAssertTrue(form.revealBySwipingUp(toggle, maxSwipes: 9))
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        let save = app.buttons["Save session"]
        XCTAssertTrue(form.revealBySwipingUp(save, maxSwipes: 5))
        save.tap()
        XCTAssertTrue(app.buttons["session-actions"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Remove access"].exists)
    }

    func testAutomaticQuietOfferAndCancel() throws {
        let app = try launchAutomatic("sender")
        let offer = app.buttons["Offer automatic sharing"]
        XCTAssertTrue(offer.wait(for: \.isHittable, toEqual: true, timeout: 6))
        XCTAssertTrue(app.staticTexts["You’re all caught up"].exists)
        captureInbox("01-offer", issue: 121)
        offer.tap()
        let cancel = app.buttons.matching(identifier: "Cancel offer")
        XCTAssertTrue(offer.waitForNonExistence(timeout: 4))
        XCTAssertEqual(cancel.count, 2)
        cancel.firstMatch.tap()
        XCTAssertEqual(cancel.count, 1)
        XCTAssertFalse(offer.exists)
    }

    func testAutomaticDismissAndDecline() throws {
        let sender = try launchAutomatic("sender")
        let dismiss = sender.buttons["Dismiss"]
        XCTAssertTrue(dismiss.wait(for: \.isHittable, toEqual: true, timeout: 6))
        dismiss.tap()
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 4))
        XCTAssertFalse(sender.buttons["Offer automatic sharing"].exists)
        sender.terminate()
        let guest = try launchAutomatic("consent")
        let decline = guest.buttons["Decline"]
        XCTAssertTrue(decline.wait(for: \.isHittable, toEqual: true, timeout: 6))
        decline.tap()
        XCTAssertTrue(decline.waitForNonExistence(timeout: 5))
        XCTAssertTrue(guest.staticTexts["You’re all caught up"].exists)
        XCTAssertTrue(guest.buttons["accepted-recap"].firstMatch.exists)
    }

    func testAutomaticConsentAndStop() throws {
        let app = try launchAutomatic("consent")
        let accept = app.buttons["Accept"]
        XCTAssertTrue(accept.wait(for: \.isHittable, toEqual: true, timeout: 6))
        XCTAssertTrue(app.staticTexts["1 request to review"].exists)
        captureInbox("02-consent", issue: 121)
        accept.tap()
        XCTAssertTrue(accept.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["You’re all caught up"].exists)
        app.tabBars.buttons["Me"].tap()
        app.openSharingSettings()
        let stop = app.buttons["Stop receiving recaps"]
        XCTAssertTrue(app.revealBySwipingUp(stop, maxSwipes: 4))
        stop.tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Disconnect'")).firstMatch.exists)
    }

    func testAutomaticMarkReadDoesNotOpenRecap() throws {
        let app = try launchAutomatic("recap")
        let read = app.buttons["Mark as read"]
        XCTAssertTrue(read.wait(for: \.isHittable, toEqual: true, timeout: 6))
        read.tap()
        XCTAssertTrue(read.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["You’re all caught up"].exists)
        XCTAssertFalse(app.navigationBars["Shared session"].exists)
        XCTAssertTrue(app.buttons["accepted-recap"].firstMatch.label.contains("Maple Crossing"))
    }

    func testAutomaticOpenWithoutAcceptingOrCounting() throws {
        let app = try launchAutomatic("recap")
        let open = app.buttons["Open recap"]
        XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 6))
        XCTAssertTrue(app.staticTexts["1 unread recap"].exists)
        XCTAssertFalse(app.buttons["Accept"].exists)
        captureInbox("04-new-recap", issue: 121)
        open.tap()
        let count = app.buttons["Count in my stats"]
        XCTAssertTrue(count.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["Manage"].exists)
        captureInbox("05-read-only", issue: 121)
        app.navigationBars["Shared session"].buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["You’re all caught up"].waitForExistence(timeout: 5))
        XCTAssertFalse(open.exists)
    }

    private func captureInbox(_ state: String, issue: Int = 120) {
        captureEvidence("issue-\(issue)-\(state)", screenshot: XCUIScreen.main.screenshot())
    }

    private func connectionInbox(_ side: String, large: Bool = false) throws -> XCUIApplication {
        let owner = Player(name: "Hazel Brooke", isMe: true)
        let player = Player(name: "Rowan")
        let sessions = ["Birch Isles", "Blue Summit"].enumerated().map { offset, game in
            GameSession(game: game, date: Calendar.current.date(byAdding: .day, value: -2 - offset, to: .now)!,
                        entries: [Entry(playerID: owner.id, score: "48"),
                                  Entry(playerID: player.id, score: "63", isWinner: true)])
        }
        let journal = side == "sender" ? JournalData(players: [owner, player], sessions: sessions)
                                       : JournalData(players: [players[0]], sessions: [])
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if large { app.launchArguments.append("--test-accessibility-text-size") }
        app.launchEnvironment = [
            "TABLETOP_LEDGER_TEST_JOURNAL": try JSONEncoder().encode(journal).base64EncodedString(),
            "TABLETOP_LEDGER_TEST_JOURNAL_ID": UUID().uuidString,
            "TABLETOP_LEDGER_TEST_INBOX": "1",
            "TABLETOP_LEDGER_TEST_CONNECTIONS": side
        ]
        app.launch()
        addTeardownBlock { app.terminate() }
        let inbox = app.tabBars.buttons["Inbox"]
        XCTAssertTrue(inbox.wait(for: \.isHittable, toEqual: true, timeout: 15))
        inbox.tap()
        return app
    }

    func testInboxAskOnceAndCancel() throws {
        let app = try connectionInbox("sender")
        let ask = app.buttons["Ask to connect"]
        XCTAssertTrue(ask.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(app.buttons.matching(identifier: "Ask to connect").count, 1)
        XCTAssertTrue(app.staticTexts["Remember Rowan for future invites?"].exists)
        XCTAssertTrue(app.staticTexts["You’re all caught up"].exists)
        XCTAssertFalse(app.staticTexts["Pending"].exists)
        captureInbox("suggestion", issue: 225)
        ask.tap()
        let cancel = app.buttons["Cancel request for Rowan"]
        XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 6))
        XCTAssertTrue(app.staticTexts["Pending"].exists)
        XCTAssertTrue(app.staticTexts["You’re all caught up"].exists)
        XCTAssertFalse(ask.exists)
        captureInbox("pending", issue: 225)
        app.tabBars.buttons["Me"].tap()
        app.openSharingSettings()
        XCTAssertTrue(cancel.waitForExistence(timeout: 6))
        XCTAssertFalse(ask.exists)
        app.navigationBars["Sharing connections"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        app.tabBars.buttons["Inbox"].tap()
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertFalse(ask.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "accepted-recap").count, 2)
    }

    func testInboxDismissSurvivesRelaunchAndAllowsManualRequest() throws {
        let app = try connectionInbox("sender")
        let dismiss = app.buttons["Dismiss"]
        XCTAssertTrue(dismiss.wait(for: \.isHittable, toEqual: true, timeout: 8))
        dismiss.tap()
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()
        app.tabBars.buttons["Inbox"].tap()
        XCTAssertTrue(app.staticTexts["Recent recaps"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Ask to connect"].exists)
        app.tabBars.buttons["Me"].tap()
        app.openSharingSettings()
        let ask = app.buttons["Ask to connect"]
        XCTAssertTrue(ask.wait(for: \.isHittable, toEqual: true, timeout: 5))
        ask.tap()
        XCTAssertTrue(app.buttons["Cancel request for Rowan"].waitForExistence(timeout: 5))
        app.navigationBars["Sharing connections"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        app.tabBars.buttons["Inbox"].tap()
        XCTAssertTrue(app.staticTexts["Sent request"].waitForExistence(timeout: 5))
        XCTAssertFalse(dismiss.exists)
    }

    func testInboxConnectInlineKeepsUnreadInviteAndRecap() throws {
        let app = try connectionInbox("recipient")
        let connect = app.buttons["Connect"]
        XCTAssertTrue(connect.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(app.buttons.matching(identifier: "Connect").count, 1)
        XCTAssertTrue(app.staticTexts["1 request · 1 unread invite"].exists)
        XCTAssertTrue(app.buttons["Decline"].exists)
        XCTAssertLessThan(connect.frame.maxY, app.staticTexts["Session invitations"].frame.minY)
        XCTAssertTrue(app.buttons["View recap for Birch Isles"].exists)
        XCTAssertTrue(app.staticTexts["Hazel Brooke wants to remember you as Rowan for future invites."].exists)
        captureInbox("inline", issue: 225)
        connect.tap()
        XCTAssertTrue(app.staticTexts["Connected with Hazel Brooke"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["1 unread invite"].exists)
        XCTAssertFalse(connect.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "accepted-recap").count, 2)
        captureInbox("connected", issue: 225)
        app.tabBars.buttons["Me"].tap()
        app.openSharingSettings()
        XCTAssertTrue(app.buttons["Disconnect from Hazel Brooke"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Decline"].exists)
        app.navigationBars["Sharing connections"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        app.tabBars.buttons["Inbox"].tap()
        app.buttons.matching(identifier: "accepted-recap").firstMatch.tap()
        XCTAssertTrue(app.buttons["count-shared-session"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Decline"].exists)
    }

    func testInboxDeclineInlinePreservesViewOnlyRecap() throws {
        let app = try connectionInbox("recipient")
        let decline = app.buttons["Decline"]
        XCTAssertTrue(decline.wait(for: \.isHittable, toEqual: true, timeout: 8))
        decline.tap()
        XCTAssertTrue(decline.waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["1 unread invite"].exists)
        XCTAssertFalse(app.buttons["View recap for Birch Isles"].exists)
        app.tabBars.buttons["Me"].tap()
        app.openSharingSettings()
        XCTAssertFalse(app.buttons["Connect"].exists)
        XCTAssertFalse(app.buttons["Disconnect from Hazel Brooke"].exists)
        app.navigationBars["Sharing connections"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        app.tabBars.buttons["Inbox"].tap()
        app.buttons.matching(identifier: "accepted-recap").firstMatch.tap()
        XCTAssertTrue(app.buttons["count-shared-session"].waitForExistence(timeout: 6))
        XCTAssertFalse(decline.exists)
    }

    func testInboxOptionalRecapReplyClearsSameRequest() throws {
        let app = try connectionInbox("recipient")
        let game = app.buttons["View recap for Birch Isles"]
        XCTAssertTrue(game.wait(for: \.isHittable, toEqual: true, timeout: 8))
        game.tap()
        let bar = app.navigationBars["Shared session"]
        XCTAssertTrue(bar.waitForExistence(timeout: 6))
        app.buttons["Decline"].tap()
        XCTAssertTrue(app.buttons["Decline"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.buttons["count-shared-session"].exists)
        bar.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["1 unread invite"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["View recap for Birch Isles"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "accepted-recap").count, 2)
    }

    func testInboxConnectionAtAccessibilitySize() throws {
        let app = try connectionInbox("recipient", large: true)
        let decline = app.buttons["Decline"]
        let connect = app.buttons["Connect"]
        XCTAssertTrue(app.revealBySwipingUp(decline, maxSwipes: 8))
        XCTAssertGreaterThanOrEqual(decline.frame.height, 44)
        XCTAssertLessThan(decline.frame.maxY, connect.frame.minY)
        XCTAssertLessThanOrEqual(connect.frame.maxX, app.frame.maxX)
        decline.tap()
        XCTAssertTrue(decline.waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["1 unread invite"].exists)
    }

    private func launchRequestInbox(owner: Bool, accessible: Bool = false) throws -> XCUIApplication {
        let roster = [Player(name: "Mira Patel", isMe: true), Player(name: "Sam R.")]
        let game = GameSession(game: "Pine Valley", date: Calendar.current.date(byAdding: .day, value: -3, to: .now)!,
                               entries: [Entry(playerID: roster[0].id, score: "68"),
                                         Entry(playerID: roster[1].id, score: "84", isWinner: true)])
        let journal = JournalData(players: roster, sessions: [game])
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if accessible { app.launchArguments.append("--test-accessibility-text-size") }
        app.launchEnvironment = [
            "TABLETOP_LEDGER_TEST_JOURNAL": try JSONEncoder().encode(journal).base64EncodedString(),
            "TABLETOP_LEDGER_TEST_JOURNAL_ID": UUID().uuidString,
            "TABLETOP_LEDGER_TEST_INBOX": owner ? "sender" : "guest"
        ]
        app.launch()
        let inbox = app.tabBars.buttons["Inbox"]
        XCTAssertTrue(inbox.wait(for: \.isHittable, toEqual: true, timeout: 15))
        inbox.tap()
        return app
    }

    private func captureRequest(_ state: String) {
        captureEvidence("issue-228-\(state)", screenshot: XCUIScreen.main.screenshot())
    }

    func testGuestReviewsDefersSendsAndWithdrawsFromInbox() throws {
        let app = try launchRequestInbox(owner: false)
        defer { app.terminate() }
        let ask = app.buttons["review-guest-request"]
        XCTAssertTrue(ask.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(ask.label.contains("Sam R."))
        XCTAssertEqual(app.buttons.matching(identifier: "review-guest-request").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "accepted-recap").count, 3)
        captureRequest("compact")
        ask.tap()
        let send = app.buttons["send-guest-request"]
        XCTAssertTrue(send.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.staticTexts["Connect for sharing?"].exists)
        XCTAssertTrue(app.staticTexts["Player 2 · Score 84 · Winner"].exists)
        captureRequest("review")
        app.buttons["Not now"].tap()
        XCTAssertTrue(ask.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(app.buttons["Withdraw request"].exists)
        ask.tap()
        XCTAssertTrue(send.wait(for: \.isHittable, toEqual: true, timeout: 5))
        send.tap()
        let withdraw = app.buttons["Withdraw request"]
        XCTAssertTrue(withdraw.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(ask.exists)
        captureRequest("pending")
        withdraw.tap()
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        XCTAssertFalse(withdraw.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "accepted-recap").count, 3)
    }

    func testGuestRequestStaysInSyncAcrossInboxRecapAndMe() throws {
        let app = try launchRequestInbox(owner: false)
        defer { app.terminate() }
        let ask = app.buttons["review-guest-request"]
        XCTAssertTrue(ask.wait(for: \.isHittable, toEqual: true, timeout: 8))
        ask.tap()
        app.buttons["send-guest-request"].tap()
        let withdraw = app.buttons["Withdraw request"]
        XCTAssertTrue(withdraw.wait(for: \.isHittable, toEqual: true, timeout: 6))
        app.buttons.matching(identifier: "accepted-recap").element(boundBy: 0).tap()
        let detail = app.navigationBars["Shared session"]
        XCTAssertTrue(detail.waitForExistence(timeout: 6))
        XCTAssertTrue(withdraw.exists)
        XCTAssertTrue(app.buttons["stop-counting"].exists)
        detail.buttons["Back"].tap()
        app.tabBars.buttons["Me"].tap()
        app.openSharingSettings()
        XCTAssertTrue(app.staticTexts["Sent requests"].waitForExistence(timeout: 6))
        XCTAssertTrue(withdraw.isHittable)
        withdraw.tap()
        XCTAssertTrue(withdraw.waitForNonExistence(timeout: 5))
        app.navigationBars["Sharing connections"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        app.tabBars.buttons["Inbox"].tap()
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        XCTAssertFalse(withdraw.exists)
    }

    func testOwnerApprovesGuestInInbox() throws {
        let app = try launchRequestInbox(owner: true)
        defer { app.terminate() }
        let approve = app.buttons["Approve"]
        XCTAssertTrue(approve.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(app.staticTexts["1 request to review"].exists)
        XCTAssertTrue(app.buttons["Decline"].isHittable)
        XCTAssertTrue(app.staticTexts["Player 2 · Score 84 · Winner"].exists)
        captureRequest("sender")
        approve.tap()
        XCTAssertTrue(app.staticTexts["Connected for sharing"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["0 unread"].exists)
        XCTAssertFalse(approve.exists)
        XCTAssertFalse(app.buttons["Decline"].exists)
        XCTAssertTrue(app.staticTexts["You can now invite Sam Rivera as Sam R. You still choose each invite."].exists)
        captureRequest("connected")
        app.tabBars.buttons["Me"].tap()
        app.openSharingSettings()
        let disconnect = app.buttons["Disconnect from Sam R."]
        XCTAssertTrue(disconnect.wait(for: \.isHittable, toEqual: true, timeout: 6))
        disconnect.tap()
        XCTAssertTrue(disconnect.waitForNonExistence(timeout: 5))
        app.navigationBars["Sharing connections"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        app.tabBars.buttons["Inbox"].tap()
        XCTAssertTrue(app.staticTexts["0 unread"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Connected for sharing"].exists)
        XCTAssertFalse(approve.exists)
    }

    func testOwnerDeclinesGuestWithAccessibilityText() throws {
        let app = try launchRequestInbox(owner: true, accessible: true)
        defer { app.terminate() }
        let decline = app.buttons["Decline"]
        XCTAssertTrue(app.revealBySwipingUp(decline, maxSwipes: 7))
        decline.tap()
        XCTAssertTrue(decline.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Approve"].exists)
        XCTAssertFalse(app.staticTexts["Connected for sharing"].exists)
    }

    private func capturePlayerRequest(_ state: String) {
        captureEvidence("issue-223-\(state)", screenshot: XCUIScreen.main.screenshot())
    }

    private func openGuestMatch(_ mode: String) throws -> XCUIApplication {
        let app = try launch(journalWith: [], environment: ["TABLETOP_LEDGER_TEST_MATCH": mode])
        let accept = app.buttons["Accept invitation"]
        XCTAssertTrue(accept.wait(for: \.isHittable, toEqual: true, timeout: 15))
        accept.tap()
        XCTAssertTrue(app.navigationBars["Shared session"].waitForExistence(timeout: 8))
        return app
    }

    func testPlayerRequestSelectionSendAndWithdraw() throws {
        let app = try openGuestMatch("guest")
        defer { app.terminate() }
        let choose = app.buttons["request-player"]
        XCTAssertTrue(choose.wait(for: \.isHittable, toEqual: true, timeout: 5))
        choose.tap()
        let send = app.buttons["send-player-request"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertFalse(send.isEnabled)
        XCTAssertFalse(app.buttons["request-row-0"].exists)
        let first = app.buttons["request-row-1"]
        let second = app.buttons["request-row-2"]
        XCTAssertTrue(first.label.contains("48"))
        XCTAssertTrue(second.label.contains("63") && second.label.contains("Winner"))
        first.tap()
        second.tap()
        XCTAssertFalse(first.isSelected)
        XCTAssertTrue(second.isSelected)
        XCTAssertTrue(send.isHittable)
        capturePlayerRequest("player-sheet")
        send.tap()
        let withdraw = app.buttons["withdraw-player-request"]
        XCTAssertTrue(withdraw.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(choose.exists)
        XCTAssertTrue(app.staticTexts["Rowan · Player 3 · 63 points"].exists)
        XCTAssertFalse(app.staticTexts["You"].exists)
        XCTAssertTrue(app.buttons["shared-link-2"].exists)
        XCTAssertFalse(app.buttons["count-shared-session"].exists)
        capturePlayerRequest("pending")
        withdraw.tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        XCTAssertFalse(withdraw.exists)
        choose.tap()
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertFalse(send.isEnabled)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["shared-link-2"].wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    func testPlayerRequestSheetAtAccessibilitySize() throws {
        let app = try launch(journalWith: [], textSize: .accessibilityExtraExtraExtraLarge,
                             environment: ["TABLETOP_LEDGER_TEST_MATCH": "guest"])
        defer { app.terminate() }
        let accept = app.buttons["Accept invitation"]
        XCTAssertTrue(accept.wait(for: \.isHittable, toEqual: true, timeout: 15))
        accept.tap()
        let choose = app.buttons["request-player"]
        XCTAssertTrue(choose.wait(for: \.isHittable, toEqual: true, timeout: 8))
        choose.tap()
        let row = app.buttons["request-row-2"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(app.revealBySwipingUp(row, maxSwipes: 5))
        XCTAssertTrue(row.label.contains("63") && row.label.contains("Winner"))
        row.tap()
        let send = app.buttons["send-player-request"]
        XCTAssertTrue(app.revealBySwipingUp(send, maxSwipes: 6))
        send.tap()
        let withdraw = app.buttons["withdraw-player-request"]
        XCTAssertTrue(withdraw.waitForExistence(timeout: 8))
        XCTAssertTrue(app.revealBySwipingUp(withdraw, maxSwipes: 8))
        withdraw.tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
    }

    func testPlayerRequestApprovedStillRequiresStatsChoice() throws {
        let app = try openGuestMatch("approved")
        defer { app.terminate() }
        let decline = app.buttons["decline-participation"]
        XCTAssertTrue(decline.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.staticTexts["You"].exists)
        XCTAssertFalse(app.buttons["shared-link-2"].exists)
        XCTAssertTrue(app.buttons["shared-link-1"].exists)
        XCTAssertFalse(app.buttons["stop-counting"].exists)
        capturePlayerRequest("approved")
        decline.tap()
        let review = app.buttons["review-player"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["You"].exists)
        review.tap()
        app.buttons["count-shared-session"].tap()
        XCTAssertTrue(app.buttons["stop-counting"].waitForExistence(timeout: 5))
        app.navigationBars["Shared session"].buttons["Back"].tap()
        XCTAssertTrue(app.buttons["Games played"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["Games played"].value as? String, "1")
    }

    func testPlayerRequestInboxAndApproval() throws {
        try checkHostPlayerRequest(approve: true)
    }

    func testPlayerRequestDeclinePreservesAccess() throws {
        try checkHostPlayerRequest(approve: false)
    }

    private func checkHostPlayerRequest(approve: Bool) throws {
        let roster = [Player(name: "Hazel", isMe: true), Player(name: "Rowan"), Player(name: "Rowan"), Player(name: "Finch")]
        let entries = zip(roster, ["56", "48", "63", "39"]).map { Entry(playerID: $0.id, score: $1, isWinner: $1 == "63") }
        let session = GameSession(game: "Lantern Grove", entries: entries)
        let app = try launch(journalWith: [session], roster: roster, environment: ["TABLETOP_LEDGER_TEST_MATCH": "host"])
        defer { app.terminate() }
        let tab = app.tabBars.buttons["Inbox"]
        XCTAssertTrue(tab.wait(for: \.isHittable, toEqual: true, timeout: 15))
        tab.tap()
        let item = app.buttons["player-request"]
        XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(item.label.contains("Rowan Vale") && item.label.contains("Unread"))
        XCTAssertTrue(app.staticTexts["1 unread"].exists)
        if approve { capturePlayerRequest("host-inbox") }
        item.tap()
        let button = app.buttons[approve ? "approve-player-request" : "decline-player-request"]
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.navigationBars[session.game].exists)
        let invite = app.buttons["invite-to-session"]
        XCTAssertTrue(invite.label.contains("Manage access"))
        if approve { capturePlayerRequest("host-review") }
        button.tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 5))
        XCTAssertTrue(invite.label.contains("Manage access"))
        invite.tap()
        XCTAssertTrue(app.buttons["manage-session-access"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["invite-player-1"].exists)
        XCTAssertEqual(app.buttons["invite-player-2"].exists, !approve)
        app.navigationBars["Invite to session"].buttons["Close"].tap()
        app.navigationBars[session.game].buttons["Back"].tap()
        XCTAssertTrue(app.staticTexts["0 unread"].waitForExistence(timeout: 5))
        XCTAssertFalse(item.exists)
    }

    private func launchLongInbox(caughtUp: Bool = false, textSize: UIContentSizeCategory? = nil) throws -> XCUIApplication {
        let roster = [Player(name: "Holly", isMe: true), Player(name: "Sam"), Player(name: "Finch"), Player(name: "Ash")]
        let sessions = ["Lantern Grove", "Pine Valley", "Autumn Lake"].enumerated().map { index, title in
            let entries = zip(roster, ["56", "72", "63", "39"]).map {
                Entry(playerID: $0.id, score: $1, isWinner: $1 == "72")
            }
            let date = Calendar.current.date(byAdding: .day, value: -index, to: .now)!
            return GameSession(game: title, date: date, entries: entries)
        }
        let app = try launch(journalWith: sessions, roster: roster, textSize: textSize,
                             environment: ["TABLETOP_LEDGER_TEST_INBOX": caughtUp ? "caught-up" : "mixed"])
        let tab = app.tabBars.buttons["Inbox"]
        XCTAssertTrue(tab.wait(for: \.isHittable, toEqual: true, timeout: 15))
        XCTAssertEqual(app.buttons["Games played"].value as? String, "3")
        tab.tap()
        return app
    }

    private func captureLongInbox(_ state: String) {
        let image = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        image.name = "issue-239-\(state)"
        image.lifetime = .keepAlways
        add(image)
    }

    func testMixedInboxAcceptsOlderInviteAndOpensAllSharedSessions() throws {
        let app = try launchLongInbox()
        defer { app.terminate() }
        let invitations = app.buttons.matching(identifier: "pending-invitation")
        let player = app.buttons["player-request"]
        let connect = app.buttons["Connect"]
        XCTAssertTrue(app.staticTexts["4 to review"].waitForExistence(timeout: 8))
        XCTAssertTrue(connect.isHittable && app.buttons["Decline"].isHittable)
        XCTAssertTrue(player.label.contains("Unread") && player.label.contains("Lantern Grove"))
        XCTAssertLessThan(connect.frame.maxY, player.frame.minY)
        XCTAssertLessThan(player.frame.maxY, invitations.firstMatch.frame.minY)
        captureLongInbox("pending")
        connect.tap()
        XCTAssertTrue(app.staticTexts["3 unread"].waitForExistence(timeout: 5))
        XCTAssertFalse(connect.exists)
        XCTAssertEqual(invitations.count, 12)
        XCTAssertTrue(invitations.firstMatch.label.contains("Sage Ash"))
        let oldUnread = invitations.element(boundBy: 1)
        XCTAssertTrue(oldUnread.label.contains("Mira Vale") && oldUnread.label.contains("Unread"))
        XCTAssertFalse(invitations.element(boundBy: 2).label.contains("Unread"))
        XCTAssertTrue(invitations.element(boundBy: 11).label.contains("Luna Field"))
        captureLongInbox("invitations")
        oldUnread.tap()
        app.buttons["Accept invitation"].tap()
        let detail = app.navigationBars["Shared session"]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["shared-game"].label, "Lunar Market")
        detail.buttons["Back"].tap()
        XCTAssertTrue(app.staticTexts["11 pending"].waitForExistence(timeout: 5))
        XCTAssertEqual(invitations.count, 11)
        XCTAssertFalse(invitations.matching(NSPredicate(format: "label CONTAINS 'Mira Vale'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["2 unread"].exists && player.exists)
        app.buttons["jump-to-recaps"].tap()
        let all = app.buttons["See all shared sessions"]
        XCTAssertTrue(all.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.buttons["Ask to connect"].isHittable && app.buttons["Dismiss"].isHittable)
        XCTAssertTrue(app.staticTexts["3 of 8"].exists)
        let recaps = app.buttons.matching(identifier: "accepted-recap")
        XCTAssertEqual(recaps.count, 3)
        for (index, game) in ["Willow Ferry", "Clover Cove", "Amber Trail"].enumerated() {
            XCTAssertTrue(recaps.element(boundBy: index).label.contains(game))
        }
        captureLongInbox("recent-recaps")
        all.tap()
        XCTAssertTrue(app.navigationBars["All Sessions"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["remove-filter-shared"].exists)
        XCTAssertEqual(app.staticTexts["session-result-count"].label, "8 of 11 sessions")
        captureLongInbox("all-shared")
        let shared = app.buttons.matching(identifier: "all-sessions-shared-session")
        let oldest = shared.matching(NSPredicate(format: "label CONTAINS 'Lunar Market'")).firstMatch
        XCTAssertTrue(app.revealBySwipingUp(oldest, maxSwipes: 4))
        XCTAssertTrue(shared.matching(NSPredicate(format: "label CONTAINS 'Birch Isles'")).firstMatch.exists)
        oldest.tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 6))
        XCTAssertEqual(app.staticTexts["shared-game"].label, "Lunar Market")
        detail.buttons["All Sessions"].tap()
        XCTAssertTrue(app.navigationBars["All Sessions"].waitForExistence(timeout: 5))
        app.tabBars.buttons["History"].tap()
        XCTAssertEqual(app.buttons["Games played"].value as? String, "3")
    }

    func testMixedInboxDeclineAndAskUseExistingConnections() throws {
        let app = try launchLongInbox()
        defer { app.terminate() }
        let decline = app.buttons["Decline"]
        XCTAssertTrue(decline.wait(for: \.isHittable, toEqual: true, timeout: 8))
        app.buttons["View recap for Birch Isles"].tap()
        let detail = app.navigationBars["Shared session"]
        XCTAssertTrue(detail.waitForExistence(timeout: 6))
        XCTAssertEqual(app.staticTexts["shared-game"].label, "Birch Isles")
        XCTAssertTrue(decline.exists)
        detail.buttons["Back"].tap()
        XCTAssertTrue(app.staticTexts["4 to review"].waitForExistence(timeout: 5))
        decline.tap()
        XCTAssertTrue(app.staticTexts["3 unread"].waitForExistence(timeout: 5))
        app.buttons["jump-to-recaps"].tap()
        let ask = app.buttons["Ask to connect"]
        XCTAssertTrue(ask.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "Ask to connect").count, 1)
        XCTAssertTrue(app.staticTexts["Remember Sam for future invites?"].exists)
        ask.tap()
        XCTAssertTrue(ask.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["3 of 7"].exists)
        app.tabBars.buttons["Me"].tap()
        app.openSharingSettings()
        let cancel = app.buttons["Cancel request for Sam"]
        XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 6))
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        app.navigationBars["Sharing connections"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        app.tabBars.buttons["Inbox"].tap()
        XCTAssertFalse(ask.exists)
        XCTAssertFalse(decline.exists)
        XCTAssertTrue(app.staticTexts["3 unread"].exists)
    }

    func testMixedInboxDismissalSurvivesRelaunch() throws {
        let app = try launchLongInbox()
        defer { app.terminate() }
        app.buttons["jump-to-recaps"].tap()
        let dismiss = app.buttons["Dismiss"]
        XCTAssertTrue(dismiss.wait(for: \.isHittable, toEqual: true, timeout: 5))
        dismiss.tap()
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 5))
        app.launch()
        app.tabBars.buttons["Inbox"].tap()
        XCTAssertTrue(app.staticTexts["4 to review"].waitForExistence(timeout: 8))
        app.buttons["jump-to-recaps"].tap()
        XCTAssertTrue(app.buttons["See all shared sessions"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(dismiss.exists || app.buttons["Ask to connect"].exists)
        XCTAssertTrue(app.staticTexts["3 of 7"].exists)
    }

    func testMixedInboxAtAccessibilitySize() throws {
        let app = try launchLongInbox(textSize: .accessibilityExtraExtraExtraLarge)
        defer { app.terminate() }
        let decline = app.buttons["Decline"]
        let connect = app.buttons["Connect"]
        XCTAssertTrue(decline.waitForExistence(timeout: 8))
        XCTAssertTrue(app.revealBySwipingUp(decline, maxSwipes: 6))
        XCTAssertGreaterThanOrEqual(decline.frame.height, 44)
        XCTAssertLessThan(decline.frame.maxY, connect.frame.minY)
        XCTAssertLessThanOrEqual(connect.frame.maxX, app.frame.maxX)
        decline.tap()
        XCTAssertTrue(decline.waitForNonExistence(timeout: 5))
        let jump = app.buttons["jump-to-recaps"]
        for _ in 0..<6 where !jump.isHittable { app.swipeDown() }
        jump.tap()
        XCTAssertTrue(app.revealBySwipingUp(app.buttons["See all shared sessions"], maxSwipes: 6))
    }

    func testCaughtUpInboxKeepsAllSharedSessionsReachable() throws {
        let app = try launchLongInbox(caughtUp: true)
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["You’re all caught up"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Pending"].exists)
        XCTAssertFalse(app.buttons["jump-to-recaps"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "accepted-recap").count, 3)
        XCTAssertTrue(app.buttons["See all shared sessions"].isHittable)
        captureLongInbox("caught-up")
        app.buttons["See all shared sessions"].tap()
        let filter = app.buttons["remove-filter-shared"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        filter.tap()
        XCTAssertTrue(app.staticTexts["10 sessions · 7 shared"].waitForExistence(timeout: 5))
        XCTAssertFalse(filter.exists)
    }

    func testInboxReviewDeferAcceptAndReopen() throws {
        let app = try launchInbox()
        defer { app.terminate() }
        let inbox = app.tabBars.buttons["Inbox"]
        XCTAssertTrue(inbox.wait(for: \.isHittable, toEqual: true, timeout: 15))
        XCTAssertTrue(app.buttons["See all 4 sessions"].waitForExistence(timeout: 5))
        let played = app.buttons["Games played"]
        XCTAssertEqual(played.value as? String, "2")
        captureInbox("history")
        inbox.tap()
        let pending = app.buttons.matching(identifier: "pending-invitation")
        let recaps = app.buttons.matching(identifier: "accepted-recap")
        XCTAssertTrue(pending.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(pending.count, 3)
        XCTAssertEqual(recaps.count, 2)
        let first = pending.element(boundBy: 0)
        XCTAssertTrue(first.label.contains("Sage Ash") && first.label.contains("Unread"))
        XCTAssertFalse(pending.element(boundBy: 2).label.contains("Unread"))
        XCTAssertTrue(app.staticTexts["2 unread invites"].exists)
        captureInbox("inbox")
        first.tap()
        let accept = app.buttons["Accept invitation"]
        XCTAssertTrue(accept.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(app.staticTexts["Moonlit Harbor"].exists)
        captureInbox("review")
        app.buttons["Not now"].tap()
        XCTAssertTrue(app.staticTexts["1 unread invite"].waitForExistence(timeout: 5))
        XCTAssertEqual(pending.count, 3)
        XCTAssertTrue(first.label.contains("Piper Oak") && first.label.contains("Unread"))
        let deferred = pending.element(boundBy: 1)
        XCTAssertTrue(deferred.label.contains("Sage Ash") && !deferred.label.contains("Unread"))
        deferred.tap()
        accept.tap()
        let detail = app.navigationBars["Shared session"]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["shared-game"].label, "Moonlit Harbor")
        XCTAssertTrue(app.staticTexts["Read-only session"].exists)
        XCTAssertFalse(app.buttons["session-actions"].exists)
        captureInbox("accepted")
        detail.buttons["Back"].tap()
        XCTAssertTrue(inbox.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertEqual(pending.count, 2)
        XCTAssertEqual(recaps.count, 3)
        XCTAssertFalse(app.buttons["See all shared sessions"].exists)
        recaps.element(boundBy: 1).tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["shared-game"].label, "Willow Ferry")
        detail.buttons["Back"].tap()
        app.tabBars.buttons["History"].tap()
        XCTAssertTrue(app.buttons["See all 5 sessions"].waitForExistence(timeout: 5))
        XCTAssertEqual(played.value as? String, "2")
    }

    func testInboxReviewAtAccessibilitySize() throws {
        let app = try launchInbox(textSize: .accessibilityExtraExtraExtraLarge)
        defer { app.terminate() }
        let inbox = app.tabBars.buttons["Inbox"]
        XCTAssertTrue(inbox.wait(for: \.isHittable, toEqual: true, timeout: 15))
        inbox.tap()
        let first = app.buttons.matching(identifier: "pending-invitation").firstMatch
        XCTAssertTrue(app.revealBySwipingUp(first, maxSwipes: 4))
        first.tap()
        let later = app.buttons["Not now"]
        XCTAssertTrue(app.revealBySwipingUp(later, maxSwipes: 5))
        XCTAssertTrue(app.buttons["Accept invitation"].isHittable)
        later.tap()
        let deferred = app.buttons.matching(identifier: "pending-invitation").element(boundBy: 1)
        XCTAssertTrue(deferred.waitForExistence(timeout: 5))
        XCTAssertTrue(deferred.label.contains("Sage Ash") && !deferred.label.contains("Unread"))
        XCTAssertTrue(first.label.contains("Piper Oak") && first.label.contains("Unread"))
    }

    func testInvitationConsentRecentAndProfileSessions() throws {
        let newest = makeSession(game: "Mosslight Routes", scores: ["57", "42"], winners: [0])
        let oldest = makeSession(game: "Copper Canopy", scores: ["41", "60"], winners: [1], daysEarlier: 2)
        let app = try launch(journalWith: [oldest, newest], invitation: true)
        defer { app.terminate() }
        let prompt = app.alerts["Session invitation"]
        let accept = prompt.buttons["Accept invitation"]
        let recent = app.buttons["history-shared-session"]
        XCTAssertTrue(accept.wait(for: \.isHittable, toEqual: true, timeout: 15))
        XCTAssertLessThan(prompt.frame.height, app.frame.height * 0.6)
        XCTAssertFalse(prompt.staticTexts["Lantern Grove"].exists)
        XCTAssertFalse(prompt.staticTexts["Briar Lake"].exists)
        prompt.buttons["Not now"].tap()
        XCTAssertTrue(app.buttons["See all 2 sessions"].waitForExistence(timeout: 8))
        XCTAssertFalse(recent.exists)
        XCTAssertEqual(app.buttons["Games played"].value as? String, "2")
        XCTAssertEqual(app.buttons["Played with"].value as? String, "1")

        app.launchEnvironment["TABLETOP_LEDGER_VERIFY_JOURNAL"] = "1"
        app.launch()
        XCTAssertTrue(accept.wait(for: \.isHittable, toEqual: true, timeout: 15))
        accept.tap()
        let detail = app.navigationBars["Shared session"]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["shared-game"].label, "Lantern Grove")
        XCTAssertTrue(app.staticTexts["Read-only session"].exists)
        XCTAssertFalse(app.staticTexts["Synthetic owner notes"].exists)
        XCTAssertFalse(app.buttons["session-actions"].exists)
        XCTAssertFalse(app.buttons["invite-to-session"].exists)
        capture("accepted-recap")
        detail.buttons["Back"].tap()
        XCTAssertTrue(recent.waitForExistence(timeout: 8))
        XCTAssertTrue(recent.label.contains("Lantern Grove") && recent.label.contains("Shared"))
        XCTAssertLessThan(historyRow(for: newest, in: app).frame.minY, recent.frame.minY)
        XCTAssertLessThan(recent.frame.minY, historyRow(for: oldest, in: app).frame.minY)
        XCTAssertTrue(app.buttons["See all 3 sessions"].exists)
        XCTAssertEqual(app.buttons["Games played"].value as? String, "2")
        XCTAssertEqual(app.buttons["Played with"].value as? String, "1")
        capture("recent-sessions")
        recent.tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        detail.buttons["Back"].tap()

        app.tabBars.buttons["Me"].tap()
        let link = app.buttons["profile-all-sessions"]
        XCTAssertTrue(app.revealBySwipingUp(link, maxSwipes: 5))
        XCTAssertEqual(link.value as? String, "2 logged sessions, 1 shared")
        link.tap()
        let shared = app.buttons["all-sessions-shared-session"]
        let local = app.buttons["all-sessions-session-\(newest.id.uuidString)"]
        let older = app.buttons["all-sessions-session-\(oldest.id.uuidString)"]
        XCTAssertTrue(shared.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(shared.label.contains("Shared"))
        XCTAssertLessThan(local.frame.minY, shared.frame.minY)
        XCTAssertLessThan(shared.frame.minY, older.frame.minY)
        capture("all-sessions")

        app.buttons["session-filters"].tap()
        let toggle = app.switches["filter-shared-sessions"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        if !toggle.isHittable { app.swipeUp() }
        (toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle).tap()
        let apply = app.buttons["apply-session-filters"]
        XCTAssertTrue(apply.wait(for: \.label, toEqual: "Show 1 session", timeout: 8))
        capture("shared-filter")
        apply.tap()
        XCTAssertTrue(app.staticTexts["1 of 3 sessions"].waitForExistence(timeout: 8))
        XCTAssertFalse(local.exists)
        XCTAssertFalse(older.exists)
        shared.tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        detail.buttons["shared-session-actions"].tap()
        app.buttons["Remove from my view"].tap()
        app.alerts["Remove shared session?"].buttons["Remove"].tap()
        XCTAssertTrue(app.staticTexts["No matching sessions"].waitForExistence(timeout: 8))
        XCTAssertFalse(shared.exists)
        app.buttons["remove-filter-shared"].tap()
        XCTAssertTrue(local.waitForExistence(timeout: 8))
        app.tabBars.buttons["History"].tap()
        XCTAssertTrue(app.buttons["See all 2 sessions"].waitForExistence(timeout: 8))
        XCTAssertFalse(recent.exists)
        // The hosted received-session lifecycle test verifies exact journal
        // bytes and retries with the same recap. Relaunching with the invitation
        // fixture disabled just renders the same two private rows again.
    }

    private func groupJournal() -> JournalData {
        let roster = [Player(name: "Quinn", isMe: true), Player(name: "Robin"),
                      Player(name: "Robin"), Player(name: "Ash")]
        let game = GameSession(game: "Willow Crossing", date: Date(timeIntervalSince1970: 1_795_953_600),
                               entries: [Entry(playerID: roster[0].id, score: "61"),
                                         Entry(playerID: roster[1].id, score: "87", isWinner: true),
                                         Entry(playerID: roster[2].id, score: "72"),
                                         Entry(playerID: roster[3].id)])
        return JournalData(players: roster, sessions: [game])
    }

    func testGroupRecipientReviewsOnlyTheirOwnSuggestion() throws {
        let app = try launch(journalWith: [], invitation: true, groupInvitation: groupJournal())
        defer { app.terminate() }
        let accept = app.alerts["Session invitation"].buttons["Accept invitation"]
        XCTAssertTrue(accept.wait(for: \.isHittable, toEqual: true, timeout: 15))
        accept.tap()
        let count = app.buttons["count-shared-session"]
        XCTAssertTrue(count.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(app.staticTexts["Player 3 · Score 72 · Loss"].exists)
        for index in 0..<4 {
            let row = app.descendants(matching: .any).matching(identifier: "shared-score-row-\(index)").firstMatch
            XCTAssertTrue(row.exists)
            XCTAssertEqual(row.label.contains("Suggested for you"), index == 2)
        }
        XCTAssertFalse(app.buttons["stop-counting"].exists)
        capture("issue-193-recipient")
        let decline = app.buttons["decline-participation"]
        XCTAssertTrue(app.revealBySwipingUp(decline, maxSwipes: 2))
        decline.tap()
        XCTAssertTrue(app.buttons["review-player"].waitForExistence(timeout: 5))
    }

    private func openCurrentInvitations(largeText: Bool = false) throws -> XCUIApplication {
        let journal = groupJournal()
        let game = try XCTUnwrap(journal.sessions.first)
        let app = try launch(journalWith: [game], roster: journal.players,
                             textSize: largeText ? .extraExtraLarge : nil,
                             environment: ["TABLETOP_LEDGER_TEST_GROUP": "1",
                                           "TABLETOP_LEDGER_TEST_GROUP_STATUSES": largeText ? "large" : "mixed"])
        openSavedSession(game, in: app)
        let manage = app.buttons["invite-to-session"]
        XCTAssertTrue(app.revealBySwipingUp(manage, maxSwipes: 3))
        manage.tap()
        XCTAssertTrue(app.buttons["group-guest-0"].waitForExistence(timeout: 5))
        return app
    }

    func testInvitationStatusesRefreshAndStayWithEachGuest() throws {
        let app = try openCurrentInvitations()
        defer { app.terminate() }
        let first = app.buttons["group-guest-0"]
        let second = app.buttons["group-guest-1"]
        let viewer = app.buttons["group-guest-2"]
        XCTAssertTrue(first.label.contains("Accepted"))
        XCTAssertFalse(first.label.contains("Pending"))
        XCTAssertTrue(second.label.contains("Pending"))
        XCTAssertFalse(second.label.contains("Accepted"))
        XCTAssertTrue(viewer.label.contains("View only") && viewer.label.contains("Accepted"))
        capture("issue-201-badges")

        let frame = second.frame
        let original = first.label
        let updated = second.label.replacingOccurrences(of: "Pending", with: "Accepted")
        app.buttons["refresh-invitation-statuses"].tap()
        XCTAssertTrue(second.wait(for: \.label, toEqual: updated, timeout: 5))
        XCTAssertTrue(second.label.contains("Accepted"))
        XCTAssertEqual(second.frame, frame)
        capture("issue-201-refreshed")

        app.navigationBars["Invite to session"].buttons.firstMatch.tap()
        let manage = app.buttons["invite-to-session"]
        XCTAssertTrue(app.revealBySwipingUp(manage, maxSwipes: 3))
        manage.tap()
        XCTAssertTrue(app.staticTexts["invitation-status-unavailable"].waitForExistence(timeout: 5))
        XCTAssertTrue(first.label.contains("elm@example.com"))
        XCTAssertFalse(first.label.contains("Pending") || first.label.contains("Accepted"))
        XCTAssertTrue(second.label.contains("Accepted"))
        XCTAssertTrue(viewer.label.contains("Accepted"))
        capture("issue-201-unavailable")

        let scroll = app.scrollViews.firstMatch
        let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
        let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(first.wait(for: \.label, toEqual: original, timeout: 8), first.label)
        XCTAssertFalse(app.staticTexts["invitation-status-unavailable"].exists)
        XCTAssertTrue(second.label.contains("Accepted"))
    }

    func testInvitationBadgesWithLargeTextAndLongAddress() throws {
        let app = try openCurrentInvitations(largeText: true)
        defer { app.terminate() }
        let first = app.buttons["group-guest-0"]
        XCTAssertTrue(first.label.contains("elm.game.night@example.com"))
        XCTAssertTrue(first.label.contains("2. Robin · Score 87"))
        XCTAssertTrue(first.label.contains("Accepted"))
        XCTAssertTrue(app.buttons["group-guest-1"].label.contains("Pending"))
        XCTAssertTrue(app.buttons["show-invitation-links"].isHittable)
        capture("issue-201-large")
    }

    func testInlineRecipientContactsFillOnlyTheChosenEmail() throws {
        let journal = groupJournal()
        let game = try XCTUnwrap(journal.sessions.first)
        let app = try launch(journalWith: [game], roster: journal.players,
                             environment: ["TABLETOP_LEDGER_TEST_GROUP": "1",
                                           "TABLETOP_LEDGER_TEST_CONTACTS_ACCESS": "limited"])
        defer { app.terminate() }
        func tap(_ element: XCUIElement, line: UInt = #line) {
            XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 8), line: line)
            element.tap()
        }

        openSavedSession(game, in: app)
        let invite = app.buttons["invite-to-session"]
        XCTAssertTrue(app.revealBySwipingUp(invite, maxSwipes: 3))
        tap(invite)
        let open = app.buttons["add-group-guest"]
        let field = app.textFields["group-email"]
        let save = app.buttons["save-group-guest"]
        let suggestions = app.buttons.matching(identifier: "group-email-suggestion")
        tap(open)
        tap(field)
        XCTAssertEqual(app.textFields.count, 1)
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(suggestions.firstMatch.exists)
        field.typeText("guest+games@example.net")
        XCTAssertTrue(save.isEnabled)
        XCTAssertFalse(suggestions.firstMatch.exists)
        capture("issue-203-manual")
        tap(app.buttons["Clear recipient email"])
        field.typeText("mira.patel@")
        XCTAssertTrue(suggestions.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(suggestions.count, 1)
        XCTAssertTrue(suggestions.firstMatch.label.contains("mira.patel@example.net"))
        XCTAssertFalse(save.isEnabled)
        capture("issue-203-email-match")

        // A complete manual address can be submitted even with a matching suggestion.
        field.typeText("example.net")
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(suggestions.firstMatch.exists)
        tap(save)
        let first = app.buttons["draft-viewer-0"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(first.label.contains("mira.patel@example.net"))
        XCTAssertTrue(first.label.contains("View only"))
        tap(app.buttons["group-invitations"])
        XCTAssertTrue(app.navigationBars["Review invitations"].waitForExistence(timeout: 5))
        tap(app.buttons["create-invitations"])
        let delivery = app.navigationBars["Private links"]
        tap(delivery.buttons["Done"])

        // Editing an existing group uses the same field. Selection never grants access.
        XCTAssertTrue(app.buttons["group-guest-0"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.revealBySwipingUp(open, maxSwipes: 3))
        tap(open)
        tap(field)
        field.typeText("Mira")
        XCTAssertTrue(suggestions.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(suggestions.count, 3)
        XCTAssertFalse(save.isEnabled)
        let home = suggestions.element(boundBy: 0)
        let work = suggestions.element(boundBy: 1)
        XCTAssertTrue(home.label.contains("Mira Chen") && home.label.contains("Home"))
        XCTAssertTrue(home.label.contains("mira.chen@example.com"))
        XCTAssertTrue(work.label.contains("Mira Chen") && work.label.contains("Work"))
        XCTAssertTrue(work.label.contains("mchen@example.org"))
        capture("issue-203-addresses")
        tap(work)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "mchen@example.org")
        XCTAssertFalse(suggestions.firstMatch.exists)
        XCTAssertTrue(save.isEnabled)
        capture("issue-203-filled")
        tap(save)
        let added = app.buttons["draft-viewer-0"]
        XCTAssertTrue(added.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["group-guest-1"].exists)
        XCTAssertTrue(added.label.contains("mchen@example.org") && added.label.contains("View only"))
        XCTAssertFalse(added.label.contains("Mira"))
        XCTAssertFalse(delivery.exists)
        XCTAssertTrue(app.buttons["group-invitations"].isEnabled)
        capture("issue-203-view-only")
    }

    func testInvitationLinkActionsStayWithEachGuest() throws {
        let app = try openInvitations(activities: "share,copy,cancel,fail")
        defer { app.terminate() }
        let first = invitation(for: "elm@example.com", in: app)
        let second = invitation(for: "oak@example.com", in: app)
        let third = invitation(for: "ivy@example.com", in: app)

        XCTAssertTrue(first.label.contains("Share invitation"))
        first.tap()
        XCTAssertTrue(first.label.contains("Link shared"))
        XCTAssertTrue(first.label.contains("Share again"))
        XCTAssertTrue(second.label.contains("Share invitation"))
        second.tap()
        XCTAssertTrue(second.label.contains("Link copied"))
        XCTAssertTrue(second.label.contains("Share again"))
        let shared = first.label
        let copied = second.label
        first.tap()  // Cancel a copy.
        XCTAssertEqual(first.label, shared)
        second.tap() // A share completes with an error.
        XCTAssertEqual(second.label, copied)
        XCTAssertTrue(third.label.contains("Share invitation"))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'delivery or acceptance'")).firstMatch.exists)
        capture("issue-202-invitations")

        let done = app.navigationBars["Private links"].buttons["Done"]
        let suggestions = app.navigationBars["Invite to session"]
        done.tap()
        XCTAssertTrue(suggestions.waitForExistence(timeout: 5))
        app.buttons["show-invitation-links"].tap()
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(first.label, shared)
        XCTAssertEqual(second.label, copied)

        // Keep one real system activity for the URL. The scripted cancellation
        // above runs the same completion handler without presenting a second sheet.
        first.tap()
        let sheet = app.otherElements["ShareSheet.RemoteContainerView"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 12))
        let copy = sheet.descendants(matching: .any).matching(NSPredicate(format: "label == 'Copy'")).firstMatch
        XCTAssertTrue(copy.wait(for: \.isHittable, toEqual: true, timeout: 8))
        copy.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8))
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(first.label.contains("Link copied"))
        XCTAssertFalse(first.label.contains("Link shared"))
        XCTAssertEqual(second.label, copied)
        XCTAssertTrue(third.label.contains("Share invitation"))

        done.tap()
        XCTAssertTrue(suggestions.waitForExistence(timeout: 5))
        suggestions.buttons.firstMatch.tap()
        showInvitations(in: app)
        XCTAssertTrue(first.label.contains("Share invitation"))
        XCTAssertTrue(second.label.contains("Share invitation"))
    }

    func testInvitationLinkActionsAtLargeText() throws {
        let app = try openInvitations(activities: "share,copy", textSize: .accessibilityMedium)
        defer { app.terminate() }
        let first = invitation(for: "elm.boardgames@example.com", in: app)
        let second = invitation(for: "oak@example.com", in: app)
        first.tap()
        second.tap()
        XCTAssertTrue(first.label.contains("Link shared"))
        XCTAssertTrue(second.label.contains("Link copied"))
        let names = app.staticTexts.matching(identifier: "link-recipient")
        let address = names.element(boundBy: 0)
        XCTAssertEqual(address.label, "elm.boardgames@example.com")
        XCTAssertGreaterThan(address.frame.height, names.element(boundBy: 1).frame.height)
        XCTAssertLessThanOrEqual(address.frame.maxY, first.frame.minY)
        XCTAssertLessThanOrEqual(first.frame.maxY, second.frame.minY)
        capture("issue-202-invitations-large-text")
    }

    private func invitation(for address: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS[c] 'share'", address)).firstMatch
    }

    private func openInvitations(activities: String, textSize: UIContentSizeCategory = .large) throws -> XCUIApplication {
        let journal = groupJournal()
        let game = try XCTUnwrap(journal.sessions.first)
        let first = textSize.isAccessibilityCategory ? "elm.boardgames@example.com" : "elm@example.com"
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName", textSize.rawValue]
        app.launchEnvironment = [
            "TABLETOP_LEDGER_TEST_JOURNAL": try JSONEncoder().encode(journal).base64EncodedString(),
            "TABLETOP_LEDGER_TEST_JOURNAL_ID": UUID().uuidString,
            "TABLETOP_LEDGER_TEST_GROUP": "1",
            "TABLETOP_LEDGER_TEST_RECIPIENTS": "\(first),oak@example.com,ivy@example.com,pine@example.com,reed@example.com",
            "TABLETOP_LEDGER_TEST_ACTIVITIES": activities
        ]
        app.launch()
        if textSize.isAccessibilityCategory {
            XCTAssertTrue(app.buttons["Log game"].wait(for: \.isHittable, toEqual: true, timeout: 15))
            app.swipeUp()
        }
        openSavedSession(game, in: app)
        showInvitations(in: app)
        return app
    }

    private func showInvitations(in app: XCUIApplication) {
        let manage = app.buttons["invite-to-session"]
        XCTAssertTrue(manage.becomesHittable(within: 8))
        manage.tap()
        let send = app.buttons["show-invitation-links"]
        XCTAssertTrue(send.becomesHittable(within: 5))
        send.tap()
        XCTAssertTrue(app.navigationBars["Private links"].appears(within: 5))
    }

    private func mixedInvitations(accepted: Bool, guestRequest: Bool = false) throws -> XCUIApplication {
        let players = [Player(name: "Me", isMe: true), Player(name: "Briar"), Player(name: "Iris")]
        let game = GameSession(game: "Cedar Hollow", date: Date(timeIntervalSince1970: 1_795_953_600),
                               entries: [Entry(playerID: players[0].id, score: "42"),
                                         Entry(playerID: players[1].id, score: "67", isWinner: true),
                                         Entry(playerID: players[2].id, score: "54")],
                               rating: 4, notes: "A close finish at the river.")
        let prior = GameSession(game: "Birch Vale", date: game.date.addingTimeInterval(-86400),
                                entries: [Entry(playerID: players[0].id), Entry(playerID: players[1].id)])
        let mode = guestRequest ? "guest-request" : (accepted ? "accepted" : "mixed")
        let app = try launch(journalWith: [game, prior], roster: players,
                             environment: ["TABLETOP_LEDGER_TEST_GROUP": "1",
                                           "TABLETOP_LEDGER_TEST_CONTACTS_ACCESS": "limited",
                                           "TABLETOP_LEDGER_TEST_CONNECTIONS": mode])
        if guestRequest {
            let inbox = app.tabBars.buttons["Inbox"]
            XCTAssertTrue(inbox.waitForExistence(timeout: 8))
            XCTAssertEqual((inbox.value as? String)?.split(separator: " ").first, "1")
        }
        openSavedSession(game, in: app)
        let invite = app.buttons["invite-to-session"]
        XCTAssertTrue(invite.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(app.buttons["invite-connected-player"].exists)
        if !accepted { capture("issue-219-session") }
        invite.tap()
        let skip = app.buttons["Continue without changing"]
        XCTAssertTrue(skip.wait(for: \.isHittable, toEqual: true, timeout: 8))
        skip.tap()
        XCTAssertTrue(app.navigationBars["Invite to session"].waitForExistence(timeout: 5))
        return app
    }

    private func draftAdditionalViewer(in app: XCUIApplication) {
        let review = app.buttons["group-invitations"]
        app.buttons["add-group-guest"].tap()
        let viewer = app.textFields["group-email"]
        XCTAssertTrue(viewer.becomesHittable(within: 5))
        viewer.tap()
        viewer.typeText("reed@example.org")
        app.buttons["save-group-guest"].tap()
        XCTAssertTrue(review.becomesHittable(within: 5))
        XCTAssertTrue(review.label.contains("1 invitation"))
    }

    func testMixedPlayerInvitationsAndAddLater() throws {
        let app = try mixedInvitations(accepted: false)
        defer { app.terminate() }
        let review = app.buttons["group-invitations"]
        let create = app.buttons["create-invitations"]
        let links = app.navigationBars["Private links"]
        let close = app.navigationBars["Invite to session"].buttons.firstMatch
        let connected = app.buttons["invite-player-1"]
        let other = app.buttons["invite-player-2"]
        XCTAssertFalse(review.isEnabled)
        XCTAssertFalse(app.buttons["invite-player-0"].exists)
        XCTAssertTrue(connected.label.contains("Connected"))
        XCTAssertFalse(other.label.contains("Connected"))
        XCTAssertFalse(connected.isSelected)
        XCTAssertFalse(other.isSelected)
        capture("issue-219-choose")
        connected.tap()
        XCTAssertTrue(app.buttons["invite-suggest-1"].isSelected)
        XCTAssertFalse(app.textFields["invite-email-1"].exists)
        XCTAssertTrue(review.isEnabled)
        other.tap()
        XCTAssertFalse(review.isEnabled)
        let field = app.textFields["invite-email-2"]
        field.tap()
        field.typeText("iris@example.org\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(review.isEnabled)
        XCTAssertTrue(app.buttons["invite-suggest-2"].isSelected)
        capture("issue-219-players")
        review.tap()
        XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.staticTexts["“Did you play as Briar?”"].exists)
        XCTAssertTrue(app.staticTexts["“Did you play as Iris?”"].exists)
        capture("issue-219-review")
        create.tap()
        XCTAssertTrue(links.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Copy link for Briar"].exists)
        XCTAssertTrue(app.buttons["Share invitation for iris@example.org"].exists)
        capture("issue-219-links")
        app.buttons["Copy link for Briar"].tap()
        XCTAssertTrue(app.staticTexts["Link copied"].waitForExistence(timeout: 5))
        links.buttons["Done"].tap()
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5))
        close.tap()
        app.buttons["invite-to-session"].tap()
        XCTAssertTrue(app.buttons["group-guest-1"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["ask-guest-1"].exists)
        draftAdditionalViewer(in: app)
        review.tap()
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["View only"].exists)
        XCTAssertFalse(app.staticTexts["“Did you play as Briar?”"].exists)
        create.tap()
        XCTAssertTrue(links.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Copy link for reed@example.org"].exists)
        XCTAssertFalse(app.buttons["Copy link for Briar"].exists)
        links.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["group-guest-2"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["group-guest-0"].label.contains("Briar"))
        XCTAssertTrue(app.buttons["group-guest-1"].label.contains("iris@example.org"))
    }

    func testDisconnectedPlayerCanBeInvitedAgainWithoutRevokingEarlierRecap() throws {
        let app = try mixedInvitations(accepted: false)
        defer { app.terminate() }
        let bar = app.navigationBars["Invite to session"]
        let player = app.buttons["invite-player-1"]
        XCTAssertTrue(player.label.contains("Connected"))
        bar.buttons.firstMatch.tap()
        app.tabBars.buttons["Me"].tap()
        app.buttons["profile-settings"].tap()
        app.buttons["sharing-connections"].tap()
        let disconnect = app.buttons["Disconnect from Briar"]
        XCTAssertTrue(disconnect.wait(for: \.isHittable, toEqual: true, timeout: 8))
        disconnect.tap()
        XCTAssertTrue(disconnect.waitForNonExistence(timeout: 5))
        app.navigationBars["Sharing connections"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        app.tabBars.buttons["History"].tap()
        app.buttons["invite-to-session"].tap()
        XCTAssertTrue(player.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(player.label.contains("Connected"))
        player.tap()
        let field = app.textFields["invite-email-1"]
        field.tap()
        field.typeText("briar@example.org\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        app.buttons["group-invitations"].tap()
        XCTAssertTrue(app.staticTexts["“Did you play as Briar?”"].waitForExistence(timeout: 5))
        app.buttons["create-invitations"].tap()
        let delivery = app.navigationBars["Private links"]
        XCTAssertTrue(delivery.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Share invitation for briar@example.org"].exists)
        delivery.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["group-guest-0"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["ask-guest-0"].exists)
        bar.buttons.firstMatch.tap()
        app.returnToHistoryFromSession()
        let prior = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Birch Vale'")).firstMatch
        XCTAssertTrue(prior.wait(for: \.isHittable, toEqual: true, timeout: 8))
        prior.tap()
        app.buttons["invite-to-session"].tap()
        XCTAssertTrue(app.buttons["manage-session-access"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Ask to connect"].exists)
    }

    func testGuestRequestOnAddressedRowClearsFromInboxAfterDecline() throws {
        let app = try mixedInvitations(accepted: true, guestRequest: true)
        defer { app.terminate() }
        let guests = [app.buttons["group-guest-0"], app.buttons["group-guest-1"]]
        let original = guests.map(\.label)
        XCTAssertTrue(original.allSatisfy { $0.contains("Accepted") })
        XCTAssertFalse(app.buttons["ask-guest-1"].exists)
        let decline = app.buttons["Decline"]
        // XCTest can report the button as hittable behind the fixed Private links footer.
        let footer = app.staticTexts["Share each private link separately."]
        XCTAssertTrue(footer.waitForExistence(timeout: 5))
        for _ in 0..<4 {
            if decline.isHittable && decline.frame.maxY < footer.frame.minY { break }
            app.swipeUp()
        }
        XCTAssertTrue(decline.isHittable)
        XCTAssertLessThan(decline.frame.maxY, footer.frame.minY)
        XCTAssertEqual(app.buttons.matching(identifier: "Approve").count, 1)
        XCTAssertTrue(app.staticTexts["From Iris Reed"].exists)
        XCTAssertTrue(app.staticTexts["Player 3 · Score 54 · Loss"].exists)
        captureRequest("addressed")
        decline.tap()
        XCTAssertTrue(decline.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["ask-guest-1"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["ask-guest-0"].exists)
        XCTAssertEqual(guests.map(\.label), original)
        app.navigationBars["Invite to session"].buttons.firstMatch.tap()
        let inbox = app.tabBars.buttons["Inbox"]
        inbox.tap()
        XCTAssertTrue(inbox.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertEqual(inbox.value as? String ?? "", "")
        XCTAssertFalse(app.staticTexts["From Iris Reed"].exists)
        XCTAssertFalse(app.buttons["Approve"].exists)
        XCTAssertFalse(app.buttons["Decline"].exists)
    }

    func testAcceptedMixedPlayersCanRequestConnectionIndividually() throws {
        let app = try mixedInvitations(accepted: true)
        defer { app.terminate() }
        XCTAssertFalse(app.buttons["ask-guest-0"].exists)
        let ask = app.buttons["ask-guest-1"]
        XCTAssertTrue(ask.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let first = app.buttons["group-guest-0"]
        let second = app.buttons["group-guest-1"]
        let original = [first.label, second.label]
        XCTAssertTrue(original.allSatisfy { $0.contains("Accepted") })
        draftAdditionalViewer(in: app)
        capture("issue-219-manage")
        ask.tap()
        app.alerts["Ask to connect?"].buttons["Ask to connect"].tap()
        XCTAssertTrue(app.staticTexts["Connection requested"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["group-guest-0"].exists)
        XCTAssertTrue(app.buttons["group-guest-1"].exists)

        app.buttons["group-invitations"].tap()
        let create = app.buttons["create-invitations"]
        XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(create.label, "Create 1 invitation")
        create.tap()
        let links = app.navigationBars["Private links"]
        XCTAssertTrue(links.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Copy link for reed@example.org"].exists)
        links.buttons["Done"].tap()
        let viewer = app.buttons["group-guest-2"]
        XCTAssertTrue(viewer.waitForExistence(timeout: 5))
        XCTAssertTrue(viewer.label.contains("View only"))
        XCTAssertFalse(viewer.label.contains("Accepted"))
        XCTAssertEqual([first.label, second.label], original)
        XCTAssertTrue(app.staticTexts["Connection requested"].exists)
        XCTAssertFalse(ask.exists)
    }

    func testPlayerFirstInvitationsAndCorrection() throws {
        let journal = groupJournal()
        let game = try XCTUnwrap(journal.sessions.first)
        let app = try launch(journalWith: [game], roster: journal.players,
                             environment: ["TABLETOP_LEDGER_TEST_GROUP": "1"])
        defer { app.terminate() }

        func tap(_ button: XCUIElement, line: UInt = #line) {
            XCTAssertTrue(button.isHittable || button.wait(for: \.isHittable, toEqual: true, timeout: 8), line: line)
            button.tap()
        }
        openSavedSession(game, in: app)
        let invite = app.buttons["invite-to-session"]
        XCTAssertTrue(app.revealBySwipingUp(invite, maxSwipes: 3))
        tap(invite)
        let next = app.buttons["group-invitations"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["refresh-invitation-statuses"].exists)
        XCTAssertFalse(next.isEnabled)
        for (index, address) in ["elm@example.com", "oak@example.com"].enumerated() {
            let player = app.buttons["invite-player-\(index + 1)"]
            XCTAssertTrue(app.revealBySwipingUp(player, maxSwipes: 2))
            tap(player)
            let field = app.textFields["invite-email-\(index + 1)"]
            tap(field)
            field.typeText(address + "\n")
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            XCTAssertFalse(player.label.contains("Accepted") || player.label.contains("Pending"))
        }
        let viewer = app.buttons["add-group-guest"]
        XCTAssertTrue(app.revealBySwipingUp(viewer, maxSwipes: 3))
        tap(viewer)
        let field = app.textFields["group-email"]
        tap(field)
        field.typeText("ivy@example.com")
        tap(app.buttons["save-group-guest"])
        XCTAssertTrue(app.buttons["draft-viewer-0"].waitForExistence(timeout: 5))
        let viewerLabel = app.buttons["draft-viewer-0"].label
        XCTAssertTrue(viewerLabel.contains("View only"))
        XCTAssertFalse(viewerLabel.contains("Accepted") || viewerLabel.contains("Pending"))
        tap(next)
        XCTAssertTrue(app.navigationBars["Review invitations"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Player 2 · Score 87"].exists)
        XCTAssertTrue(app.staticTexts["Player 3 · Score 72"].exists)
        tap(app.buttons["create-invitations"])
        let delivery = app.navigationBars["Private links"]
        XCTAssertTrue(delivery.waitForExistence(timeout: 5))
        tap(delivery.buttons["Done"])
        for _ in 0..<3 where !app.buttons["group-guest-0"].isHittable { app.swipeDown() }
        let first = app.buttons["group-guest-0"]
        let second = app.buttons["group-guest-1"]
        let done = app.buttons["save-player-suggestion"]
        // The first two suggestions were already saved when the links were
        // created. Assert that directly before making a meaningful correction.
        XCTAssertTrue(second.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(first.label.contains("2. Robin · Score 87"))
        XCTAssertTrue(second.label.contains("3. Robin · Score 72"))
        XCTAssertFalse(second.label.contains("Accepted") || second.label.contains("Pending"))
        capture("issue-193-recipients")
        tap(second)
        let reserved = app.buttons["group-player-1"]
        XCTAssertTrue(reserved.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["group-player-0"].exists)
        XCTAssertFalse(reserved.isEnabled)
        XCTAssertTrue(reserved.label.contains("Reserved for elm@example.com"))
        capture("issue-193-picker")
        tap(app.buttons["group-player-3"])
        tap(done)
        let change = app.buttons["confirm-player-change"]
        XCTAssertTrue(change.wait(for: \.isHittable, toEqual: true, timeout: 5))
        capture("issue-193-correction")
        tap(change)
        XCTAssertTrue(second.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(second.label.contains("4. Ash · No score"))
        XCTAssertTrue(first.label.contains("2. Robin · Score 87"))
        tap(second)
        tap(app.buttons["group-view-only"])
        tap(done)
        tap(change)
        XCTAssertTrue(second.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(second.label.contains("View only"))
        tap(first)
        let remove = app.buttons["remove-group-guest"]
        XCTAssertTrue(app.revealBySwipingUp(remove, maxSwipes: 2))
        tap(remove)
        tap(app.alerts["Remove access?"].buttons["Remove"])
        XCTAssertTrue(app.buttons["group-guest-2"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(first.label.contains("oak@example.com"))
        tap(app.navigationBars["Invite to session"].buttons.firstMatch)
        let manage = app.buttons["invite-to-session"]
        XCTAssertTrue(app.revealBySwipingUp(manage, maxSwipes: 3))
        tap(manage)
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(first.label.contains("oak@example.com"))
    }

    func testOwnerSelectsInvitedPlayer() throws {
        let session = makeSession(game: "Mosslight Routes", scores: ["65", "38", "71"], winners: [2])
        let app = try launch(journalWith: [session],
                             environment: ["TABLETOP_LEDGER_TEST_GROUP": "1",
                                           "TABLETOP_LEDGER_TEST_CONTACTS_ACCESS": "limited"])
        defer { app.terminate() }
        openSavedSession(session, in: app)
        let invite = app.buttons["invite-to-session"]
        XCTAssertTrue(app.revealBySwipingUp(invite, maxSwipes: 3))
        invite.tap()
        let player = app.buttons["invite-player-2"]
        XCTAssertTrue(player.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(player.label.contains(players[2].name))
        XCTAssertFalse(player.isSelected)
        player.tap()
        XCTAssertTrue(app.buttons["invite-suggest-2"].isSelected)
        XCTAssertFalse(app.buttons["group-invitations"].isEnabled)
        app.buttons["invite-viewer-2"].tap()
        XCTAssertTrue(app.buttons["invite-viewer-2"].isSelected)
        let field = app.textFields["invite-email-2"]
        field.tap()
        let address = "sorrel@example.org"
        field.typeText(address + "\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, address)
        app.buttons["group-invitations"].tap()
        let review = app.navigationBars["Review invitations"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[address].exists)
        XCTAssertTrue(app.staticTexts["View only"].exists)
        XCTAssertFalse(app.staticTexts["“Did you play as Sorrel Lane?”"].exists)
        review.buttons.firstMatch.tap()
        app.buttons["invite-suggest-2"].tap()
        app.buttons["group-invitations"].tap()
        XCTAssertTrue(app.staticTexts["“Did you play as Sorrel Lane?”"].waitForExistence(timeout: 5))
        app.buttons["create-invitations"].tap()
        XCTAssertTrue(app.navigationBars["Private links"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Copy link for'")).count, 1)
        XCTAssertTrue(app.buttons["Copy link for \(address)"].exists)
        capture("suggest-player")
    }

    func testLinkPlayersInlineFromSharedRecap() throws {
        let me = Player(name: "Finch", isMe: true)
        let first = Player(name: "Marin Lee")
        let second = Player(name: "Marin Lee")
        let roster = [me, first, second, Player(name: "Jules")]
        func played(_ daysAgo: Int, _ game: String, _ player: Player) -> GameSession {
            GameSession(game: game, date: Calendar.current.date(byAdding: .day, value: -daysAgo, to: .now)!,
                        entries: [Entry(playerID: me.id), Entry(playerID: player.id, isWinner: true)])
        }
        let journal = JournalData(players: roster, sessions: [
            played(4, "Mosslight Routes", first), played(8, "Cedar Way", second),
            played(12, "Moon Meadow", second), played(20, "Cedar Way", second)
        ])
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment = [
            "TABLETOP_LEDGER_TEST_JOURNAL": try JSONEncoder().encode(journal).base64EncodedString(),
            "TABLETOP_LEDGER_TEST_JOURNAL_ID": UUID().uuidString,
            "TABLETOP_LEDGER_TEST_INVITATION": "1", "TABLETOP_LEDGER_TEST_PROPOSAL": "1",
            "TABLETOP_LEDGER_TEST_PLAYER_LINKS": "1"
        ]
        app.launch()
        defer { app.terminate() }
        func tap(_ button: XCUIElement, line: UInt = #line) {
            XCTAssertTrue(button.isHittable || button.wait(for: \.isHittable, toEqual: true, timeout: 10), line: line)
            XCTAssertTrue(button.isEnabled, line: line)
            button.tap()
        }
        func assertValue(_ element: XCUIElement, _ expected: String, line: UInt = #line) {
            XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 5), line: line)
            XCTAssertEqual(element.value as? String, expected, line: line)
        }
        func captureState(_ name: String) {
            captureEvidence("link-\(name)", screenshot: XCUIScreen.main.screenshot())
        }

        tap(app.alerts["Session invitation"].buttons["Accept invitation"])
        let top = app.buttons["shared-link-0"]
        let bottom = app.buttons["shared-link-2"]
        let confirm = app.buttons["confirm-player-link"]
        let create = app.buttons["create-linked-player"]
        let saved = app.buttons["saved-link-\(second.id.uuidString)"]
        XCTAssertTrue(top.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["shared-link-1"].exists)
        XCTAssertEqual(top.value as? String, "Unlinked")
        tap(top)
        XCTAssertFalse(confirm.isEnabled)
        let search = app.textFields["search-linked-players"]
        tap(search)
        search.typeText("Marin\n")
        let savedRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'saved-link-'"))
        XCTAssertEqual(savedRows.count, 2)
        XCTAssertFalse(confirm.isEnabled)
        tap(saved)
        tap(confirm)
        assertValue(top, "Marin Lee (2)")
        let count = app.buttons["count-shared-session"]
        XCTAssertTrue(app.revealBySwipingUp(count, maxSwipes: 2))
        count.tap()
        XCTAssertTrue(app.buttons["stop-counting"].waitForExistence(timeout: 5))
        if !top.isHittable { app.swipeDown() }
        captureState("recap")
        tap(bottom)
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertFalse(saved.isEnabled)
        captureState("saved")
        tap(create)
        let field = app.textFields["new-linked-player-name"]
        tap(field)
        field.typeText(" Vale\n")
        assertValue(field, "Marin Vale")
        let chooseSaved = app.buttons["choose-saved-player"]
        XCTAssertTrue(chooseSaved.isHittable)
        captureState("new")
        tap(chooseSaved)
        XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 5))
        tap(app.buttons["cancel-player-link"])
        XCTAssertTrue(bottom.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(bottom.value as? String, "Unlinked")
        tap(bottom)
        XCTAssertEqual(savedRows.count, 3, "Cancel must not create a saved player")
        tap(create)
        tap(field)
        field.typeText(" Vale\n")
        tap(confirm)
        assertValue(bottom, "Marin Vale")
        XCTAssertEqual(app.buttons["shared-link-3"].value as? String, "Unlinked")
        tap(app.navigationBars["Shared session"].buttons["Back"])
        tap(app.tabBars.buttons["Me"])
        let highlight = app.descendants(matching: .any).matching(identifier: "profile-most-played-with").firstMatch
        XCTAssertTrue(highlight.waitForExistence(timeout: 5))
        XCTAssertTrue(highlight.label.contains("Marin Lee (2)"))
        XCTAssertTrue(highlight.label.contains("4 sessions"))
        XCTAssertTrue(highlight.label.contains("3 logged · 1 shared"))
        captureState("profile")

        tap(app.tabBars.buttons["History"])
        tap(app.buttons["history-shared-session"])
        tap(top)
        tap(app.buttons["saved-link-\(first.id.uuidString)"])
        tap(confirm)
        assertValue(top, "Marin Lee (1)")
        tap(top)
        captureState("edit")
        let remove = app.buttons["unlink-player"]
        XCTAssertTrue(app.revealBySwipingUp(remove, maxSwipes: 2))
        remove.tap()
        tap(confirm)
        assertValue(top, "Unlinked")
        tap(app.navigationBars["Shared session"].buttons["Back"])
        tap(app.tabBars.buttons["Players"])
        XCTAssertTrue(app.staticTexts["Marin Vale"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["0 logged · 1 shared"].exists)
    }

    func testSharedPlayUpdatesProfileUntilRemoved() throws {
        let app = try launch(journalWith: [], invitation: true, proposePlayer: true)
        defer { app.terminate() }
        let accept = app.alerts["Session invitation"].buttons["Accept invitation"]
        XCTAssertTrue(accept.wait(for: \.isHittable, toEqual: true, timeout: 15))
        accept.tap()
        let count = app.buttons["count-shared-session"]
        XCTAssertTrue(count.wait(for: \.isHittable, toEqual: true, timeout: 8))
        count.tap()
        XCTAssertTrue(app.buttons["stop-counting"].waitForExistence(timeout: 5))

        let detail = app.navigationBars["Shared session"]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        detail.buttons["Back"].tap()
        let me = app.tabBars.buttons["Me"]
        XCTAssertTrue(me.wait(for: \.isHittable, toEqual: true, timeout: 8))
        me.tap()
        let played = app.buttons["profile.games-played"]
        XCTAssertTrue(played.waitForExistence(timeout: 8))
        XCTAssertEqual(played.value as? String, "1")
        XCTAssertEqual(app.buttons["Played with"].value as? String, "0")
        let weekly = app.descendants(matching: .any).matching(identifier: "profile-weekly-activity").firstMatch
        let game = app.descendants(matching: .any).matching(identifier: "profile-most-played-game").firstMatch
        XCTAssertTrue((weekly.value as? String)?.hasPrefix("1 session over 12 weeks") == true)
        XCTAssertTrue(game.label.contains("Lantern Grove"))
        capture("confirmed-profile")

        app.tabBars.buttons["History"].tap()
        let recent = app.buttons["history-shared-session"]
        XCTAssertTrue(recent.wait(for: \.isHittable, toEqual: true, timeout: 8))
        recent.tap()
        let menu = detail.buttons["shared-session-actions"]
        XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 8))
        menu.tap()
        app.buttons["Remove from my view"].tap()
        app.alerts["Remove shared session?"].buttons["Remove"].tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 8))

        XCTAssertTrue(me.wait(for: \.isHittable, toEqual: true, timeout: 8))
        me.tap()
        XCTAssertTrue(played.waitForExistence(timeout: 8))
        XCTAssertEqual(played.value as? String, "0")
        XCTAssertTrue((weekly.value as? String)?.hasPrefix("0 sessions over 12 weeks") == true)
        XCTAssertTrue(game.label.contains("No games played yet"))
    }

    func testSharedStatsActionsAtAccessibilityTextSize() throws {
        let app = try launch(journalWith: [], invitation: true, proposePlayer: true,
                             textSize: .accessibilityExtraExtraExtraLarge)
        defer { app.terminate() }
        let accept = app.alerts["Session invitation"].buttons["Accept invitation"]
        XCTAssertTrue(accept.wait(for: \.isHittable, toEqual: true, timeout: 15))
        accept.tap()
        let count = app.buttons["count-shared-session"]
        XCTAssertTrue(count.waitForExistence(timeout: 8))
        XCTAssertTrue(app.revealBySwipingUp(count, maxSwipes: 4))
        count.tap()

        func tapAction(_ identifier: String, label: String) {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            XCTAssertTrue(app.revealBySwipingUp(button, maxSwipes: 4))
            XCTAssertEqual(button.label, label)
            XCTAssertGreaterThan(button.frame.height, 50, "The button should grow with the text")
            XCTAssertLessThanOrEqual(button.frame.width, app.frame.width)
            capture(identifier)
            button.tap()
        }

        tapAction("stop-counting", label: "Stop counting in my stats")
        tapAction("review-player", label: "Review suggested player")
        let decline = app.buttons["decline-participation"]
        XCTAssertTrue(app.revealBySwipingUp(decline, maxSwipes: 4))
        decline.tap()
        XCTAssertTrue(app.buttons["review-player"].waitForExistence(timeout: 5))
    }

    func testParticipationRequiresConfirmationAndDuplicateReview() throws {
        let logged = makeSession(game: "Lantern Grove", scores: ["51", "43"], winners: [0], daysEarlier: 1)
        let app = try launch(journalWith: [logged], invitation: true, proposePlayer: true)
        defer { app.terminate() }
        let accept = app.alerts["Session invitation"].buttons["Accept invitation"]
        XCTAssertTrue(accept.wait(for: \.isHittable, toEqual: true, timeout: 15))
        accept.tap()
        let detail = app.navigationBars["Shared session"]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Did you play as Finch Moss?"].exists)
        let suggested = app.descendants(matching: .any).matching(identifier: "shared-score-row-1").firstMatch
        XCTAssertTrue(suggested.label.contains("Suggested for you"))
        XCTAssertFalse(app.staticTexts["You"].exists)
        let decline = app.buttons["decline-participation"]
        XCTAssertTrue(app.revealBySwipingUp(decline, maxSwipes: 2))
        capture("confirm-player")
        decline.tap()
        let review = app.buttons["review-player"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        detail.buttons["Back"].tap()
        let recent = app.buttons["history-shared-session"]
        XCTAssertTrue(recent.waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["Games played"].value as? String, "1")
        recent.tap()
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(review.frame.height, 44)
        review.tap()
        let count = app.buttons["count-shared-session"]
        XCTAssertTrue(app.revealBySwipingUp(count, maxSwipes: 2))
        count.tap()
        let warning = app.alerts["Already logged this game?"]
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        capture("review-duplicate")
        warning.buttons["Count both"].tap()
        let stop = app.buttons["stop-counting"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(stop.frame.height, 44)
        XCTAssertTrue(app.staticTexts["You"].waitForExistence(timeout: 5))
        XCTAssertFalse(suggested.label.contains("Suggested for you"))
        capture("counted-play")
        detail.buttons["Back"].tap()
        let games = app.buttons["Games played"]
        XCTAssertTrue(games.waitForExistence(timeout: 8))
        XCTAssertEqual(games.value as? String, "2")
        XCTAssertEqual(app.buttons["Played with"].value as? String, "1")
        games.tap()
        let group = app.buttons["game.lantern grove"]
        XCTAssertTrue(group.waitForExistence(timeout: 8))
        XCTAssertEqual(group.value as? String, "2 sessions, 50% win rate")
        group.tap()
        let shared = app.buttons.matching(NSPredicate(format: "identifier == 'game-session' AND value CONTAINS 'Shared'")).firstMatch
        XCTAssertTrue(shared.waitForExistence(timeout: 8))
        capture("game-results")
        shared.tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        stop.tap()
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["shared-game"].label, logged.game)
        detail.buttons["BackButton"].tap()
        XCTAssertTrue(app.staticTexts["1 session, 100% win rate"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["game-session"].exists)
    }

    private func capture(_ name: String) {
        captureEvidence(name, screenshot: XCUIScreen.main.screenshot())
    }

    private func dismissShareSheet(_ shareSheet: XCUIElement, in app: XCUIApplication,
                                   file: StaticString = #filePath, line: UInt = #line) {
        // The remote activity UI loads asynchronously. On newer iOS builds its
        // native Close button has a distinct accessibility identifier.
        let close = shareSheet.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "header.closeButton", "Close"
        )).firstMatch
        let dismissRegion = app.otherElements["PopoverDismissRegion"].firstMatch
        // Popovers don't have a Close button. Don't spend the Close timeout
        // when the system has already made their dismissal overlay available.
        if close.isHittable || (!dismissRegion.exists && close.wait(for: \.isHittable, toEqual: true, timeout: 5)) {
            close.tap()
            if shareSheet.waitForNonExistence(timeout: 4) { return }
        }

        // The system can present the share UI as a popover with no Close
        // button. Tap its dismissal overlay above the live popover frame.
        // Retry the gesture once if it arrives during the presentation animation.
        for fraction in [0.70, 0.40] {
            guard shareSheet.exists, dismissRegion.exists else { break }
            // The iPad dismissal region can extend a full screen off each edge.
            let overlay = dismissRegion.frame.intersection(app.frame)
            let sheet = shareSheet.frame
            let gap = sheet.minY - overlay.minY
            guard overlay.height > 0, sheet.height > 0, gap > 44 else { break }
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: overlay.midX - app.frame.minX,
                                     dy: overlay.minY - app.frame.minY + gap * fraction)).tap()
            if shareSheet.waitForNonExistence(timeout: 4) { return }
        }

        // A bottom sheet may handle an interactive downward dismissal instead.
        if shareSheet.exists, shareSheet.isHittable {
            let start = shareSheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06))
            let end = shareSheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(shareSheet.waitForNonExistence(timeout: 8),
                      "Expected the native iOS share sheet to dismiss", file: file, line: line)
    }

    private func makeSession(game: String, scores: [String], winners: Set<Int> = [], photo: Data? = nil,
                             daysEarlier: Int = 0) -> GameSession {
        let entries = zip(players, scores).enumerated().map { index, pair in
            Entry(playerID: pair.0.id, score: pair.1, isWinner: winners.contains(index))
        }
        let date = Date(timeIntervalSince1970: 1_700_000_000 - TimeInterval(daysEarlier * 86_400))
        return GameSession(game: game, date: date, entries: entries,
                           rating: 4, notes: "Synthetic private rematch notes",
                           photos: photo.map { [SessionPhoto(data: $0)] } ?? [])
    }

    private func launch(journalWith sessions: [GameSession], analytics: String? = nil,
                        persistJournal: Bool = false,
                        invitation: Bool = false, proposePlayer: Bool = false, gallery: String? = nil,
                        roster: [Player]? = nil, groupInvitation: JournalData? = nil,
                        textSize: UIContentSizeCategory? = nil,
                        environment: [String: String] = [:]) throws -> XCUIApplication {
        let app = XCUIApplication()
        let fixture = try JSONEncoder().encode(JournalData(players: roster ?? players, sessions: sessions))
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize.rawValue] }
        app.launchEnvironment = [
            "TABLETOP_LEDGER_TEST_JOURNAL": persistJournal ? "temporary" : fixture.base64EncodedString(),
            "TABLETOP_LEDGER_TEST_JOURNAL_ID": UUID().uuidString
        ]
        if persistJournal {
            // Seed once so relaunch reads the sessions written by the editor.
            app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_JSON"] = String(decoding: fixture, as: UTF8.self)
        }
        app.launchEnvironment["TABLETOP_LEDGER_TEST_ANALYTICS"] = analytics
        app.launchEnvironment.merge(environment) { current, _ in current }
        if let groupInvitation {
            app.launchEnvironment["TABLETOP_LEDGER_TEST_INVITED_GROUP"] = try JSONEncoder().encode(groupInvitation).base64EncodedString()
        }
        if let gallery {
            app.launchEnvironment["TABLETOP_LEDGER_TEST_GALLERY"] = gallery
            app.launchEnvironment["TABLETOP_LEDGER_TEST_PHOTOS"] = "1"
        }
        if invitation {
            app.launchEnvironment["TABLETOP_LEDGER_TEST_INVITATION"] = "1"
            if proposePlayer { app.launchEnvironment["TABLETOP_LEDGER_TEST_PROPOSAL"] = "1" }
            if !sessions.isEmpty { app.launchEnvironment["TABLETOP_LEDGER_TEST_HISTORY_DATE"] = "1700000000" }
        }
        app.launch()
        return app
    }

    private func openSavedSession(_ session: GameSession, in app: XCUIApplication) {
        let saved = historyRow(for: session, in: app)
        XCTAssertTrue(saved.becomesHittable(within: 15), "Expected the saved session in History")
        saved.tap()
    }

    private func historyRow(for session: GameSession, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "history-session-\(session.id.uuidString)").firstMatch
    }

    private func openSessionFromAllSessions(_ session: GameSession, in app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["All Sessions"].appears(within: 8))
        let saved = app.descendants(matching: .any)
            .matching(identifier: "all-sessions-session-\(session.id.uuidString)").firstMatch
        XCTAssertTrue(saved.becomesHittable(within: 8))
        saved.tap()
    }

    private func openEditor(in app: XCUIApplication) {
        tapSessionAction("Edit", in: app)
        XCTAssertTrue(app.navigationBars["Edit session"].waitForExistence(timeout: 8))
    }

    private func editWinnerAndAssertReturnToHistory(_ session: GameSession, isWinner: Bool, sessionCount: Int = 1,
                                                    in app: XCUIApplication) {
        openEditor(in: app)
        app.buttons["Winner for \(players[0].name)"].tap()
        app.tapSaveSession()

        XCTAssertTrue(app.tabBars.buttons["History"].wait(for: \.isSelected, toEqual: true, timeout: 8))
        assertSessionDetail(session.game, in: app)
        let result = isWinner ? "Winner" : "No winner recorded"
        XCTAssertTrue(app.staticTexts[result].waitForExistence(timeout: 8))
        assertBackReturnsToHistory(sessionCount: sessionCount, in: app)
    }

    private func assertSessionDetail(_ game: String, in app: XCUIApplication) {
        let detail = app.navigationBars.matching(identifier: game)
            .containing(.button, identifier: "session-actions").firstMatch
        XCTAssertTrue(detail.staticTexts[game].waitForExistence(timeout: 8),
                      "Expected the \(game) detail with session actions")
    }

    private func assertBackReturnsToHistory(sessionCount: Int, in app: XCUIApplication) {
        app.returnToHistoryFromSession()
        let seeAll = sessionCount == 1 ? "See all 1 session" : "See all \(sessionCount) sessions"
        XCTAssertTrue(app.buttons[seeAll].exists)
    }

    private func openPreview(in app: XCUIApplication) {
        tapSessionAction("Share recap", in: app)
        XCTAssertTrue(app.images["recap-preview-image"].appears(within: 12), "Expected the rendered recap preview")
        let share = app.buttons["share-recap-image"]
        XCTAssertTrue(share.becomesHittable(within: 12), "Expected Share image in the recap preview")
    }

    private func tapSessionAction(_ title: String, in app: XCUIApplication) {
        app.openSessionActionsMenu()
        let action = app.buttons[title]
        XCTAssertTrue(action.becomesHittable(within: 8), "Expected \(title) in session actions")
        action.tap()
    }

    private func boardPhoto(variant: Int = 0) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 400, height: 200), format: format).jpegData(withCompressionQuality: 0.78) { context in
            UIColor(red: 0.40, green: 0.26, blue: 0.16, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))

            let graphics = context.cgContext
            graphics.translateBy(x: 200, y: 100)
            graphics.rotate(by: [-CGFloat.pi / 22, CGFloat.pi / 9, -CGFloat.pi / 7][variant])
            UIColor(red: 0.96, green: 0.88, blue: 0.67, alpha: 1).setFill()
            context.fill(CGRect(x: -162, y: -84, width: 324, height: 168))

            let colors = [
                UIColor(red: 0.42, green: 0.57, blue: 0.38, alpha: 1),
                UIColor(red: 0.84, green: 0.67, blue: 0.33, alpha: 1),
                UIColor(red: 0.35, green: 0.57, blue: 0.54, alpha: 1)
            ]
            for row in 0..<3 {
                for column in 0..<6 {
                    colors[(column + 2 * row + variant) % colors.count].setFill()
                    let tile = CGRect(x: -149 + column * 50, y: -74 + row * 50, width: 46, height: 46)
                    UIBezierPath(roundedRect: tile, cornerRadius: 9).fill()
                }
            }
            graphics.rotate(by: CGFloat(variant) * .pi / 2)
            for (rect, color) in [(CGRect(x: -88, y: -61, width: 25, height: 25), UIColor.systemOrange),
                                  (CGRect(x: 62, y: -11, width: 25, height: 25), UIColor.systemBlue),
                                  (CGRect(x: -38, y: 39, width: 25, height: 25), UIColor.systemRed)] {
                UIColor.black.withAlphaComponent(0.22).setFill()
                UIBezierPath(ovalIn: rect.offsetBy(dx: 2, dy: 4)).fill()
                color.setFill()
                UIBezierPath(ovalIn: rect).fill()
            }
        }
    }
}

@MainActor
private extension XCUIElement {
    func revealBySwipingUp(_ element: XCUIElement, maxSwipes: Int) -> Bool {
        for _ in 0..<maxSwipes {
            if element.isHittable { return true }
            swipeUp()
        }
        return element.isHittable
    }
}

@MainActor
extension XCUIApplication {
    func openSharingSettings() {
        let settings = buttons["profile-settings"]
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(buttons["profile-sharing-connections"].exists)
        settings.tap()
        let link = buttons["sharing-connections"]
        XCTAssertTrue(link.waitForExistence(timeout: 8))
        if !link.isHittable { swipeUp() }
        XCTAssertEqual(link.value as? String ?? "", "", "Only Inbox should badge an incoming request")
        link.tap()
        XCTAssertTrue(navigationBars["Sharing connections"].waitForExistence(timeout: 8))
    }


    func openSessionActionsMenu(file: StaticString = #filePath, line: UInt = #line) {
        let bar = navigationBars.containing(.button, identifier: "session-actions").firstMatch
        let button = bar.buttons["session-actions"].firstMatch
        guard button.waitForExistence(timeout: 12) else {
            XCTFail("Expected the session actions menu", file: file, line: line)
            return
        }
        if button.isHittable {
            button.tap()
            return
        }

        // iOS 18 nests this SwiftUI toolbar menu in another accessibility
        // element, so XCTest can see its button but reports it as unhittable.
        // Tap the identified button's on-screen center; callers still verify
        // that the expected menu item appears and exercise the real action.
        let frame = button.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard !frame.isEmpty, bar.frame.contains(center), self.frame.contains(center) else {
            XCTFail("Session actions menu is outside the visible navigation bar", file: file, line: line)
            return
        }
        coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: center.x - self.frame.minX, dy: center.y - self.frame.minY)).tap()
    }

    func tapSaveSession() {
        let editor = scrollViews["session-editor-scroll"]
        XCTAssertTrue(editor.wait(for: \.isHittable, toEqual: true, timeout: 8))
        let save = editor.buttons["Save session"]
        XCTAssertTrue(editor.revealBySwipingUp(save, maxSwipes: 4),
                      "Expected Save session to be reachable by scrolling the editor")
        save.tap()
    }

    func returnToHistoryFromSession() {
        let detail = navigationBars.containing(.button, identifier: "session-actions").firstMatch
        let back = detail.buttons
            .matching(NSPredicate(format: "identifier != %@", "session-actions")).firstMatch
        XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 8))
        back.tap()
        XCTAssertTrue(buttons["Log game"].wait(for: \.isHittable, toEqual: true, timeout: 8))
    }
}
