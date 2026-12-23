import Foundation
import Observation

struct SessionPhotoBaseline {
    let ids: Set<UUID>
    let coverID: UUID?

    init(_ session: GameSession) {
        ids = Set(session.photos.map(\.id))
        coverID = session.coverPhotoID
    }
}

@MainActor @Observable final class JournalStore {
    private(set) var data: JournalData
    private(set) var error: String?
    private(set) var localRevision = 0
    let analytics: ProductAnalytics
    private let url: URL

    init(url: URL = URL.documentsDirectory.appending(path: "game-journal-v1.json"),
         analytics: ProductAnalytics = .disabled) {
        self.url = url
        self.analytics = analytics
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                data = try JSONDecoder().decode(JournalData.self, from: Data(contentsOf: url))
                // Even after sync is disabled, the account binding persists. A bound
                // journal's profile and its version may have come from another device.
                if data.hasRenamedLocally == nil, syncAccount == nil, !syncEnabled,
                   let profile = data.players.first(where: \.isMe),
                   profile.name != "Me" || version(for: .profile) != nil {
                    data.hasRenamedLocally = true
                }
                if data.players.isEmpty { data.players = JournalData().players }
            } else {
                data = JournalData(hasRenamedLocally: false)
            }
            analytics.consent?.whenSharingEnabled { [weak self] in self?.captureAdoption() }
        } catch {
            data = JournalData()
            self.error = "Your journal could not be opened. Your existing file has not been changed. \(error.localizedDescription)"
        }
    }

    var me: Player { data.players.first(where: \.isMe) ?? data.players[0] }
    var syncEnabled: Bool { data.sync?.enabled == true }
    var syncAccount: String? { data.sync?.account }
    var syncKeys: [JournalRecordKey] {
        let keys = data.sync?.versions.keys.compactMap(JournalRecordKey.init(name:)) ?? []
        // A session can be read between writes. Publish its parent record first.
        return keys.sorted { !$0.isPhoto && $1.isPhoto }
    }

    func name(_ id: UUID) -> String { data.players.first { $0.id == id }?.name ?? "Unknown player" }

    struct SavedSession {
        let id: UUID
        let shouldOfferSync: Bool
    }

    private var shouldOfferSyncOnSave: Bool {
        guard !syncEnabled, data.sessions.isEmpty, data.hasOfferedSync != true else { return false }
        // Older journals can have a deletion record even when the session list is empty.
        return !syncKeys.contains { key in
            if case .session = key { true } else { false }
        }
    }

    @discardableResult
    func save(_ draft: GameSession, players: [Player], creationSource: SessionCreationSource = .manual,
              gameName: GameNameEntry? = nil, photoBaseline: SessionPhotoBaseline? = nil) throws -> SavedSession {
        var next = data
        let key = JournalRecordKey.session(draft.id)
        guard version(for: key)?.deleted != true else { throw CocoaError(.fileNoSuchFile) }
        let existingSession = next.sessions.first(where: { $0.id == draft.id })
        var session = draft
        session.photos = try editedPhotos(draft, previous: existingSession?.photos ?? [], baseline: photoBaseline?.ids,
                                          in: &next)
        // A notes-only edit should keep a cover chosen on another device while the editor was open.
        if let photoBaseline, draft.coverPhotoID == photoBaseline.coverID {
            session.coverPhotoID = existingSession?.coverPhotoID
        }
        clearDeletedCover(in: &session, versions: next.sync?.versions)
        for player in players where !next.players.contains(where: { $0.id == player.id }) {
            let playerKey = JournalRecordKey.player(player.id)
            guard !player.isMe, version(for: playerKey)?.deleted != true else { continue }
            next.players.append(player)
            mark(playerKey, in: &next)
        }
        if existingSession != session {
            put(session, in: &next.sessions)
            if existingSession?.withoutPhotos != session.withoutPhotos { mark(key, in: &next) }
        }
        // Commit the offer marker and session together so a failed write consumes neither.
        let shouldOffer = shouldOfferSyncOnSave
        if shouldOffer { next.hasOfferedSync = true }
        try persist(next, operation: .saveSession)
        localRevision += 1
        if existingSession == nil {
            let entry = gameName ?? (creationSource == .playAgain ? .playAgain : .manual(.notSearched))
            analytics.capture(.sessionCreated(source: creationSource, scoreMode: session.scoreFormat,
                                              gameName: entry, catalogLinked: session.bgdb != nil,
                                              signals: analytics.consent?.signals(for: session)))
        }
        return SavedSession(id: session.id, shouldOfferSync: shouldOffer)
    }

    func recordDiscard(of draft: GameSession, creationSource: SessionCreationSource, stage: EditorStage? = nil) {
        guard !data.sessions.contains(where: { $0.id == draft.id }) else { return }
        analytics.capture(.sessionEditorDiscarded(source: creationSource, stage: stage))
    }

    func captureAdoption() {
        guard error == nil, let consent = analytics.consent, consent.isSharing else { return }
        let state = FeatureAdoption(syncEnabled: syncEnabled, hasRenamedLocally: data.hasRenamedLocally)
        consent.capture(.featureAdoption(state))
    }

    func renameMe(_ name: String) throws {
        var next = data
        guard let index = next.players.firstIndex(where: \.isMe), next.players[index].name != name else { return }
        next.players[index].name = name
        next.hasRenamedLocally = true
        mark(.profile, in: &next)
        try persist(next, operation: .renameProfile)
        localRevision += 1
        analytics.consent?.capture(.profileNameChanged)
        captureAdoption()
    }

    func deleteSession(_ id: UUID) throws {
        guard let session = data.sessions.first(where: { $0.id == id }) else { return }
        var next = data
        removeSession(session, in: &next)
        mark(.session(id), deleted: true, in: &next)
        try persist(next)
        localRevision += 1
    }

    /// Commit a confirmed selection and any new player in one journal write.
    func savePlayerLink(_ selection: SharedPlayerSelection, for key: String) throws {
        var next = data
        let playerID: UUID?
        switch selection {
        case .existing(let player):
            guard !player.isMe, player.id != me.id, next.players.contains(player) else {
                throw JournalCloudError.conflict
            }
            playerID = player.id
        case .create(let name):
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw JournalCloudError.invalidRecord }
            let player = Player(name: name)
            next.players.append(player)
            mark(.player(player.id), in: &next)
            playerID = player.id
        case .remove:
            playerID = nil
        }
        guard playerID != next.sharedPlayerLinks?[key] else { return }
        if next.sharedPlayerLinks == nil { next.sharedPlayerLinks = [:] }
        next.sharedPlayerLinks?[key] = playerID
        mark(.playerLink(key), in: &next)
        try persist(next)
        localRevision += 1
    }

    func deletePlayer(_ id: UUID) throws {
        guard data.players.contains(where: { $0.id == id && !$0.isMe }) else { return }
        var next = data
        next.players.removeAll { $0.id == id }
        mark(.player(id), deleted: true, in: &next)
        try persist(next)
        localRevision += 1
    }

    func enableSync(account: String) throws {
        guard syncAccount == nil || syncAccount == account else { throw JournalCloudError.accountChanged }
        var next = data
        var sync = next.sync ?? JournalSyncMetadata()
        sync.account = account
        sync.enabled = true
        if !next.players.contains(where: \.isMe) { next.players.insert(Player(name: Player.defaultSelfName, isMe: true), at: 0) }
        for player in next.players {
            // The placeholder on a fresh device must not overwrite a saved profile name.
            if player.usesDefaultSelfName { continue }
            let key = player.isMe ? JournalRecordKey.profile : .player(player.id)
            if sync.versions[key.name] == nil { sync.versions[key.name] = .next(after: nil) }
        }
        for session in next.sessions {
            let name = JournalRecordKey.session(session.id).name
            if sync.versions[name] == nil { sync.versions[name] = .next(after: nil) }
        }
        next.sync = sync
        _ = registerLegacyPhotos(in: &next)
        try persist(next)
    }

    func disableSync() throws {
        var next = data
        next.sync?.enabled = false
        try persist(next)
    }

    func version(for key: JournalRecordKey) -> JournalVersion? { data.sync?.versions[key.name] }

    func change(for key: JournalRecordKey) throws -> JournalChange? {
        guard let version = version(for: key) else { return nil }
        if version.deleted { return JournalChange(key: key, version: version, value: nil) }
        let value: JournalRecordValue
        switch key {
        case .playerLink(let key):
            value = .playerLink(data.sharedPlayerLinks?[key])
        case .profile:
            value = .player(Player(id: JournalRecordValue.profileID, name: me.name, isMe: true))
        case .player(let id):
            guard let player = data.players.first(where: { $0.id == id }) else { throw JournalCloudError.invalidRecord }
            value = .player(player)
        case .session(let id):
            guard var session = data.sessions.first(where: { $0.id == id }) else { throw JournalCloudError.invalidRecord }
            remapEntries(in: &session, from: me.id, to: JournalRecordValue.profileID)
            value = .session(session.withoutPhotos)
        case .photo(let sessionID, let photoID):
            guard let photo = data.sessions.first(where: { $0.id == sessionID })?.photos.first(where: { $0.id == photoID })
            else { throw JournalCloudError.invalidRecord }
            value = .photo(photo)
        }
        return JournalChange(key: key, version: version, value: value)
    }

    func merge(_ changes: [JournalChange]) throws {
        guard syncEnabled else { return }
        var next = data
        var updated = false
        // Resolve the parent session, including deletion, before applying attachment records.
        for change in changes.sorted(by: { !$0.key.isPhoto && $1.key.isPhoto }) {
            let key = change.key
            if let version = next.sync?.versions[key.name], version >= change.version { continue }
            guard change.version.deleted == (change.value == nil) else { throw JournalCloudError.invalidRecord }
            switch (key, change.value) {
            case (.profile, .player(let player)) where player.isMe && player.id == JournalRecordValue.profileID:
                var localProfile = me
                localProfile.name = player.name
                put(localProfile, in: &next.players)
            case (.player(let id), .player(let player)) where !player.isMe && player.id == id:
                guard id != me.id && id != JournalRecordValue.profileID else { throw JournalCloudError.invalidRecord }
                put(player, in: &next.players)
            case (.playerLink(let key), .playerLink(let id)):
                guard id != me.id && id != JournalRecordValue.profileID else { throw JournalCloudError.invalidRecord }
                if next.sharedPlayerLinks == nil { next.sharedPlayerLinks = [:] }
                next.sharedPlayerLinks?[key] = id
            case (.session(let id), .session(var session)) where session.id == id:
                remapEntries(in: &session, from: JournalRecordValue.profileID, to: me.id)
                let legacy = session.photos.first
                guard session.photos.count <= 1, legacy.map({ $0.id == id }) ?? true else {
                    throw JournalCloudError.invalidRecord
                }
                session.photos = next.sessions.first(where: { $0.id == id })?.photos ?? []
                if let legacy, next.sync?.versions[JournalRecordKey.photo(sessionID: id, photoID: id).name] == nil {
                    put(legacy, in: &session.photos)
                }
                put(session, in: &next.sessions)
            case (.player(let id), nil):
                guard id != me.id else { throw JournalCloudError.invalidRecord }
                next.players.removeAll { $0.id == id }
            case (.session(let id), nil):
                if let session = next.sessions.first(where: { $0.id == id }) { removeSession(session, in: &next) }
            case (.photo(let sessionID, let photoID), .photo(let photo)) where photo.id == photoID:
                guard photo.isValid(for: sessionID) else { throw JournalCloudError.invalidRecord }
                if next.sync?.versions[JournalRecordKey.session(sessionID).name]?.deleted == true {
                    next.sync?.versions[key.name] = .next(after: change.version, deleted: true)
                    updated = true
                    continue
                }
                guard let index = next.sessions.firstIndex(where: { $0.id == sessionID }) else { continue }
                put(photo, in: &next.sessions[index].photos)
            case (.photo(let sessionID, let photoID), nil):
                if let index = next.sessions.firstIndex(where: { $0.id == sessionID }) {
                    next.sessions[index].photos.removeAll { $0.id == photoID }
                }
            default:
                throw JournalCloudError.invalidRecord
            }
            next.sync?.versions[key.name] = change.version
            updated = true
        }
        let migrated = registerLegacyPhotos(in: &next)
        if updated || migrated {
            for index in next.sessions.indices {
                try SessionPhoto.validate(next.sessions[index].photos, for: next.sessions[index].id)
                next.sessions[index].photos.sort(by: SessionPhoto.precedes)
                clearDeletedCover(in: &next.sessions[index], versions: next.sync?.versions)
            }
            try persist(next)
        }
    }

    private func clearDeletedCover(in session: inout GameSession, versions: [String: JournalVersion]?) {
        guard let id = session.coverPhotoID else { return }
        let key = JournalRecordKey.photo(sessionID: session.id, photoID: id)
        if versions?[key.name]?.deleted == true { session.coverPhotoID = nil }
    }

    private func editedPhotos(_ draft: GameSession, previous: [SessionPhoto], baseline: Set<UUID>?,
                              in journal: inout JournalData) throws -> [SessionPhoto] {
        try SessionPhoto.validate(draft.photos, for: draft.id)
        let savedIDs = Set(previous.map(\.id))
        let initialIDs = baseline ?? savedIDs
        let draftIDs = Set(draft.photos.map(\.id))
        let removed = initialIDs.subtracting(draftIDs)
        var photos = previous.filter { !removed.contains($0.id) }
        var lastPosition = photos.last?.position ?? 0
        for id in removed.intersection(savedIDs) {
            mark(.photo(sessionID: draft.id, photoID: id), deleted: true, in: &journal)
        }
        for var photo in draft.photos where !initialIDs.contains(photo.id) && !savedIDs.contains(photo.id) {
            let key = JournalRecordKey.photo(sessionID: draft.id, photoID: photo.id)
            guard journal.sync?.versions[key.name]?.deleted != true else { continue }
            if photo.id != draft.id {
                lastPosition += 1
                guard lastPosition < Int.max else { throw SessionPhotoError.invalid }
                photo.position = lastPosition
            }
            photos.append(photo)
            mark(key, in: &journal)
        }
        try SessionPhoto.validate(photos, for: draft.id)
        return photos.sorted(by: SessionPhoto.precedes)
    }

    private func removeSession(_ session: GameSession, in journal: inout JournalData) {
        for photo in session.photos {
            mark(.photo(sessionID: session.id, photoID: photo.id), deleted: true, in: &journal)
        }
        journal.sessions.removeAll { $0.id == session.id }
    }

    /// Older journals may already have a session version but no version for the migrated photo.
    private func registerLegacyPhotos(in journal: inout JournalData) -> Bool {
        var migrated = false
        for session in journal.sessions where session.photos.contains(where: { $0.id == session.id }) {
            let key = JournalRecordKey.photo(sessionID: session.id, photoID: session.id)
            guard journal.sync?.versions[key.name] == nil else { continue }
            let sessionVersion = journal.sync?.versions[JournalRecordKey.session(session.id).name]
            journal.sync?.versions[key.name] = sessionVersion ?? .next(after: nil)
            migrated = true
        }
        return migrated
    }

    private func mark(_ key: JournalRecordKey, deleted: Bool = false, in journal: inout JournalData) {
        var sync = journal.sync ?? JournalSyncMetadata()
        sync.versions[key.name] = .next(after: sync.versions[key.name], deleted: deleted)
        journal.sync = sync
    }

    private func remapEntries(in session: inout GameSession, from: UUID, to: UUID) {
        for index in session.entries.indices where session.entries[index].playerID == from {
            session.entries[index].playerID = to
        }
    }

    private func put<Item: Identifiable>(_ item: Item, in items: inout [Item]) {
        if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = item }
        else { items.append(item) }
    }

    private func persist(_ next: JournalData, operation: JournalWriteOperation? = nil) throws {
        guard error == nil else { throw CocoaError(.fileReadCorruptFile) }
        do {
            let encoded = try JSONEncoder().encode(next)
            try encoded.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            if let operation { analytics.captureWriteFailure(operation) }
            throw error
        }
        let wasSyncEnabled = syncEnabled
        data = next
        if syncEnabled != wasSyncEnabled { captureAdoption() }
    }
}
