import Foundation

/// Uses only synthetic records in a unique directory below the supplied test root.
@main
struct StoreTests {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw Failure(description: message) }
    }

    static func expectFailure(_ operation: () throws -> Void) throws {
        do { try operation() }
        catch { return }
        throw Failure(description: "Expected operation to throw")
    }

    @MainActor
    static func engagementSignals(_ root: URL) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: -7 * 3600)!
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 1, day: 2))!
        for (seconds, expected) in [(-86401, GameRecency.older), (-1, .yesterday), (0, .today),
                                    (86399, .today), (86400, .future)] {
            try check(GameRecency(date: midnight.addingTimeInterval(Double(seconds)), now: midnight,
                                  calendar: calendar) == expected, "Local midnight boundaries")
        }
        for entry in DetailEntry.allCases {
            var detail = DetailUsage()
            let event = detail.appear(entry)?.sdkCapture
            try check(event?.name == "session_opened" && detail.appear(entry) == nil, "One open per presentation")
            let clean = ProductEvent.sanitized("session_opened", event!.properties, channel: .unknown)
            try check(clean?["entry_point"] as? String == entry.rawValue, "Preserve bounded route")
        }
        for automatic in [DetailEntry.unknown, .afterSave] {
            var detail = DetailUsage()
            try check(detail.appear(automatic) == .sessionOpened(automatic), "Automatic detail presentation")
            try check(detail.appear(.history) == .sessionOpened(.history), "History tap on the selected detail")
            try check(detail.appear(.history) == nil, "No duplicate on redraw or sheet dismissal")
        }
        let dirty = ["entry_point": "Synthetic game", "game_date_recency": "2026", "has_photo": "secret",
                     "first_save_context": "private", "session_id": "private", "distribution_channel": "app_store"]
        for name in ["session_opened", "session_created", "Application Installed", "Application Opened",
                     "Application Updated", "Application Backgrounded", "first_session_share", "private_invite_share_completed"] {
            let clean = ProductEvent.sanitized(name, dirty, channel: DistributionChannel(receiptName: "other"))
            try check(clean?.count == 2 && clean?["distribution_channel"] as? String == "unknown",
                      "Untrusted properties dropped for \(name)")
        }
        try check(DistributionChannel(receiptName: nil) == .unknown &&
                  DistributionChannel(receiptName: "sandboxReceipt") == .testFlight &&
                  DistributionChannel(receiptName: "receipt") == .appStore, "Recognized channels only")

        let suite = "SyntheticSignals-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let sink = BufferedAnalyticsSink()
        func reopen() -> AnalyticsConsent { AnalyticsConsent(defaults: UserDefaults(suiteName: suite)!) { sink } }
        let consent = reopen()
        consent.capture(.inviteAcceptance(.inbox, nil))
        consent.setSharing(true)
        consent.capture(.inviteAcceptance(.inbox, .offline))
        consent.capture(.inviteAcceptance(.inviteLink, nil))
        let analytics = ProductAnalytics(consent: reopen())
        let store = JournalStore(url: root.appendingPathComponent("signals.json"), analytics: analytics)
        var game = GameSession(game: "Synthetic", date: Date(timeIntervalSince1970: 0), photos: [SessionPhoto(data: Data([1]))])
        try store.save(game, players: [])
        func payload() -> [String: Any] {
            let mapped = sink.events.last!.sdkCapture
            return ProductEvent.sanitized(mapped.name, mapped.properties, channel: .testFlight) ?? [:]
        }
        let first = payload()
        try check(first["has_photo"] as? Bool == true && first["game_date_recency"] as? String == "older" &&
                  first["first_save_context"] as? String == "invite_accepted_before_first_save" &&
                  first["source"] as? String == "manual" && first["distribution_channel"] as? String == "testflight",
                  "Persisted photo and earlier explicit acceptance")
        game.photos = []
        try store.save(game, players: [])
        try check(payload()["has_photo"] as? Bool == true, "Editing does not issue another creation")
        analytics.capture(.inviteAcceptance(.inbox, nil))
        var next = game.playAgainDraft()
        next.photos = [SessionPhoto(data: Data([2]))]
        next.photos.removeAll()
        try store.save(next, players: [], creationSource: .playAgain)
        try check(payload()["first_save_context"] == nil && payload()["has_photo"] as? Bool == false &&
                  payload()["source"] as? String == "play_again", "No repeat attribution or removed photo")

        func finish(_ route: ShareCompletion.Route, _ id: UUID, completed: Bool = true, error: Error? = nil) {
            var action = ShareCompletion()
            let reopened = ProductAnalytics(consent: reopen())
            action.finish(route, sessionID: id, completed: completed, error: error, analytics: reopened)
            action.finish(route, sessionID: id, completed: true, error: nil, analytics: reopened)
        }
        let count = sink.events.count
        finish(.recap, game.id, completed: false)
        finish(.invitation, game.id, error: CocoaError(.fileWriteUnknown))
        try check(sink.events.count == count, "Cancelled and failed shares consume nothing")
        finish(.invitation, game.id)
        finish(.recap, game.id)
        finish(.invitation, game.id)
        finish(.recap, UUID())
        try check(Array(sink.events.dropFirst(count)) == [.inviteShareCompleted, .firstSessionShare,
                  .recapShareCompleted, .inviteShareCompleted, .recapShareCompleted], "Cross-route and legacy totals")
        analytics.consent?.setSharing(false)
        analytics.consent?.setSharing(true)
        finish(.recap, next.id)
        try check(sink.events.last == .recapShareCompleted, "Withdrawal clears eligibility")
        defaults.removePersistentDomain(forName: suite)
        let fresh = reopen()
        fresh.capture(.inviteAcceptance(.inbox, nil))
        try check(fresh.signals(for: game) == nil, "No pre-consent creation history")
        fresh.setSharing(true)
        fresh.capture(.inviteAcceptance(.inviteLink, .offline))
        try check(fresh.signals(for: game)?.first == .noneObserved, "Pre-consent and failed attempts are excluded")
        fresh.capture(.inviteAcceptance(.inbox, nil))
        try check(reopen().signals(for: next)?.first == nil, "Late acceptance cannot reclassify a saver")
        print("PASS: final engagement payloads, local days, presentation, consent and durable share sequence")
    }

    @MainActor
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else {
            throw Failure(description: "Supply a scratch directory inside this checkout")
        }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent("store-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try engagementSignals(root)
        let removalsURL = root.appendingPathComponent("shared-session-removals.json")
        var removals = SharedSessionRemovals(url: removalsURL)
        try removals.removeFromView("synthetic-viewer-a-share-1")
        var reopenedRemovals = SharedSessionRemovals(url: removalsURL)
        try check(reopenedRemovals.contains("synthetic-viewer-a-share-1"), "A viewer's removal survives reopening")
        try check(!reopenedRemovals.contains("synthetic-viewer-b-share-1"), "Another viewer's share remains visible")
        try check(!reopenedRemovals.contains("synthetic-viewer-a-share-2"), "A different share remains visible")
        try reopenedRemovals.restoreToView("synthetic-viewer-a-share-1")
        try check(!SharedSessionRemovals(url: removalsURL).contains("synthetic-viewer-a-share-1"),
                  "Explicitly accepting the invitation again restores the share")

        var events: [ProductEvent] = []
        var analyticsEnabled = true
        let analytics = ProductAnalytics { events.append($0) }.gated { analyticsEnabled }
        let manualCreation = ProductEvent.sessionCreated(source: .manual, scoreMode: .single,
                                                         gameName: .manual(.notSearched), catalogLinked: false)
        let url = root.appendingPathComponent("synthetic.json")
        let store = JournalStore(url: url, analytics: analytics)
        try check(store.error == nil && store.data.sessions.isEmpty, "New journal starts empty")
        try check(store.data.players.count == 1 && store.me.isMe, "New journal includes Me")
        try check(!FileManager.default.fileExists(atPath: url.path), "Opening does not create a journal")
        try check(events.isEmpty, "Opening a journal does not capture analytics")
        try check(store.name(UUID()) == "Unknown player", "Missing player lookup is safe")

        let me = store.me
        let friend = Player(name: "Synthetic Alex")
        let retainedCategory = ScoreCategory(name: "Synthetic retained category")
        var session = GameSession(
            game: "Synthetic game", date: Date(timeIntervalSince1970: 1_700_000_000),
            entries: [Entry(playerID: me.id, isWinner: true),
                      Entry(playerID: friend.id, score: "37", subtotals: [retainedCategory.id: "10"])],
            rating: 4, notes: "Synthetic notes", photos: [SessionPhoto(data: Data([0x01, 0x02, 0x03]))],
            scoreCategories: [retainedCategory]
        )
        let firstSave = try store.save(session, players: [me, friend, friend])
        try check(firstSave.id == session.id && firstSave.shouldOfferSync && !store.syncEnabled,
                  "The first local save offers sync without enabling it")
        try check(store.data.players == [me, friend], "Save deduplicates players by identity")
        try check(store.name(friend.id) == friend.name, "Saved player lookup")
        try check(store.data.sessions == [session], "Save appends a new session")
        try check(events == [manualCreation], "A manual save captures Single score even with retained breakdown data")
        let reopened = JournalStore(url: url)
        try check(reopened.error == nil, "Saved journal can be reopened")
        try check(reopened.data.hasOfferedSync == true, "The first-save offer survives reopening")
        try check(reopened.data.players == store.data.players, "Players survive reopening")
        try check(reopened.data.sessions == [session], "All session fields and photo survive reopening")

        session.game = "Synthetic edited game"
        session.entries[0].score = "81"
        session.entries[1].isWinner = true
        session.photos = []
        session.scoreFormat = .breakdown
        let edit = try store.save(session, players: [friend])
        try check(!edit.shouldOfferSync, "Editing the first session never prompts")
        try check(JournalStore(url: url).data.sessions == [session],
                  "An edit fills in a blank score and persists other changed fields on the original record")
        try check(events == [manualCreation], "Editing the scoring format does not capture a creation")
        let second = session.playAgainDraft()
        let replay = try store.save(second, players: [], creationSource: .playAgain)
        try check(!replay.shouldOfferSync, "A second session does not repeat the offer")
        try check(store.data.sessions == [session, second], "Edit replaces by identity and preserves order")
        try store.renameMe("Synthetic Me")
        try check(store.me.id == me.id && store.me.name == "Synthetic Me", "Rename preserves identity")
        try check(store.data.players[1] == friend, "Rename preserves other players")
        let renamed = JournalStore(url: url)
        try check(renamed.me.name == "Synthetic Me", "Rename persists to disk")
        try check(renamed.data.sessions == [session, second], "Rename preserves sessions on disk")

        let fallbackURL = root.appendingPathComponent("no-me.json")
        try JSONEncoder().encode(JournalData(players: [friend], sessions: [second]))
            .write(to: fallbackURL, options: .atomic)
        let fallback = JournalStore(url: fallbackURL)
        try check(fallback.me == friend, "Missing Me falls back to the first player")
        try fallback.renameMe("No matching player")
        try check(JournalStore(url: fallbackURL).data.players == [friend], "Rename without Me preserves players")

        for (index, invalid) in [Data("invalid JSON".utf8), Data("{\"players\":false}".utf8)].enumerated() {
            let corruptURL = root.appendingPathComponent("corrupt-\(index).json")
            try invalid.write(to: corruptURL)
            let corrupt = JournalStore(url: corruptURL, analytics: analytics)
            try check(corrupt.error != nil, "Invalid journal surfaces an error")
            try check(corrupt.data.sessions.isEmpty && corrupt.me.isMe, "Invalid journal has safe fallback data")
            let originalPlayers = corrupt.data.players
            try expectFailure { try corrupt.save(session, players: [friend]) }
            try expectFailure { try corrupt.renameMe("Must not persist") }
            try check(corrupt.data.players == originalPlayers && corrupt.data.sessions.isEmpty,
                      "Blocked writes preserve in-memory data")
            let remainingBytes = try Data(contentsOf: corruptURL)
            try check(remainingBytes == invalid, "Blocked writes preserve original bytes")
        }

        let missingParentURL = root.appendingPathComponent("missing/failed-write.json")
        let unwritable = JournalStore(url: missingParentURL, analytics: analytics)
        let originalPlayers = unwritable.data.players
        try expectFailure { try unwritable.save(session, players: [friend]) }
        try expectFailure { try unwritable.renameMe("Must not persist") }
        try check(unwritable.data.players == originalPlayers && unwritable.data.sessions.isEmpty,
                  "Disk write failures do not commit in-memory changes")
        try check(!FileManager.default.fileExists(atPath: missingParentURL.path), "Failed write creates no journal")
        try check(unwritable.data.hasOfferedSync == nil, "A failed write does not consume the offer")
        let expectedCreations: [ProductEvent] = [
            manualCreation,
            .sessionCreated(source: .playAgain, scoreMode: .single, gameName: .playAgain, catalogLinked: false)
        ]
        try check(events == expectedCreations,
                  "Only successful creations capture events, with their original source and Single score")

        let scoringURL = root.appendingPathComponent("scoring-analytics.json")
        let category = ScoreCategory(name: "Buildings")
        let scoring = JournalStore(url: scoringURL, analytics: analytics)
        let scored = GameSession(
            game: "Synthetic score formats",
            entries: [Entry(playerID: me.id, score: "19", isWinner: true, subtotals: [category.id: "-4"]),
                      Entry(playerID: friend.id, score: "34", subtotals: [category.id: "0"])],
            scoreFormat: .breakdown,
            scoreCategories: [category]
        )
        try scoring.save(scored, players: [me, friend])
        let breakdown = JournalStore(url: scoringURL)
        try check(breakdown.data.sessions == [scored], "Breakdown format and both sets of scores survive reopening")
        let expectedWithBreakdown = expectedCreations + [
            .sessionCreated(source: .manual, scoreMode: .breakdown, gameName: .manual(.notSearched), catalogLinked: false)
        ]
        try check(events == expectedWithBreakdown, "A new manual save captures Score breakdown when selected")

        try testFirstSaveSync(in: root)
        try testManualSessionAndDiscard(at: root.appendingPathComponent("manual.json"))
        try testGalleryEdits(at: root.appendingPathComponent("gallery.json"))
        try await testAnalyticsConsent(in: root)
        try await testFeatureAdoption(in: root)
        try testAdoptionMigration(in: root)
        try await testGameCatalog(in: root)
        try testScoringPersistence(at: root.appendingPathComponent("scoring.json"))

        analyticsEnabled = false
        let optedOutSessions = [GameSession(game: "Synthetic private single", scoreFormat: .single),
                               GameSession(game: "Synthetic private breakdown", scoreFormat: .breakdown)]
        for newSession in optedOutSessions {
            try store.save(newSession, players: [])
        }
        try check(JournalStore(url: url).data.sessions == [session, second] + optedOutSessions,
                  "Both scoring formats persist when analytics is off")
        try check(events == expectedWithBreakdown, "Opted-out saves emit no analytics in either scoring format")

        let replayURL = root.appendingPathComponent("replay.json")
        let replayStore = JournalStore(url: replayURL)
        var source = session
        source.entries = [Entry(playerID: friend.id, score: "42", isWinner: true)]
        let earlier = GameSession(game: "Synthetic earlier game", entries: [Entry(playerID: friend.id)])
        try replayStore.save(source, players: [friend])
        try replayStore.save(earlier, players: [])
        let originalSessions = replayStore.data.sessions
        let originalBytes = try Data(contentsOf: replayURL)
        let discarded = source.playAgainDraft()
        try check(replayStore.data.sessions == originalSessions, "Draft creation does not mutate the store")
        let unchangedBytes = try Data(contentsOf: replayURL)
        try check(unchangedBytes == originalBytes, "Discarding a draft does not save")
        var saved = source.playAgainDraft()
        try check(saved.id != discarded.id, "Each draft gets a new ID")
        saved.entries[0].score = "81"
        saved.notes = "New session notes"
        try replayStore.save(saved, players: replayStore.data.players)
        try check(replayStore.data.sessions == originalSessions + [saved], "Replay saves a new session")
        try check(JournalStore(url: replayURL).data.sessions == originalSessions + [saved],
                  "A reload keeps both the original and replay")

        let countStore = JournalStore(url: root.appendingPathComponent("count.json"))
        func countLabel() -> String {
            SessionHistoryCount.accessibilityLabel(for: countStore.data.sessions.count)
        }
        try check(countLabel() == "0 logged sessions", "Empty journal shows zero sessions")
        try countStore.save(source, players: [friend])
        try check(countLabel() == "1 logged session", "Singular session label")
        let secondPlay = source.playAgainDraft()
        try countStore.save(secondPlay, players: [])
        try check(countLabel() == "2 logged sessions", "Repeat sessions count independently")
        try check(PlayerStats.calculate(countStore.me.id, sessions: countStore.data.sessions).played == 0,
                  "Total session count includes sessions without Me")
        try countStore.deleteSession(secondPlay.id)
        try check(countLabel() == "1 logged session", "Removing a record restores the singular count")
        try countStore.deleteSession(source.id)
        try check(countLabel() == "0 logged sessions", "Removing the last record restores zero")
        print("PASS: Play Again saves separately; profile counts track all records")

        print("PASS: store initialization, lookup, append/edit, player deduplication, photo persistence/removal, rename, reopen, corrupt-file protection, failed-write rollback")
        print("PASS: analytics captures source and scoring format for opted-in new saves, excluding edits and failed saves")
        try await testPlayerLinkSync(in: root)
        print("PASS: private player link sync, repeated updates, unlink/relink, deleted players and atomic rollback")
        let cases: [(String, (URL) async throws -> Void)] = [
            ("migration and idempotent retry", SyncStorageScenarios.migrationAndRetry),
            ("deterministic conflicts and deletions", SyncStorageScenarios.conflictsAndDeletions),
            ("ordered gallery, older clients and offline edits", SyncStorageScenarios.gallerySync),
            ("cover selection, partial downloads and removal", SyncStorageScenarios.coverPhotoSync),
            ("photo limit conflict and recovery", SyncStorageScenarios.galleryCapacityConflict),
            ("sign-out, account switching, disconnection and in-flight cancellation", SyncStorageScenarios.accountIsolation)
        ]
        for (name, test) in cases {
            let directory = root.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await test(directory)
            print("PASS: sync \(name)")
        }
    }

    @MainActor
    private static func testPlayerLinkSync(in root: URL) async throws {
        let first = JournalStore(url: root.appending(path: "first-links.json"))
        let second = JournalStore(url: root.appending(path: "second-links.json"))
        let cloud = SyntheticJournalCloud()
        let sender = JournalSync(store: first, cloud: cloud)
        let receiver = JournalSync(store: second, cloud: cloud)
        let entries = [Entry(playerID: UUID()), Entry(playerID: UUID())]
        var recap = SharedSessionRecap(session: GameSession(game: "Private fixture", entries: entries),
                                       playerName: { _ in "Quinn" })
        func links(_ store: JournalStore) -> SharedPlayerLinks {
            SharedPlayerLinks(id: "recipient-share", recap: recap, journal: store.data)
        }
        try check(links(first).keys.isEmpty, "Legacy rows must never match by index")
        recap.rowIDs = ["one", "one"]
        try check(links(first).keys.isEmpty, "Duplicate tokens are ambiguous")
        recap.rowIDs = ["one", "two"]
        let key = links(first).keys[0]!
        let secondKey = links(first).keys[1]!
        let record = JournalRecordKey.playerLink(key)
        try check(JournalRecordKey(name: record.name) == record, "Link keys survive the CloudKit name round trip")
        try check(JournalRecordKey(name: "playerLink-plaintext") == nil, "Only opaque keys are recognized")
        let failed = JournalStore(url: root.appending(path: "missing/player.json"))
        try expectFailure { try failed.savePlayerLink(.create("Quinn"), for: key) }
        try check(failed.data.players.count == 1 && failed.data.sharedPlayerLinks == nil && failed.syncKeys.isEmpty,
                  "A failed write creates neither the new player nor the link")

        try first.savePlayerLink(.create("Quinn"), for: key)
        let saved = first.data.players.last!
        await sender.refresh()
        try check(cloud.records.isEmpty, "Link creation respects disabled journal sync")
        try await sender.turnOn(expectedAccount: nil)
        try await receiver.turnOn(expectedAccount: nil)
        await sender.refresh()
        await receiver.refresh()
        await receiver.refresh()
        try check(links(second).players == [0: saved.id] && second.data.players.count == 2,
                  "Another device receives the exact saved identity once")
        try check(second.data.sessions.isEmpty, "Syncing links does not import game history")
        // Concurrent, independent row edits can select the same ID on two devices.
        try second.savePlayerLink(.existing(saved), for: secondKey)
        await receiver.refresh()
        await sender.refresh()
        try check(links(first).players.count == 2 && links(first).companions(in: first.data) == [saved.id],
                  "A duplicated link contributes one co-player")
        try first.savePlayerLink(.remove, for: key)
        let change = try first.change(for: record)!
        let decoded = try JSONDecoder().decode(JournalRecordValue.self, from: JSONEncoder().encode(change.value))
        try check(decoded == .playerLink(nil) && !change.version.deleted, "Unlink is a reversible sync edit")
        await sender.refresh()
        await receiver.refresh()
        try check(links(second).players == [1: saved.id] && second.data.players.contains(saved),
                  "Removing one row keeps the other mapping and saved player")
        try second.savePlayerLink(.existing(saved), for: key)
        await receiver.refresh()
        await sender.refresh()
        try check(links(first).players[0] == saved.id, "The same row can be linked again")
        try first.deletePlayer(saved.id)
        await sender.refresh()
        await receiver.refresh()
        try check(links(second).companions(in: second.data).isEmpty, "A deleted player stops contributing")
    }

    @MainActor
    private static func testFirstSaveSync(in root: URL) throws {
        let directory = root.appendingPathComponent("retry")
        let url = directory.appendingPathComponent("journal.json")
        let store = JournalStore(url: url)
        let session = GameSession(game: "Lantern Hills", entries: [Entry(playerID: store.me.id)])
        try expectFailure { try store.save(session, players: []) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let retry = try store.save(session, players: [])
        try check(retry.shouldOfferSync, "A successful retry still offers sync")
        try store.deleteSession(session.id)
        let reopened = JournalStore(url: url)
        let later = try reopened.save(session.playAgainDraft(), players: [])
        try check(!later.shouldOfferSync, "Deleting all sessions and relaunching does not reset the offer")

        let synced = JournalStore(url: root.appendingPathComponent("enabled.json"))
        try synced.enableSync(account: "synthetic")
        let first = try synced.save(GameSession(game: "Bay", entries: [Entry(playerID: synced.me.id)]), players: [])
        try check(!first.shouldOfferSync && synced.syncEnabled, "An enabled journal does not prompt on first save")

        let legacyURL = root.appendingPathComponent("existing.json")
        try JSONEncoder().encode(JournalData(players: [store.me], sessions: [session])).write(to: legacyURL)
        let legacy = JournalStore(url: legacyURL)
        let edit = try legacy.save(session, players: [])
        try check(!edit.shouldOfferSync, "An existing journal without an offer marker does not prompt on edit")
        try legacy.deleteSession(session.id)
        let replacement = try legacy.save(session.playAgainDraft(), players: [])
        try check(!replacement.shouldOfferSync, "A legacy tombstone counts as a past save")
    }

    @MainActor
    private static func testManualSessionAndDiscard(at url: URL) throws {
        let me = Player(name: "Me", isMe: true)
        let guest = Player(name: "Calla Moss")
        let contact = Player(name: "Callum Alder")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let history = ["Riverglass Relay", "Glasswind Orchard"].enumerated().map { index, title in
            GameSession(game: title, date: date.addingTimeInterval(Double(index)), entries: [Entry(playerID: me.id)])
        }
        let seed = try JSONEncoder().encode(JournalData(players: [me, guest], sessions: history))
        try seed.write(to: url)
        var events: [ProductEvent] = []
        let analytics = ProductAnalytics { events.append($0) }
        let store = JournalStore(url: url, analytics: analytics)
        let matches = GameSession.recentTitles(in: store.data.sessions, matching: "gLaSs")
        try check(matches == [GameTitleSuggestion(name: "Glasswind Orchard", bgdb: nil),
                              GameTitleSuggestion(name: "Riverglass Relay", bgdb: nil)],
                  "Newest substring match comes first and manual games stay unlinked")
        var draft = GameSession()
        draft.selectGame(matches[1])
        store.recordDiscard(of: draft, creationSource: .manual)
        let afterDiscard = try Data(contentsOf: url)
        try check(afterDiscard == seed && store.data.sessions == history, "Discarding a suggestion leaves history unchanged")

        let manual = GameSession(game: "Atlas of Glass", date: date.addingTimeInterval(60),
                                 entries: [Entry(playerID: me.id, score: "18"),
                                           Entry(playerID: contact.id), Entry(playerID: guest.id)])
        try check(GameSession.recentTitles(in: history, matching: manual.game).isEmpty, "Manual title has no matches")
        try store.save(manual, players: [contact, guest])
        let saved = try Data(contentsOf: url)
        try check(store.data.sessions == history + [manual], "Saving appends the manual session to the seed")
        var edit = manual
        edit.selectGame(matches[0])
        edit.entries[0].score = "99"
        store.recordDiscard(of: edit, creationSource: .manual)
        let afterEdit = try Data(contentsOf: url)
        try check(afterEdit == saved && store.data.sessions == history + [manual], "Discarding an edit preserves title and score")

        let reopened = JournalStore(url: url, analytics: analytics)
        try check(reopened.data.sessions == history + [manual] && reopened.data.players == [me, guest, contact],
                  "Both previous titles, the manual title, score and blank guest scores survive reopening without Contacts")
        let suggestions = GameSession.recentTitles(in: reopened.data.sessions, matching: manual.game)
        try check(suggestions == [GameTitleSuggestion(name: manual.game, bgdb: nil)],
                  "Focusing an existing title can suggest that saved title")
        try check(SessionHistoryCount.accessibilityLabel(for: reopened.data.sessions.count) == "3 logged sessions",
                  "The profile counts only saved sessions")
        try check(events == [
            .sessionEditorDiscarded(source: .manual),
            .sessionCreated(source: .manual, scoreMode: .single, gameName: .manual(.notSearched), catalogLinked: false)
        ],
                  "Seeding, discarded edits and reopening emit nothing beyond the new draft discard and manual creation")
        print("PASS: manual title, score, roster, draft and edit discard isolation, exact analytics on reload")
    }

    @MainActor
    private static func testGalleryEdits(at url: URL) throws {
        let store = JournalStore(url: url)
        var session = GameSession(game: "Synthetic gallery", entries: [Entry(playerID: store.me.id)])
        for byte: UInt8 in [1, 2, 3, 4] { try session.appendPhoto(Data([byte])) }
        let original = session.photos
        session.coverPhotoID = original[1].id
        try store.save(session, players: [])
        let saved = try Data(contentsOf: url)
        let baseline = SessionPhotoBaseline(session)
        let reopened = JournalStore(url: url)
        try check(reopened.data.sessions == [session], "Attachment order, identities and bytes survive reopening")
        var draft = reopened.data.sessions[0]
        var nonCoverDeletion = draft
        nonCoverDeletion.removePhoto(original[0].id)
        try check(nonCoverDeletion.photos.first == original[1] && nonCoverDeletion.coverPhotoID == original[1].id,
                  "Removing another attachment leaves the explicit cover selected")
        draft.removePhoto(original[1].id)
        try check(draft.coverPhotoID == nil && draft.coverPhoto == original[0],
                  "Removing the selected attachment falls back to the first remaining photo")
        try draft.appendPhoto(Data([5]))
        try check(draft.photos[1] == original[2], "Removing a middle attachment shifts its successor into place")
        store.recordDiscard(of: draft, creationSource: .manual)
        let discarded = try Data(contentsOf: url)
        try check(saved == discarded && store.data.sessions == [session] &&
                  JournalStore(url: url).data.sessions.first?.coverPhoto == original[1],
                  "Discard leaves the gallery bytes and the selected cover intact")

        // An attachment added since the editor opened is outside its removal baseline.
        try session.appendPhoto(Data([6]))
        try store.save(session, players: [], photoBaseline: baseline)
        try store.save(draft, players: [], photoBaseline: baseline)
        guard let merged = JournalStore(url: url).data.sessions.first else {
            throw Failure(description: "Missing session after concurrent photo edits")
        }
        let expected = [original[0], original[2], original[3], session.photos[4], draft.photos[3]]
        try check(merged.photos.map(\.id) == expected.map(\.id) && merged.photos.map(\.data) == expected.map(\.data),
                  "Save removes only the chosen ID and appends behind the concurrent photo")
        try check(merged.photos.map(\.position) == [1, 3, 4, 5, 6], "Appends receive distinct positions at save time")

        var reduced = merged
        reduced.photos = [original[0]]
        try store.save(reduced, players: [], photoBaseline: SessionPhotoBaseline(merged))
        try check(JournalStore(url: url).data.sessions == [reduced], "Saving one photo keeps the original first photo")
        let singlePhotoBaseline = SessionPhotoBaseline(reduced)
        reduced.photos = []
        try store.save(reduced, players: [], photoBaseline: singlePhotoBaseline)
        try check(JournalStore(url: url).data.sessions == [reduced], "Saving the last removal persists an empty gallery")
        print("PASS: gallery discard, concurrent append, saved order, removal to one and zero photos on disk")
    }

    private final class BufferedAnalyticsSink: AnalyticsSink {
        private(set) var events: [ProductEvent] = []
        private(set) var writeFailures: [JournalWriteOperation] = []
        private(set) var stops = 0
        private(set) var syncFailures: [String] = []
        private(set) var catalogFailures: [CatalogFailure] = []

        func captureCatalogFailure(_ failure: CatalogFailure) { catalogFailures.append(failure) }

        func capture(_ event: ProductEvent) { events.append(event) }
        func captureWriteFailure(_ operation: JournalWriteOperation) { writeFailures.append(operation) }
        func captureSyncFailure(_ code: JournalSyncDiagnostic, step: JournalSyncStep) {
            syncFailures.append(code.rawValue + ":" + step.rawValue)
        }
        func stopAndDiscard() {
            stops += 1
            events.removeAll()
            writeFailures.removeAll()
            syncFailures.removeAll()
            catalogFailures.removeAll()
        }
    }

    private static func adoption(_ enabled: Bool, renamed: Bool?) -> ProductEvent {
        .featureAdoption(FeatureAdoption(syncEnabled: enabled, hasRenamedLocally: renamed))
    }

    @MainActor
    private static func testFeatureAdoption(in root: URL) async throws {
        let suite = "ledger-adoption-\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw Failure(description: "Cannot create isolated adoption preferences")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        var sinks: [BufferedAnalyticsSink] = []
        func openConsent() -> AnalyticsConsent {
            AnalyticsConsent(defaults: defaults) {
                let sink = BufferedAnalyticsSink()
                sinks.append(sink)
                return sink
            }
        }

        let url = root.appendingPathComponent("adoption.json")
        let consent = openConsent()
        let store = JournalStore(url: url, analytics: ProductAnalytics(consent: consent))
        let cloud = SyntheticJournalCloud()
        let sync = JournalSync(store: store, cloud: cloud)
        consent.setSharing(false)
        try await sync.turnOn(expectedAccount: nil)
        cloud.accountError = .offline
        await sync.refresh()
        try check(sync.status == .offline && sinks.isEmpty, "Sync while opted out starts no analytics")
        consent.setSharing(true)
        consent.setSharing(true)
        let enabled = adoption(true, renamed: false)
        let disabled = adoption(false, renamed: false)
        let renamed = adoption(false, renamed: true)
        try check(sinks.count == 1 && sinks[0].events == [enabled],
                  "Later opt-in reads the saved setting even while sync is offline")
        await sync.refresh()
        try sync.turnOff()
        try store.disableSync()
        try store.renameMe("Me")
        try check(sinks[0].events == [enabled, disabled], "Only a committed setting change refreshes adoption")
        try store.renameMe("Synthetic local name")
        try store.renameMe("Synthetic local name")
        try store.renameMe("Me")
        try check(sinks[0].events == [enabled, disabled, .profileNameChanged, renamed, .profileNameChanged, renamed],
                  "Each real rename refreshes once, including a reset to Me")

        let launched = JournalStore(url: url, analytics: ProductAnalytics(consent: openConsent()))
        try check(launched.me.name == "Me" && sinks.count == 2 && sinks[1].events == [renamed],
                  "A consented launch reads durable history after a reset")
        launched.captureAdoption()
        try check(sinks[1].events == [renamed, renamed], "A foreground return refreshes an unchanged snapshot")
        launched.analytics.consent?.setSharing(false)
        launched.captureAdoption()
        try launched.enableSync(account: "synthetic-account-a")
        try launched.renameMe("Synthetic private name")
        try check(sinks.count == 2 && sinks[1].events.isEmpty, "Withdrawal discards and suppresses changes")
        launched.analytics.consent?.setSharing(true)
        try check(sinks.count == 3 && sinks[2].events == [adoption(true, renamed: true)],
                  "Re-grant reads just the current state without replaying actions")

        launched.analytics.consent?.setSharing(false)
        let privateURL = root.appendingPathComponent("private-rename.json")
        let local = JournalStore(url: privateURL, analytics: ProductAnalytics(consent: openConsent()))
        try local.renameMe("Synthetic private name")
        try local.renameMe("Me")
        let later = openConsent()
        let reopened = JournalStore(url: privateURL, analytics: ProductAnalytics(consent: later))
        try check(sinks.count == 3 && reopened.me.name == "Me", "No sender before opt-in, even after relaunch")
        later.setSharing(true)
        try check(sinks.last?.events == [renamed], "A local rename and reset before opt-in still count")

        let missing = JournalStore(url: root.appendingPathComponent("missing/adoption.json"),
                                   analytics: ProductAnalytics(consent: openConsent()))
        try expectFailure { try missing.renameMe("Synthetic failed name") }
        try expectFailure { try missing.enableSync(account: "synthetic-account") }
        try check(sinks.last?.events == [disabled] && missing.data.hasRenamedLocally == false,
                  "Failed writes do not change or report adoption")
        let corruptURL = root.appendingPathComponent("adoption-corrupt.json")
        try Data("invalid".utf8).write(to: corruptURL)
        let corrupt = JournalStore(url: corruptURL, analytics: ProductAnalytics(consent: openConsent()))
        corrupt.captureAdoption()
        try check(corrupt.error != nil && sinks.last?.events.isEmpty == true, "Never report fallback data")

        let profile = ProductEvent.profileNameChanged.sdkCapture
        try check(profile.name == "profile_name_changed" && profile.properties.isEmpty, "The action has no name payload")
        for (history, label) in [(true as Bool?, "yes"), (false, "no"), (nil, "unknown")] {
            let event = adoption(true, renamed: history).sdkCapture
            let expected: [String: AnyHashable] = ["icloud_sync_enabled": true, "display_name_ever_changed": label]
            try check(event.name == "feature_adoption" && event.properties as? [String: AnyHashable] == expected,
                      "Only the sync switch and bounded rename history are mapped")
            var input = event.properties
            input["account"] = "synthetic-account"
            input["source"] = "synthetic-private-data"
            try check(FeatureAdoption.sanitizedProperties(input) as? [String: AnyHashable] == expected,
                      "The SDK allowlist drops even fields valid for other events")
            input["display_name_ever_changed"] = "Synthetic private name"
            try check(FeatureAdoption.sanitizedProperties(input) == nil, "Reject arbitrary names")
        }
        try check(FeatureAdoption.sanitizedProperties(["icloud_sync_enabled": "true", "display_name_ever_changed": "no"]) == nil,
                  "The sync setting must be a Boolean")
        print("PASS: consented adoption, offline sync, withdrawal, local rename history and bounded payloads")
    }

    @MainActor
    private static func testAdoptionMigration(in root: URL) throws {
        let suite = "ledger-adoption-migration-\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw Failure(description: "Cannot create migration preferences")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let sink = BufferedAnalyticsSink()
        func open(_ file: String, legacy: JournalData? = nil, expected: ProductEvent) throws -> JournalStore {
            let url = root.appendingPathComponent(file)
            if let legacy { try JSONEncoder().encode(legacy).write(to: url) }
            let consent = AnalyticsConsent(defaults: defaults) { sink }
            consent.setSharing(true)
            let count = sink.events.count
            let store = JournalStore(url: url, analytics: ProductAnalytics(consent: consent))
            try check(sink.events.count == count + 1 && sink.events.last == expected, "Incorrect launch state for \(file)")
            return store
        }
        let unknown = adoption(false, renamed: nil)
        let changed = adoption(false, renamed: true)
        let legacy = try open("old.json", legacy: JournalData(), expected: unknown)
        try legacy.renameMe("Synthetic name")
        try check(sink.events.last == changed, "A local rename resolves unknown history")
        let custom = Player(name: "Synthetic local", isMe: true)
        let local = try open("local.json", legacy: JournalData(players: [custom]), expected: changed)
        try local.enableSync(account: "synthetic-account")
        _ = try open("local.json", expected: adoption(true, renamed: true))
        let versions = [JournalRecordKey.profile.name: JournalVersion.next(after: nil)]
        let reset = JournalData(sync: JournalSyncMetadata(versions: versions))
        _ = try open("reset.json", legacy: reset, expected: changed)
        let bound = JournalSyncMetadata(account: "synthetic-account", enabled: false, versions: versions)
        _ = try open("bound.json", legacy: JournalData(players: [custom], sync: bound), expected: unknown)
        let missing = try open("guest.json", legacy: JournalData(players: [Player(name: "Synthetic guest")]), expected: unknown)
        let count = sink.events.count
        try missing.renameMe("Synthetic unrelated name")
        try check(sink.events.count == count, "A fallback player cannot establish a self rename")

        let fresh = try open("fresh.json", expected: adoption(false, renamed: false))
        let beforeEnable = sink.events.count
        try fresh.enableSync(account: "synthetic-account")
        try check(sink.events.count == beforeEnable + 1 && sink.events.last == adoption(true, renamed: false),
                  "Enabling sync refreshes immediately, before a single cloud exchange")
        let remote = Player(id: JournalRecordValue.profileID, name: "Synthetic remote", isMe: true)
        let beforeMerge = sink.events.count
        try fresh.merge([JournalChange(key: .profile, version: .next(after: nil), value: .player(remote))])
        try check(fresh.me.name == remote.name && sink.events.count == beforeMerge, "Cloud merges are not local renames")
        _ = try open("fresh.json", expected: adoption(true, renamed: false))
        print("PASS: legacy profile evidence, unknown histories and synced names stay installation-local")
    }

    @MainActor
    private static func testAnalyticsConsent(in root: URL) async throws {
        var sinks: [BufferedAnalyticsSink] = []
        func makeSink() -> any AnalyticsSink {
            let sink = BufferedAnalyticsSink()
            sinks.append(sink)
            return sink
        }

        let freshSuite = "ledger-consent-fresh-\(UUID())"
        let legacySuite = "ledger-consent-legacy-\(UUID())"
        guard let freshDefaults = UserDefaults(suiteName: freshSuite),
              let legacyDefaults = UserDefaults(suiteName: legacySuite) else {
            throw Failure(description: "Cannot open isolated consent preferences")
        }
        defer {
            freshDefaults.removePersistentDomain(forName: freshSuite)
            legacyDefaults.removePersistentDomain(forName: legacySuite)
        }
        func reopen(_ suite: String) throws -> AnalyticsConsent {
            guard let defaults = UserDefaults(suiteName: suite) else {
                throw Failure(description: "Cannot reopen isolated consent preferences")
            }
            return AnalyticsConsent(defaults: defaults, makeSink: makeSink)
        }

        let fresh = AnalyticsConsent(defaults: freshDefaults, makeSink: makeSink)
        try check(fresh.choice == .unprompted && !fresh.isSharing, "New installs start off and can show the prompt")
        fresh.capture(.playAgainUsed)
        try check(fresh.recordPromptShown(), "A first presentation records the prompt")
        fresh.capture(.playAgainUsed)
        fresh.captureWriteFailure(.saveSession)
        let quitWithoutChoice = try reopen(freshSuite)
        try check(quitWithoutChoice.choice == .shown && !quitWithoutChoice.isSharing,
                  "Leaving or quitting at the prompt keeps sharing off and remembers the presentation")
        try check(!quitWithoutChoice.recordPromptShown(), "The prompt can be shown only once")

        quitWithoutChoice.capture(.playAgainUsed)
        try check(sinks.isEmpty, "Neither showing nor leaving the prompt starts a sender")
        legacyDefaults.set(false, forKey: ProductAnalytics.preferenceKey)
        let legacyOff = try reopen(legacySuite)
        try check(legacyOff.choice == .unprompted && !legacyOff.isSharing, "Legacy opt-out starts off")
        legacyDefaults.set("unknown", forKey: AnalyticsConsent.preferenceKey)
        let unknown = try reopen(legacySuite)
        try check(unknown.choice == .unprompted && !unknown.isSharing, "Unknown consent fails closed")
        legacyDefaults.removeObject(forKey: AnalyticsConsent.preferenceKey)
        legacyDefaults.set(true, forKey: ProductAnalytics.preferenceKey)
        let upgrade = AnalyticsConsent(defaults: legacyDefaults, makeSink: makeSink)
        try check(upgrade.choice == .unprompted && !upgrade.isSharing, "Legacy opt-in cannot grant expanded consent")
        try check(upgrade.recordPromptShown(), "Legacy opt-in still gets the prompt")
        upgrade.setSharing(false)
        let consent = try reopen(legacySuite)
        try check(consent.choice == .declined && !consent.recordPromptShown(), "A decline survives relaunch")

        let analytics = ProductAnalytics(consent: consent)
        let store = JournalStore(url: root.appendingPathComponent("consent.json"), analytics: analytics)
        let unwritable = JournalStore(url: root.appendingPathComponent("missing/diagnostics.json"), analytics: analytics)
        let session = GameSession(game: "Synthetic private title", notes: "Synthetic private notes")
        let usage: [ProductEvent] = [
            .inviteCreated, .inviteShareCompleted, .inviteAcceptance(.inbox, .offline),
            .inviteAcceptance(.inviteLink, nil), .receivedRecapOpened, .receivedStats(false),
            .request(.connection, .approved, .connections), .request(.playerMatch, .requested, .recap),
            .draftStarted(.playAgain), .sessionEditorDiscarded(source: .manual, stage: .players),
            .catalogSummary(nil), .catalogSummary(.pending), .expansionSelected(catalog: true),
            .filtersApplied(SessionFilters(gameTitle: session.game, playerID: UUID()).activeTypes),
            .prompt(.sync, .skip), .prompt(.displayName, .cancel)
        ]
        for event in usage {
            analytics.capture(event)
            let (name, fields) = event.sdkCapture
            var dirty = fields
            dirty["query"] = session.game
            let clean = ProductEvent.usageProperties(name, dirty)
            try check(ProductEvent.usageFields[name] != nil && NSDictionary(dictionary: clean).isEqual(to: fields),
                      "Only bounded fields survive for \(name)")
        }
        let invalid = ProductEvent.usageProperties("private_invite_acceptance",
            ["surface": session.game, "failure_category": session.notes, "outcome": "accepted"])
        try check(invalid as? [String: String] == ["outcome": "accepted"], "Reject raw errors and surfaces")
        let filters = ProductEvent.usageProperties("session_filters_applied",
            ["filter_types": ["game", session.game, "game"], "filter_count": 99])
        try check(filters["filter_types"] as? [String] == ["game"] && filters["filter_count"] as? Int == 1,
                  "Filter values and duplicates cannot escape")
        var editor = EditorUsage()
        try check(editor.start(new: true, source: .manual) == .draftStarted(.manual), "Draft starts once")
        try check(editor.start(new: true, source: .manual) == nil, "Rerender cannot restart a draft")
        try check(editor.finish(selected: false, outcome: .pending) == .catalogSummary(.pending), "Unfinished lookup")
        try check(editor.finish(selected: false, outcome: .pending) == nil, "No duplicate summary on retry")
        var edit = EditorUsage()
        try check(edit.start(new: false, source: .manual) == nil, "Existing edits are not draft starts")
        try check(edit.finish(selected: true, outcome: .resultsShown) == .catalogSummary(nil), "Selection wins")
        analytics.capture(.playAgainUsed)
        try store.save(session, players: [])
        try expectFailure { try unwritable.save(session, players: []) }
        try expectFailure { try unwritable.renameMe("Synthetic private name") }
        try check(!consent.captureSyncFailure(.creatorMissing, step: .listChanges), "Sync failures are dropped before consent")
        consent.captureCatalogFailure(.init(.transport))
        let unverified = BGDBClient(route: .backend(token: { _ in throw URLError(.userAuthenticationRequired) }),
                                    report: consent.captureCatalogFailure) { _ in
            throw Failure(description: "No proof available")
        }
        _ = await unverified.suggestions(for: session.game)
        try check(sinks.isEmpty, "Successful and failed journal actions never initialize analytics while opted out")

        consent.setSharing(true)
        consent.setSharing(true)
        try check(consent.isSharing && sinks.count == 1, "Affirmative consent starts one sink")
        let sink = sinks[0]
        analytics.capture(.playAgainUsed)
        let replay = session.playAgainDraft()
        try store.save(replay, players: [], creationSource: .playAgain)
        try store.save(replay, players: [], creationSource: .playAgain)
        try expectFailure { try unwritable.save(session, players: []) }
        try expectFailure { try unwritable.renameMe("Synthetic private name") }
        try check(sink.events == [
            adoption(false, renamed: false),
            .playAgainUsed,
            .sessionCreated(source: .playAgain, scoreMode: .single, gameName: .playAgain, catalogLinked: false,
                            signals: SaveSignals(hasPhoto: false, recency: .today, first: .noneObserved))
        ],
                  "The sink gets one event per action and one creation per successful insert")
        try check(consent.captureSyncFailure(.creatorMissing, step: .listChanges), "Consent enables handled sync errors")
        try check(sink.syncFailures == ["CK-CREATOR-MISSING:list_changes"], "Sync error uses only allowlisted diagnostic and step")
        let catalog = BGDBClient(report: consent.captureCatalogFailure) { _ in
            throw URLError(.timedOut)
        }
        _ = await catalog.suggestions(for: session.game)
        try check(sink.catalogFailures == [.init(.transport)], "Only a consented catalog failure reaches the sink")
        _ = await unverified.suggestions(for: session.game)
        try check(sink.catalogFailures == [.init(.transport), .init(.unavailable)],
                  "A consented proof failure carries only the unavailable category")
        _ = await catalog.expansions(for: "synthetic")
        try check(sink.catalogFailures == [.init(.transport), .init(.unavailable), .init(.transport, endpoint: .game)],
                  "Game read diagnostics use the same consent gate")
        try check(sink.writeFailures == [.saveSession, .renameProfile],
                  "Handled write failures contain only the allowlisted operation")

        let cloud = SyntheticJournalCloud()
        let sync = JournalSync(store: store, cloud: cloud)
        try await sync.turnOn(expectedAccount: nil)
        cloud.accountError = .diagnostic(.creatorMismatch)
        await sync.refresh()
        await sync.refresh()
        try check(sink.syncFailures.count == 2 && sink.syncFailures.last == "CK-CREATOR-MISMATCH:verify_account",
                  "Repeated sync errors are reported once per failure episode")
        cloud.accountError = nil
        await sync.refresh()
        try check(sync.status == .upToDate, "Synthetic sync recovers")
        cloud.accountError = .diagnostic(.creatorMismatch)
        await sync.refresh()
        try check(sink.syncFailures.count == 3, "A failure after recovery is a new episode")

        for event in usage { analytics.capture(event) }
        try check(Array(sink.events.suffix(usage.count)) == usage, "Consented actions reach the synthetic sink")
        consent.sharingPreference = false
        consent.sharingPreference = false
        try check(!consent.sharingPreference, "Settings binding reflects withdrawal")
        for event in usage { analytics.capture(event) }
        try store.save(session.playAgainDraft(), players: [], gameName: .manual(.resultsShown))
        analytics.capture(.playAgainUsed)
        try expectFailure { try unwritable.renameMe("Synthetic private name") }
        try check(!consent.captureSyncFailure(.creatorMismatch, step: .listChanges), "Withdrawal blocks sync errors")
        _ = await catalog.suggestions(for: session.game)
        _ = await unverified.suggestions(for: session.game)
        _ = await catalog.expansions(for: "synthetic")
        try check(sink.catalogFailures.isEmpty, "Withdrawal discards and blocks catalog failures")
        try check(sink.stops == 1 && sink.events.isEmpty && sink.writeFailures.isEmpty && sink.syncFailures.isEmpty,
                  "Withdrawal discards buffered captures and stops both product and diagnostic capture")

        let relaunch = try reopen(legacySuite)
        relaunch.capture(.playAgainUsed)
        try check(relaunch.choice == .declined && !relaunch.isSharing && !relaunch.recordPromptShown() && sinks.count == 1,
                  "Withdrawal persists, suppresses the prompt and prevents startup on relaunch")
        relaunch.sharingPreference = true
        try check(relaunch.sharingPreference, "Settings binding reflects a renewed grant")
        try check(sinks.count == 2 && sinks[1].events.isEmpty && sinks[1].writeFailures.isEmpty,
                  "Re-enabling starts a fresh sink without withdrawn captures")
        let returnWhileSharing = try reopen(legacySuite)
        try check(returnWhileSharing.isSharing && sinks.count == 3 && !returnWhileSharing.recordPromptShown(),
                  "Returning with expanded consent starts the sink without a prompt")
        returnWhileSharing.capture(.playAgainUsed)
        try check(sinks[2].events == [.playAgainUsed], "Only new events reach the sender after relaunch")
        print("PASS: isolated consent preferences, migration, one-time prompt, withdrawal, re-grant and sanitized failures")
    }

    @MainActor
    static func testScoringPersistence(at url: URL) throws {
        let legacy = """
        {
          "players": [
            {"id":"00000000-0000-0000-0000-000000000001","name":"Nora Flint","isMe":true},
            {"id":"00000000-0000-0000-0000-000000000002","name":"Ellis Reed","isMe":false},
            {"id":"00000000-0000-0000-0000-000000000003","name":"Juno Vale","isMe":false}
          ],
          "sessions": [{
            "id":"00000000-0000-0000-0000-000000000004","game":"Synthetic legacy game","date":780000000,"rating":0,"notes":"",
            "entries": [
              {"id":"00000000-0000-0000-0000-000000000005","playerID":"00000000-0000-0000-0000-000000000001","score":"17","isWinner":true},
              {"id":"00000000-0000-0000-0000-000000000006","playerID":"00000000-0000-0000-0000-000000000002","score":"7","isWinner":false},
              {"id":"00000000-0000-0000-0000-000000000007","playerID":"00000000-0000-0000-0000-000000000003","score":"","isWinner":false}
            ]
          }]
        }
        """
        try Data(legacy.utf8).write(to: url)
        let store = JournalStore(url: url)
        try check(store.error == nil && store.data.sessions.count == 1, "Open a journal written before score breakdowns")
        var session = store.data.sessions[0]
        try check(session.expansions.isEmpty && session.bgdb == nil, "Legacy games are unlinked with no expansions")
        try check(session.scoreFormat == .single && session.scoreCategories.isEmpty, "Legacy sessions default to Single score without categories")
        try check(session.entries.allSatisfy { $0.subtotals.isEmpty }, "Legacy entries start without subtotals")
        try check(session.entries.map(\.score) == ["17", "7", ""], "Legacy scores retain their stored text and blanks")
        try check(session.entries.map { session.finalScore(for: $0) } == ["17", "7", nil], "Legacy single scores format correctly")
        try check(session.entries.map(\.isWinner) == [true, false, false], "Legacy manual winner is preserved")

        let buildings = ScoreCategory(name: "Buildings")
        let milestones = ScoreCategory(name: "Milestones")
        let penalties = ScoreCategory(name: "Penalties")
        session.scoreFormat = .breakdown
        session.scoreCategories = [buildings, milestones, penalties]
        session.entries[0].subtotals = [buildings.id: "36", milestones.id: "0", penalties.id: "-4"]
        session.entries[1].subtotals = [buildings.id: "41", penalties.id: "-4"]
        try store.save(session, players: [])
        let breakdownStore = JournalStore(url: url)
        try check(breakdownStore.data.sessions == [session], "Reopen the selected breakdown, single scores, raw subtotals and winners")
        var reopened = breakdownStore.data.sessions[0]
        try check(reopened.entries.map { reopened.finalScore(for: $0) } == ["32", "37", nil], "Each player's total uses only their subtotals")
        try check(reopened.entries.map(\.isWinner) == [true, false, false], "A higher total does not change the manual winner")

        reopened.scoreFormat = .single
        reopened.entries[0].score = "71"
        reopened.entries[1].isWinner = true
        reopened.scoreCategories[0].name = "Structures"
        try breakdownStore.save(reopened, players: [])
        let singleStore = JournalStore(url: url)
        try check(singleStore.data.sessions == [reopened], "Reopen the edited single scores and co-winners with the inactive breakdown intact")
        session = singleStore.data.sessions[0]
        try check(session.entries.map { session.finalScore(for: $0) } == ["71", "7", nil], "Single format displays the edited scores")
        session.scoreFormat = .breakdown
        try check(session.entries[0].subtotals == [buildings.id: "36", milestones.id: "0", penalties.id: "-4"],
                  "Switching back restores the exact positive, zero and negative subtotal text after renaming")
        try check(session.entries.map { session.finalScore(for: $0) } == ["32", "37", nil], "Switching back restores the breakdown totals")

        session.removeScoreCategory(penalties.id)
        try check(session.entries.allSatisfy { $0.subtotals[penalties.id] == nil }, "Removal clears the category for every player")
        try check(session.entries.map { session.finalScore(for: $0) } == ["36", "41", nil], "Removal recomputes only the affected totals")
        let removedEntry = session.entries[1]
        session.removeEntry(removedEntry.id)
        try singleStore.save(session, players: [])
        let afterRemoval = JournalStore(url: url)
        try check(afterRemoval.data.sessions == [session], "Reopen the remaining scores after removing a category and player")
        try check(afterRemoval.data.players == store.data.players, "Removing an entry leaves the player in the roster")
        try check(afterRemoval.data.sessions[0].entries.allSatisfy { $0.playerID != removedEntry.playerID }, "The removed player and both scores stay out of the session")
        try check(afterRemoval.data.sessions[0].entries.map(\.score) == ["71", ""], "Removing scores preserves other players' single scores")

        var restored = afterRemoval.data.sessions[0]
        try check(restored.addPlayer(removedEntry.playerID), "A removed player can rejoin")
        try check(!restored.addPlayer(removedEntry.playerID), "A player cannot be added twice")
        guard let fresh = restored.entries.last else { throw Failure(description: "Missing re-added player") }
        try check(fresh.playerID == removedEntry.playerID && fresh.id != removedEntry.id && !fresh.isWinner,
                  "Re-adding creates a fresh entry without the previous win")
        try check(fresh.subtotals.isEmpty && restored.finalScore(for: fresh) == nil, "All subtotal fields start blank")
        restored.scoreFormat = .single
        try check(fresh.score.isEmpty && restored.finalScore(for: fresh) == nil, "The removed single score stays blank")
        try afterRemoval.save(restored, players: [])
        try check(JournalStore(url: url).data.sessions == [restored], "Re-adding cannot revive either saved score")
        print("PASS: legacy decoding, both formats, winners, removing and re-adding a player survive reopening")
    }
}
