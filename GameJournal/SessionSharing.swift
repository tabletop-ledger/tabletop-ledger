import CloudKit
import Network
import Observation
import UIKit

enum SessionInvitation: Identifiable {
    case cloud(CKShare.Metadata)
    #if DEBUG && targetEnvironment(simulator)
    case fixture(ReceivedSession)
    #endif

    var id: CKRecord.ID {
        switch self {
        case .cloud(let metadata): metadata.share.recordID
        #if DEBUG && targetEnvironment(simulator)
        case .fixture(let session): CKRecord.ID(recordName: session.id, zoneID: session.zone)
        #endif
        }
    }
}

/// One incoming system link, separate from the account's list of requests.
@MainActor @Observable final class IncomingShareLink {
    var invitation: SessionInvitation?

    func receive(_ metadata: CKShare.Metadata) {
        let next = SessionInvitation.cloud(metadata)
        if invitation?.id != next.id { invitation = next }
    }
}

@MainActor final class SessionSharingAppDelegate: NSObject, UIApplicationDelegate {
    static let inbox = IncomingShareLink()

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let metadata = options.cloudKitShareMetadata { Self.inbox.receive(metadata) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SessionSharingSceneDelegate.self
        return configuration
    }

    func application(_ application: UIApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        Self.inbox.receive(metadata)
    }
}

@MainActor final class SessionSharingSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let metadata = options.cloudKitShareMetadata { SessionSharingAppDelegate.inbox.receive(metadata) }
    }

    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        SessionSharingAppDelegate.inbox.receive(metadata)
    }
}

/// Scoped to one accepted share. The browser observes this same in-memory
/// cache, so pruning also invalidates a photo that is currently full screen.
@MainActor @Observable final class ReceivedGallery {
    private(set) var tokens: [UUID] = []
    private(set) var images: [UUID: Data] = [:]
    private(set) var failed: Set<UUID> = []
    private(set) var attempt = 0

    func update(_ next: [UUID]) {
        guard next != tokens else {
            if !failed.isEmpty { retry() }
            return
        }
        tokens = next
        images = images.filter { next.contains($0.key) }
        retry()
    }

    func retry() {
        failed = []
        attempt += 1
    }

    func finish(_ token: UUID, data: Data?, attempt: Int) {
        guard attempt == self.attempt, tokens.contains(token) else { return }
        if let data { images[token] = data }
        else { failed.insert(token) }
    }

    var available: [SessionPhoto] {
        tokens.enumerated().compactMap { index, token in
            images[token].map { SessionPhoto(id: token, position: index + 1, data: $0) }
        }
    }
}

@MainActor @Observable final class SessionSharing: NSObject, UICloudSharingControllerDelegate {
    private(set) var received: [ReceivedSession] = []
    private var invitations = CloudKitSessionSharing.OwnerInvitations()
    var legacyShares: [UUID: OwnedSessionShare] { invitations.legacy }
    var groups: [UUID: OwnedSessionShare] { invitations.groups }
    private(set) var galleries: [String: ReceivedGallery] = [:]
    private(set) var offline = false
    private(set) var checkedOwned = false
    private var verifiedGuests: [String: GuestConnection] = [:]
    private var verifiedRequests: [String: GuestRequest] = [:]
    private var verifiedAutomatic: [String: AutomaticRequest] = [:]
    private(set) var sending: Set<UUID> = []
    private var pendingDeliveries: [AutomaticTarget]
    private let deliveryURL: URL?
    private var verifiedChoices: Set<String> = []
    private(set) var updatingConnection = false
    var ownerError: String?
    private(set) var updatingRequest = false
    private var reviewedRequests: [PlayerRequest] = []

    var playerRequests: [PlayerRequest] {
        guard checkedOwned, connectionsAvailable else { return [] }
        return reviewedRequests.filter { request in
            inbox.deliveries[request.delivery.address.id] == request.delivery &&
                request.isAvailable(in: invitations) && journal.data.sessions.contains(where: request.matches) &&
                journal.name(request.playerID) == request.player.displayName
        }.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
    }

    var unreadCount: Int { inbox.unreadCount + playerRequests.filter(inbox.isUnread).count + newRecaps.count }

    private let journal: JournalStore
    private let cloud: CloudKitSessionSharing?
    let inbox: SessionInbox
    private let inboxTransport: InboxTransport?
    private let choiceStore: ParticipationStorage?
    private var choices: [String: ParticipationChoice] = [:]
    private var removals: SharedSessionRemovals?
    @ObservationIgnored private var accountID: CKRecord.ID?
    @ObservationIgnored private var accountGeneration = 0
    @ObservationIgnored private var ownerGeneration = 0
    @ObservationIgnored private var receivedGeneration = 0
    @ObservationIgnored private var worker: Task<Void, Never>?

    init(journal: JournalStore, containerID: String?, removalsURL: URL? = nil, choiceStore: ParticipationStorage? = nil,
         inboxTransport: InboxTransport? = nil) {
        self.journal = journal
        let queue = removalsURL?.appendingPathExtension("deliveries")
        deliveryURL = queue
        pendingDeliveries = queue.flatMap { try? JSONDecoder().decode([AutomaticTarget].self, from: Data(contentsOf: $0)) } ?? []
        let cloud = containerID.map(CloudKitSessionSharing.init(containerID:))
        self.cloud = cloud
        self.choiceStore = choiceStore ?? cloud
        self.inboxTransport = inboxTransport ?? cloud
        inbox = SessionInbox(readURL: removalsURL?.appendingPathExtension("opened"))
        if self.inboxTransport == nil { inbox.reset(.signedOut) }
        removals = removalsURL.map(SharedSessionRemovals.init(url:))
    }

    var receivedIDs: Set<String> { Set(received.map(\.id)) }
    var visibleRecaps: [(id: String, recap: SharedSessionRecap)] { received.map { ($0.id, $0.recap) } }
    var isAvailable: Bool { inboxTransport != nil }

    func participation(for session: ReceivedSession, calendar: Calendar) -> SharedParticipation? {
        SharedParticipation(id: session.id, recap: session.recap, answer: choices[session.id],
                            journal: journal.data, calendar: calendar)
    }

    func playerLinks(for session: ReceivedSession) -> SharedPlayerLinks {
        SharedPlayerLinks(id: session.id, recap: session.recap, journal: journal.data)
    }

    func saveLink(_ selection: SharedPlayerSelection, row: Int, in snapshot: ReceivedSession,
                  replacing previous: UUID?) throws {
        guard received.contains(snapshot) else { throw JournalCloudError.conflict }
        let links = playerLinks(for: snapshot)
        guard let key = links.keys[row], links.players[row] == previous else { throw JournalCloudError.conflict }
        if case .existing(let player) = selection,
           links.players.contains(where: { $0.key != row && $0.value == player.id }) {
            throw JournalCloudError.conflict
        }
        try journal.savePlayerLink(selection, for: key)
    }

    func confirmedPlays(calendar: Calendar, in window: Range<Date>? = nil) -> [SharedPlay] {
        received.compactMap { session in
            guard choices[session.id]?.included == true,
                  let participation = participation(for: session, calendar: calendar),
                  participation.isCounted, window?.contains(participation.play.date) != false else { return nil }
            var play = participation.play
            if journal.data.sharedPlayerLinks?.isEmpty == false {
                play.companionIDs = playerLinks(for: session).companions(in: journal.data)
            }
            return play
        }
    }

    private var connectionsAvailable: Bool {
        guard let accountID, !offline, journal.error == nil else { return false }
        return journal.syncAccount == nil ||
            journal.syncAccount == CloudKitSessionSharing.opaqueKey([accountID.recordName])
    }

    var guestConnections: [String: GuestConnection] {
        connectionsAvailable ? verifiedGuests : [:]
    }

    var incomingConnections: [GuestConnection] {
        let links = guestConnections
        var seen: Set<CKRecord.ID> = []
        return received.compactMap { session in
            guard let link = links[session.id], !link.accepted, seen.insert(link.share).inserted else { return nil }
            return link
        }
    }

    // Revalidate against the live roster as well as the last verified share.
    // A removed or replaced entry cannot lend its link to another player.
    var ownerConnections: [OwnerConnection] {
        guard checkedOwned, connectionsAvailable, !updatingConnection, let accountID else { return [] }
        let roster = Set(journal.data.players.filter { !$0.isMe }.map(\.id))
        let links = Dictionary(grouping: invitations.connections, by: \.sessionID)
        return journal.data.sessions.flatMap { session in
            (links[session.id] ?? []).filter {
                $0.nomination.recipient?.isEmpty == false && $0.recipient != accountID &&
                roster.contains($0.playerID) && $0.matches(session)
            }
        }
    }

    var connectionsByPlayer: [UUID: OwnerConnection] {
        OwnerConnection.confirmed(ownerConnections)
    }

    var connectedPlayerIDs: Set<UUID> { Set(connectionsByPlayer.keys) }

    // Dismissing a suggestion is local to its surface. Manual requests
    // always use the current, verified nominations and active requests.
    var connectionCandidates: [OwnerConnection] {
        OwnerConnection.candidates(ownerConnections)
    }

    func candidate(for session: GameSession, guestID: UUID? = nil) -> OwnerConnection? {
        connectionCandidates.first { $0.sessionID == session.id && $0.guestID == guestID }
    }

    // Me lists each verified player/account pair once, using its most
    // recent recap. Older sessions retain their own contextual shortcut.
    var playersToAsk: [OwnerConnection] { latestPerPair(connectionCandidates) }

    var sentConnections: [OwnerConnection] { ownerConnections.filter { $0.state == .pending } }

    private func suggestionKey(_ link: OwnerConnection, sender: CKRecord.ID) -> String {
        link.suggestionKey(container: cloud?.containerID ?? "", sender: sender)
    }

    var inboxSuggestions: [OwnerConnection] {
        guard let accountID else { return [] }
        return latestPerPair(connectionCandidates.filter {
            inbox.canSuggest($0.id, for: suggestionKey($0, sender: accountID))
        })
    }

    func presentedSuggestion(_ link: OwnerConnection) {
        guard let accountID, inboxSuggestions.contains(link) else { return }
        inbox.presented(link.id, for: suggestionKey(link, sender: accountID))
    }

    private func latestPerPair(_ candidates: [OwnerConnection]) -> [OwnerConnection] {
        guard candidates.count > 1 else { return candidates }
        let dates = Dictionary(journal.data.sessions.map { ($0.id, $0.date) }, uniquingKeysWith: max)
        var seen: [UUID: Set<CKRecord.ID>] = [:]
        return candidates.sorted {
            (dates[$0.sessionID] ?? .distantPast) > (dates[$1.sessionID] ?? .distantPast)
        }.filter { seen[$0.playerID, default: []].insert($0.recipient).inserted }
    }

    var requestsToReview: [OwnerConnection] {
        ownerConnections.filter { $0.state == .requested && $0.context != nil }
            .sorted { $0.id.uuidString < $1.id.uuidString }
    }

    var inboxActionCount: Int { unreadCount + incomingConnections.count + requestsToReview.count + pendingAutomatic.count }

    var automaticRequests: [AutomaticRequest] {
        guard connectionsAvailable, !updatingConnection else { return [] }
        return verifiedAutomatic.values.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    var pendingAutomatic: [AutomaticRequest] { automaticRequests.filter { $0.status == .pending } }
    var newRecaps: [ReceivedSession] { received.filter(inbox.isNewRecap) }

    var automaticConnections: [OwnerConnection] {
        connectionsByPlayer.values.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    func automaticStatus(_ link: OwnerConnection) -> AutomaticStatus? {
        guard link.feed != nil, connectionsByPlayer[link.playerID] == link else { return nil }
        return invitations.automatic[link.requestID]
    }

    func answerAutomatic(_ snapshot: AutomaticRequest, accept: Bool) async throws {
        guard let accountID, automaticRequests.contains(snapshot),
              snapshot.status == .pending || (!accept && snapshot.status == .enabled) else {
            throw JournalCloudError.conflict
        }
        #if DEBUG && targetEnvironment(simulator)
        if cloud == nil {
            var next = snapshot
            next.status = accept ? .enabled : .ended
            let updated = accept ? next : nil
            guard let key = verifiedAutomatic.first(where: { $0.value == snapshot })?.key else {
                throw JournalCloudError.conflict
            }
            verifiedAutomatic[key] = updated
            (inboxTransport as? UITestJournal.SyntheticInbox)?.sessions[key]?.automaticRequest = updated
            if let index = received.firstIndex(where: { $0.id == key }) { received[index].automaticRequest = updated }
            return
        }
        #endif
        guard let cloud else { throw JournalCloudError.signedOut }
        try await changeConnection(account: accountID) {
            try await cloud.answerAutomatic(snapshot, accept: accept, account: accountID)
        }
    }

    private var automaticAccount: String? {
        guard let accountID else { return nil }
        return cloud?.automaticAccount(accountID) ?? CloudKitSessionSharing.opaqueKey(["synthetic", accountID.recordName])
    }

    func automaticTargets(in session: GameSession) -> [AutomaticTarget] {
        guard let account = automaticAccount else { return [] }
        let connected = connectionsByPlayer
        return session.entries.compactMap { row in
            guard let link = connected[row.playerID] else { return nil }
            return AutomaticTarget(session: session, link: link, status: invitations.automatic[link.requestID], account: account)
        }
    }

    func needsExplicitInvitation(in session: GameSession) -> Bool {
        let players = Set(session.entries.map(\.playerID))
        return invitations.connections.contains { link in
            players.contains(link.playerID) && link.feed != nil && automaticStatus(link) == nil
        }
    }

    func deliveries(for id: UUID) -> [AutomaticDelivery] {
        invitations.deliveries.filter { $0.target.sessionID == id }.sorted { $0.id < $1.id }
    }

    func unconfirmed(for id: UUID) -> [AutomaticTarget] {
        pendingDeliveries.filter { $0.sessionID == id && $0.account == automaticAccount }
    }

    private func savePendingDeliveries() {
        guard let url = deliveryURL else { return }
        try? JSONEncoder().encode(pendingDeliveries).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func confirmed(_ delivery: AutomaticDelivery) {
        pendingDeliveries.removeAll { $0 == delivery.target }
        savePendingDeliveries()
        if !invitations.deliveries.contains(delivery) { invitations.deliveries.append(delivery) }
    }

    // The journal save always completes first. Failed deliveries are explicit
    // retries from that session, never scans of previously logged games.
    func shareSavedSession(_ id: UUID, with targets: [AutomaticTarget]) {
        guard !targets.isEmpty, let accountID, let account = automaticAccount,
              !sending.contains(id), let session = journal.data.sessions.first(where: { $0.id == id }) else { return }
        let delivered = deliveries(for: id).map(\.target)
        let pinned = targets.filter { $0.sessionID == id && $0.account == account && !delivered.contains($0) }
        guard !pinned.isEmpty else { return }
        for target in pinned where !pendingDeliveries.contains(target) { pendingDeliveries.append(target) }
        savePendingDeliveries()
        let generation = accountGeneration
        sending.insert(id)
        Task {
            defer { if accountGeneration == generation { sending.remove(id) } }
            let verified: CloudKitSessionSharing.OwnerInvitations
            if let cloud {
                do { verified = try await cloud.reconcileOwned(in: journal, account: accountID) }
                catch {
                    if SessionInbox.accountLost(error), matches(accountID, generation: generation) { accountChanged() }
                    return
                }
            } else { verified = invitations }
            let confirmedLinks = OwnerConnection.confirmed(verified.connections)
            for target in pinned {
                guard matches(accountID, generation: generation), journal.data.sessions.contains(session),
                      automaticTargets(in: session).contains(target),
                      let link = connectionsByPlayer[target.playerID], confirmedLinks[target.playerID] == link,
                      verified.automatic[link.requestID] == .enabled else { continue }
                #if DEBUG && targetEnvironment(simulator)
                if cloud == nil {
                    if !simulateDeliveryFailure, !deliveries(for: id).contains(where: { $0.target == target }) {
                        let key = AutomaticDelivery.key(account: account, sessionID: id, guest: link.recipient.recordName)
                        confirmed(AutomaticDelivery(id: key, target: target, shareName: "synthetic",
                                                    guest: link.recipient.recordName, participant: "guest", proposal: UUID()))
                    }
                    continue
                }
                #endif
                guard let cloud else { continue }
                let source = verified.groupSource(for: link)
                do {
                    let receipt = try await cloud.sendAutomatic(target, link: link, groupSource: source,
                                                               journal: journal, account: accountID)
                    guard matches(accountID, generation: generation) else { return }
                    confirmed(receipt)
                } catch {
                    if SessionInbox.accountLost(error), matches(accountID, generation: generation) {
                        accountChanged()
                        return
                    }
                }
            }
            guard matches(accountID, generation: generation), cloud != nil else { return }
            ownerGeneration += 1
            await worker?.value
            await refresh()
        }
    }

    func revokeAutomatic(_ delivery: AutomaticDelivery) async throws {
        guard let accountID, !offline, !updatingConnection, invitations.deliveries.contains(delivery) else {
            throw JournalCloudError.conflict
        }
        #if DEBUG && targetEnvironment(simulator)
        if cloud == nil {
            invitations.deliveries.removeAll { $0 == delivery }
            return
        }
        #endif
        guard let cloud else { throw JournalCloudError.unavailable }
        try await changeConnection(account: accountID) {
            try await cloud.revokeAutomatic(delivery, account: accountID)
        }
    }


    var guestRequests: [GuestRequest] {
        guard connectionsAvailable, !updatingConnection else { return [] }
        let active = verifiedRequests.values.filter { $0.state != .available }
        // One saved player per account on the sender's side. A second
        // eligible recap mustn't offer another request to the same owner.
        let unavailable = Set(active.map(\.scope.owner) + verifiedGuests.values.map(\.root.zoneID.ownerName))
        let eligible = received.compactMap { session -> GuestRequest? in
            guard let request = verifiedRequests[session.id], request.state == .available,
                  !unavailable.contains(request.scope.owner), verifiedChoices.contains(session.id),
                  participation(for: session, calendar: .current)?.isCounted == true else { return nil }
            return request
        }
        return (active + eligible).sorted { $0.context.day > $1.context.day }
    }

    func changeGuestRequest(_ snapshot: GuestRequest, surface: UsageSurface = .recap) async throws {
        try await performChangeGuestRequest(snapshot)
        let action: RequestAction = switch snapshot.state {
        case .available: .requested
        case .pending: .withdrawn
        case .connected: .disconnected
        }
        journal.analytics.capture(.request(.connection, action, surface))
    }

    private func performChangeGuestRequest(_ snapshot: GuestRequest) async throws {
        guard let accountID, guestRequests.contains(snapshot) else { throw JournalCloudError.conflict }
        #if DEBUG && targetEnvironment(simulator)
        if cloud == nil {
            recordGuestChange(snapshot)
            return
        }
        #endif
        guard let cloud else { throw JournalCloudError.signedOut }
        try await changeConnection(account: accountID) {
            try await cloud.changeGuestRequest(snapshot, in: journal, account: accountID)
        }
    }

    private func recordGuestChange(_ snapshot: GuestRequest) {
        guard verifiedRequests[snapshot.id] == snapshot else { return }
        var next = snapshot
        next.intent = snapshot.updatedIntent()
        #if DEBUG && targetEnvironment(simulator)
        (inboxTransport as? UITestJournal.SyntheticInbox)?.sessions[snapshot.id]?.guestRequest = next
        #endif
        verifiedRequests[snapshot.id] = next
        if let index = received.firstIndex(where: { $0.id == snapshot.id }) {
            received[index].guestRequest = next
        }
    }

    enum OwnerAction: Equatable {
        case manage, askFromInbox, dismissSuggestion, automatic(AutomaticAction)

        var fromSuggestion: Bool { self == .askFromInbox || self == .dismissSuggestion }
    }

    func updateConnection(_ snapshot: OwnerConnection, action: OwnerAction = .manage, approve: Bool? = nil, surface: UsageSurface = .recap) async throws {
        try await performUpdateConnection(snapshot, action: action, approve: approve)
        guard action != .dismissSuggestion else { return }
        let result: RequestAction = switch snapshot.state {
        case .available: .requested
        case .pending: .withdrawn
        case .connected: .disconnected
        case .requested: approve == true ? .approved : .declined
        }
        journal.analytics.capture(.request(.connection, result, surface))
    }

    private func performUpdateConnection(_ snapshot: OwnerConnection, action: OwnerAction = .manage, approve: Bool? = nil) async throws {
        guard let accountID, ownerConnections.contains(snapshot), (snapshot.state == .requested) == (approve != nil),
              !action.fromSuggestion || inboxSuggestions.contains(snapshot),
              snapshot.state != .requested || requestsToReview.contains(snapshot),
              snapshot.state != .available || connectionCandidates.contains(snapshot) else {
            throw JournalCloudError.conflict
        }
        if case .automatic = action, connectionsByPlayer[snapshot.playerID] != snapshot {
            throw JournalCloudError.conflict
        }
        let key = suggestionKey(snapshot, sender: accountID)
        #if DEBUG && targetEnvironment(simulator)
        if cloud == nil {
            guard let index = invitations[snapshot]?.connections.firstIndex(of: snapshot) else {
                throw JournalCloudError.conflict
            }
            inbox.handled([key])
            if action == .dismissSuggestion { return }
            var updated = snapshot
            if case .automatic(let command) = action {
                var grant = AutomaticGrant(connection: snapshot.requestID)
                if command == .offer {
                    grant.offer = .init(id: UUID(), url: URL(string: "https://example.invalid")!)
                    grant.shareName = "synthetic-feed"
                }
                updated.nomination.automatic = grant
                invitations.automatic[snapshot.requestID] = command == .offer ? .pending : nil
            } else if approve == true {
                updated.state = .connected
            } else {
                updated.state = snapshot.state == .available ? .pending : .available
                updated.guestRequest = nil
            }
            invitations[snapshot]?.connections[index] = updated
            return
        }
        #endif
        guard let cloud else { throw JournalCloudError.signedOut }
        try await changeConnection(account: accountID) {
            let revision = snapshot.state == .available || approve == true
                ? try await cloud.connectionRevision(account: accountID) : nil
            let latest = try await cloud.reconcileOwned(in: journal, account: accountID)
            // Recheck the nomination, competing requests and any dismissal
            // on another device before acting on an Inbox suggestion.
            let links = latest.connections
            let handled = latest.handledSuggestions.contains(key)
            guard self.accountID == accountID, !offline, links.contains(snapshot),
                  !action.fromSuggestion || !handled,
                  snapshot.state != .available || OwnerConnection.candidates(links).contains(snapshot) else {
                throw JournalCloudError.conflict
            }
            if case .automatic = action, OwnerConnection.confirmed(links)[snapshot.playerID] != snapshot {
                throw JournalCloudError.conflict
            }
            try await cloud.updateConnection(snapshot, groupSource: latest.groupSource(for: snapshot),
                                             in: journal, account: accountID, action: action,
                                             recordSuggestion: snapshot.state == .available && !handled,
                                             approve: approve, revision: revision)
            inbox.handled([key])
        }
    }

    func answerConnection(_ snapshot: GuestConnection, connect: Bool, surface: UsageSurface = .recap) async throws {
        try await performAnswerConnection(snapshot, connect: connect)
        let action: RequestAction = snapshot.accepted ? .disconnected : (connect ? .accepted : .declined)
        journal.analytics.capture(.request(.connection, action, surface))
    }

    private func performAnswerConnection(_ snapshot: GuestConnection, connect: Bool) async throws {
        guard let accountID, !offline, !updatingConnection, guestConnections[snapshot.id] == snapshot,
              snapshot.accepted ? !connect : incomingConnections.contains(snapshot) else { throw JournalCloudError.conflict }
        #if DEBUG && targetEnvironment(simulator)
        if inboxTransport == nil {
            var link = snapshot
            link.accepted = connect
            verifiedGuests[snapshot.id] = connect ? link : nil
            if let index = received.firstIndex(where: { $0.id == snapshot.id }) {
                received[index].connection = verifiedGuests[snapshot.id]
            }
            return
        }
        #endif
        guard let inboxTransport else { throw JournalCloudError.signedOut }
        try await changeConnection(account: accountID) {
            try await inboxTransport.answerConnection(snapshot, connect: connect, account: accountID)
        }
    }

    private func changeConnection(account: CKRecord.ID, perform: () async throws -> Void) async throws {
        let generation = accountGeneration
        updatingConnection = true
        defer { updatingConnection = false }
        var failure: Error?
        do { try await perform() }
        catch { failure = error }
        guard matches(account, generation: generation) else { throw JournalCloudError.accountChanged }
        // A conflict may mean someone already answered or withdrew. Always
        // invalidate the old poll and reload before enabling another action.
        invalidateConnections()
        await worker?.value
        await refresh()
        if let failure { throw failure }
    }

    private func invalidateConnections() {
        ownerGeneration += 1
        receivedGeneration += 1
        checkedOwned = false
        verifiedGuests = [:]
        verifiedRequests = [:]
        verifiedAutomatic = [:]
    }

    func connectivityChanged(connected: Bool) async {
        offline = !connected
        if !connected {
            suspendRefresh()
            inbox.reset(.retry)
        }
        if connected {
            for gallery in galleries.values { gallery.retry() }
            await refresh()
        }
    }

    func movedToBackground() {
        guard inboxTransport != nil else { return }
        suspendRefresh()
        inbox.reset(.checking)
    }

    private func suspendRefresh() {
        worker?.cancel()
        worker = nil
        invalidateConnections()
    }

    func accountChanged() {
        accountGeneration += 1
        worker?.cancel()
        worker = nil
        setAccount(nil)
    }

    func refresh() async {
        guard !offline else { return }
        guard let inboxTransport else {
            #if DEBUG && targetEnvironment(simulator)
            simulatedOwnerRefresh?()
            #endif
            return
        }
        if let worker { await worker.value; return }
        let generation = accountGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            await self.reload(inboxTransport, generation: generation)
            if generation == self.accountGeneration, !Task.isCancelled { self.worker = nil }
        }
        worker = task
        await task.value
    }

    private func reload(_ transport: InboxTransport, generation: Int) async {
        let account: CKRecord.ID
        do {
            account = try await verifiedAccount(transport, generation: generation)
        } catch {
            guard generation == accountGeneration, !Task.isCancelled else { return }
            if SessionInbox.accountLost(error) { setAccount(nil) }
            else {
                invalidateConnections()
                inbox.reset(.retry)
            }
            return
        }
        var checkedReceived = false
        do {
            // First reconcile shares accepted on another device. They should
            // leave Pending without a withdrawal notice.
            checkedReceived = try await refreshReceived(transport, account: account, generation: generation)
            guard matches(account, generation: generation) else { return }
            try await inbox.refresh(using: transport, account: account) { receivedIDs }
            guard matches(account, generation: generation) else { return }
            let ownerRevision = ownerGeneration
            if let cloud {
                let latestOwned = try await cloud.reconcileOwned(in: journal, account: account)
                guard matches(account, generation: generation), ownerRevision == ownerGeneration else { return }
                let active = latestOwned.connections.filter { $0.state != .available }
                inbox.handled(latestOwned.handledSuggestions.union(active.map { suggestionKey($0, sender: account) }))
                if invitations != latestOwned { invitations = latestOwned }
                if !pendingDeliveries.isEmpty {
                    for delivery in latestOwned.deliveries where pendingDeliveries.contains(delivery.target) {
                        confirmed(delivery)
                    }
                }
                checkedOwned = true
            }
            if checkedOwned, connectionsAvailable {
                let deliveries = inbox.deliveries
                do {
                    let latest = try await transport.playerRequests(deliveries, owned: invitations, journal: journal, account: account)
                    if matches(account, generation: generation), ownerRevision == ownerGeneration,
                       inbox.deliveries == deliveries, reviewedRequests != latest {
                        reviewedRequests = latest
                    }
                } catch {
                    if SessionInbox.accountLost(error) { throw error }
                    if matches(account, generation: generation), ownerRevision == ownerGeneration {
                        reviewedRequests = []
                        inbox.failed(error)
                    }
                }
            }
        } catch {
            guard generation == accountGeneration, !Task.isCancelled else { return }
            checkedOwned = false
            // Owner-side reconciliation errors don't revoke an independently
            // verified incoming request. Account loss still clears both sides.
            if !checkedReceived {
                verifiedGuests = [:]
                verifiedRequests = [:]
                verifiedAutomatic = [:]
            }
            if SessionInbox.accountLost(error) { setAccount(nil) }
        }
    }

    private func refreshReceived(_ cloud: InboxTransport, account: CKRecord.ID, generation: Int) async throws -> Bool {
        let revision = receivedGeneration
        do {
            let latest = try await cloud.received(previous: received, account: account)
            if revision == receivedGeneration, matches(account, generation: generation) {
                setReceived(latest)
                await refreshChoices()
                return true
            }
        } catch where CloudKitSessionSharing.accessLost(error) {
            if revision == receivedGeneration, matches(account, generation: generation) { setReceived([]) }
        } catch {
            if revision == receivedGeneration, matches(account, generation: generation) {
                verifiedGuests = [:]
                verifiedRequests = [:]
                verifiedAutomatic = [:]
            }
            // A temporary read error in the shared database need not delay owner removals.
            if SessionInbox.accountLost(error) { throw error }
            try Task.checkCancellation()
        }
        return false
    }

    /// Re-resolve on both review and consent. A sheet may remain up while
    /// the owner withdraws access or the viewer changes accounts.
    func openInvitation(_ item: InboxInvitation, accepting: Bool) async throws -> String? {
        guard accepting else { return try await resolveInvitation(item, accepting: false) }
        return try await trackAcceptance(.inbox) { try await resolveInvitation(item, accepting: true) }
    }

    private func trackAcceptance<T>(_ surface: UsageSurface, perform: () async throws -> T) async throws -> T {
        do {
            let result = try await perform()
            journal.analytics.capture(.inviteAcceptance(surface, nil))
            return result
        } catch {
            if !Task.isCancelled && !(error is CancellationError) {
                journal.analytics.capture(.inviteAcceptance(surface, InviteFailure(error)))
            }
            throw error
        }
    }

    func acceptLink(_ invitation: SessionInvitation) async throws -> String {
        try await trackAcceptance(.inviteLink) { try await accept(invitation) }
    }

    private func resolveInvitation(_ item: InboxInvitation, accepting: Bool) async throws -> String? {
        let generation = accountGeneration
        guard let transport = inboxTransport, let account = accountID, !offline,
              item.address.recipient == account.recordName, inbox.pending.contains(item) else {
            throw JournalCloudError.unavailable
        }
        do {
            let invitation = try await transport.resolve(item, account: account)
            guard matches(account, generation: generation), inbox.pending.contains(item) else {
                throw JournalCloudError.conflict
            }
            inbox.markRead(item.id)
            if !accepting {
                // A second device may already have accepted this exact share.
                guard case .cloud(let metadata) = invitation, metadata.participantStatus == .accepted else { return nil }
            }
            let id = try await accept(invitation, expectedAccount: account)
            guard id == item.recapID, matches(account, generation: generation) else {
                throw JournalCloudError.conflict
            }
            return id
        } catch {
            if matches(account, generation: generation) {
                if SessionInbox.accountLost(error) { accountChanged() }
                else { inbox.failed(error, invitationID: item.id) }
            }
            throw error
        }
    }

    func openRecap(_ item: ReceivedSession) async throws {
        guard !offline, received.contains(item), let transport = inboxTransport, let account = accountID else {
            throw JournalCloudError.unavailable
        }
        let generation = accountGeneration
        do {
            let current = try await transport.verifyRecap(item, account: account)
            guard matches(account, generation: generation), !offline, current.id == item.id,
                  received.contains(item) else { throw JournalCloudError.conflict }
            setVerifiedSession(current)
            if current.feed != nil { inbox.markRead(current.id) }
        } catch {
            if matches(account, generation: generation) {
                if SessionInbox.accountLost(error) { accountChanged() }
                else {
                    if SessionInbox.accessEnded(error), received.contains(item) {
                        receivedGeneration += 1
                        verifiedGuests[item.id] = nil
                        verifiedRequests[item.id] = nil
                        verifiedAutomatic[item.id] = nil
                        updateVisible(received.filter { $0.id != item.id })
                    }
                    inbox.failed(error)
                }
            }
            throw error
        }
    }

    func changeRequest(in session: ReceivedSession, offer: UUID?) async throws {
        guard let transport = inboxTransport, let account = accountID,
              !offline, !updatingRequest, received.contains(session), session.requestChecked,
              session.matchRoute?.address.sender == account.recordName else { throw JournalCloudError.conflict }
        if let offer {
            guard session.canRequest, session.recap.requestRows.values.contains(offer) else { throw JournalCloudError.conflict }
        } else if session.pendingRequest == nil { throw JournalCloudError.conflict }
        updatingRequest = true
        defer { updatingRequest = false }
        let generation = accountGeneration
        do {
            let updated = try await transport.changeRequest(in: session, offer: offer, account: account)
            guard matches(account, generation: generation), received.contains(session),
                  updated.id == session.id, updated.matchRoute == session.matchRoute else {
                throw JournalCloudError.conflict
            }
            setVerifiedSession(updated)
            journal.analytics.capture(.request(.playerMatch, offer == nil ? .withdrawn : .requested, .recap))
        } catch {
            if SessionInbox.accountLost(error), matches(account, generation: generation) { accountChanged() }
            else {
                await worker?.value
                await refresh()
            }
            throw error
        }
    }

    func answerRequest(_ request: PlayerRequest, approve: Bool) async throws {
        guard let transport = inboxTransport, let account = accountID,
              !updatingRequest, playerRequests.contains(request) else { throw JournalCloudError.conflict }
        let generation = accountGeneration
        updatingRequest = true
        defer { updatingRequest = false }
        var failure: Error?
        do { try await transport.answerRequest(request, approve: approve, journal: journal, account: account) }
        catch { failure = error }
        guard matches(account, generation: generation) else { throw JournalCloudError.accountChanged }
        if let failure, SessionInbox.accountLost(failure) {
            accountChanged()
            throw failure
        }
        ownerGeneration += 1
        reviewedRequests = []
        await worker?.value
        await refresh()
        if let failure { throw failure }
        journal.analytics.capture(.request(.playerMatch, approve ? .approved : .declined, .recap))
    }

    func markOpenedLink(_ invitation: SessionInvitation) async {
        guard case .cloud(let metadata) = invitation, let cloud else { return }
        if inbox.status == .checking { await refresh() }
        guard let account = accountID, let item = inbox.pending.first(where: {
            cloud.verifiedID(metadata, address: $0.address, account: account) == $0.recapID
        }) else { return }
        inbox.markRead(item.id)
    }

    func accept(_ invitation: SessionInvitation, expectedAccount: CKRecord.ID? = nil) async throws -> String {
        let session: ReceivedSession
        switch invitation {
        case .cloud(let metadata):
            guard let cloud else { throw JournalCloudError.signedOut }
            let generation = accountGeneration
            let account = try await verifiedAccount(cloud, generation: generation)
            if let expectedAccount, expectedAccount != account { throw JournalCloudError.accountChanged }
            session = try await cloud.accept(metadata, account: account)
            try Task.checkCancellation()
            guard matches(account, generation: generation) else { throw JournalCloudError.accountChanged }
        #if DEBUG && targetEnvironment(simulator)
        case .fixture(let fixture):
            precondition(cloud == nil)
            setAccount(expectedAccount ?? CKRecord.ID(recordName: "synthetic-viewer"))
            session = fixture
        #endif
        }
        try removals?.restoreToView(session.id)
        setVerifiedSession(session)
        await refreshChoices()
        guard receivedIDs.contains(session.id) else { throw JournalCloudError.unavailable }
        return session.id
    }

    #if DEBUG && targetEnvironment(simulator)
    func simulateRefresh(_ sessions: [ReceivedSession], account: CKRecord.ID = CKRecord.ID(recordName: "synthetic-viewer"),
                         confirmed: Set<String> = []) {
        precondition(cloud == nil)
        setAccount(account)
        setReceived(sessions)
        for session in sessions where confirmed.contains(session.id) {
            choices[session.id] = participation(for: session, calendar: .current)?.answer(including: true)
            verifiedChoices.insert(session.id)
        }
    }

    @ObservationIgnored var simulatedOwnerRefresh: (() -> Void)?

    var simulateDeliveryFailure = false
    func simulateAutomatic(_ status: AutomaticStatus, for id: UUID) {
        precondition(cloud == nil)
        invitations.automatic[id] = status
    }

    func simulateOwner(_ sessionID: UUID, photoCount: Int?, connections: [OwnerConnection] = [],
                       group: InvitationGroup? = nil, statuses: [UUID: InvitationStatus] = [:],
                       reservedEntryIDs: Set<UUID> = []) {
        precondition(cloud == nil)
        if accountID == nil { setAccount(CKRecord.ID(recordName: "synthetic-viewer")) }
        if let accountID {
            inbox.handled(Set(connections.filter { $0.state != .available }.map { suggestionKey($0, sender: accountID) }))
        }
        if let group {
            invitations.groups[sessionID] = OwnedSessionShare(
                id: CKRecord.ID(recordName: "synthetic-group"), photoCount: photoCount, connections: connections,
                group: group, invitationStatuses: statuses
            )
        } else {
            invitations.legacy[sessionID] = OwnedSessionShare(
                id: CKRecord.ID(recordName: "synthetic"), photoCount: photoCount, connections: connections,
                reservedEntryIDs: reservedEntryIDs.union(connections.map { $0.nomination.entryID })
            )
        }
        checkedOwned = true
    }
    #endif

    func invitationStatuses(for sessionID: UUID) -> [UUID: InvitationStatus] {
        guard checkedOwned, !offline else { return [:] }
        return groups[sessionID]?.invitationStatuses ?? [:]
    }

    func createInvitations(_ review: InvitationReview) async throws {
        let verified = connectionsByPlayer
        guard review.recap == SharedSessionRecap(session: review.session, playerName: journal.name),
              review.group.guests.starts(with: review.previous?.group?.guests ?? []),
              review.targets.values.allSatisfy({ verified[$0.playerID] == $0 }),
              !review.additions.isEmpty else { throw JournalCloudError.conflict }
        try await saveGroup(review.group, replacing: review.previous, session: review.session,
                            includePhotos: review.includePhotos, targets: review.targets)
        for _ in review.additions { journal.analytics.capture(.inviteCreated) }
    }

    func saveGroup(_ group: InvitationGroup, replacing previous: OwnedSessionShare?, session: GameSession,
                   includePhotos: Bool, targets: [UUID: OwnerConnection] = [:]) async throws {
        guard journal.data.sessions.contains(session), groups[session.id]?.settings == previous?.settings else {
            throw JournalCloudError.conflict
        }
        try group.validate(session: session, ownerID: journal.me.id)
        #if DEBUG && targetEnvironment(simulator)
        if cloud == nil, UITestJournal.simulatesGroupInvitations {
            let count = previous?.photoCount ?? (includePhotos ? session.photos.count : nil)
            var updated = group
            for guest in updated.guests where guest.binding == nil {
                try updated.bind(.init(shareName: guest.id.uuidString, recipientKey: UUID().uuidString), to: guest)
            }
            let current = groups[session.id]
            let retained = current?.connections.filter { link in
                updated.guests.contains { $0.id == link.guestID && $0.suggestion?.id == link.nomination.id }
            } ?? []
            invitations.groups[session.id] = group.guests.isEmpty ? nil : OwnedSessionShare(
                id: CKRecord.ID(recordName: "synthetic-group"), photoCount: count, connections: retained, group: updated,
                invitationStatuses: current?.invitationStatuses.filter { id, _ in updated.guests.contains { $0.id == id } } ?? [:]
            )
            checkedOwned = true
            return
        }
        #endif
        guard let cloud else { throw JournalCloudError.signedOut }
        let generation = accountGeneration
        let account = try await verifiedAccount(cloud, generation: generation)
        guard groups[session.id]?.settings == previous?.settings, journal.error == nil,
              journal.syncAccount == nil || journal.syncAccount == CloudKitSessionSharing.opaqueKey([account.recordName])
        else { throw JournalCloudError.conflict }
        do {
            let result = try await cloud.saveGroup(group, replacing: previous, session: session, targets: targets,
                                                   includePhotos: includePhotos, journal: journal, account: account)
            guard matches(account, generation: generation) else { throw JournalCloudError.accountChanged }
            ownerGeneration += 1
            invitations.groups[session.id] = result
            if result?.connections.isEmpty == false {
                // A group edit verifies participants but has not yet checked
                // their request signals against the other sessions.
                invitations.groups[session.id]?.connections = []
                await worker?.value
                await refresh()
            }
        } catch {
            await refresh()
            throw error
        }
    }

    func invitationURL(for guest: InvitationGroup.Guest, sessionID: UUID) async throws -> URL {
        #if DEBUG && targetEnvironment(simulator)
        if cloud == nil, UITestJournal.simulatesGroupInvitations,
           groups[sessionID]?.group?.guests.contains(guest) == true {
            return URL(string: "https://example.invalid/invite/\(guest.id)")!
        }
        #endif
        guard let cloud else { throw JournalCloudError.signedOut }
        let generation = accountGeneration
        let account = try await verifiedAccount(cloud, generation: generation)
        let url = try await cloud.invitationURL(for: guest, sessionID: sessionID, account: account)
        guard matches(account, generation: generation), groups[sessionID]?.group?.guests.contains(guest) == true else {
            throw JournalCloudError.conflict
        }
        return url
    }

    func setPhotoSharing(for id: UUID, expected: OwnedSessionShare, photos: [SessionPhoto]?) async throws {
        let collection = expected.group == nil
            ? \CloudKitSessionSharing.OwnerInvitations.legacy : \CloudKitSessionSharing.OwnerInvitations.groups
        guard let current = invitations[keyPath: collection][id], current.settings == expected.settings else {
            throw JournalCloudError.conflict
        }
        #if DEBUG && targetEnvironment(simulator)
        if cloud == nil {
            var updated = current
            updated.photoCount = photos?.count
            invitations[keyPath: collection][id] = updated
            return
        }
        #endif
        guard let cloud else { throw JournalCloudError.signedOut }
        let generation = accountGeneration
        let account = try await verifiedAccount(cloud, generation: generation)
        let updated = try await cloud.setPhotoSharing(for: id, expected: expected, photos: photos, in: journal, account: account)
        guard matches(account, generation: generation) else { throw JournalCloudError.accountChanged }
        ownerGeneration += 1
        invitations[keyPath: collection][id] = updated
        if updated.group != nil, !updated.connections.isEmpty {
            invitations[keyPath: collection][id]?.connections = []
            await worker?.value
            await refresh()
        }
    }

    func loadPhotos(for id: String) async {
        guard let cloud, let account = accountID, !offline,
              let root = received.first(where: { $0.id == id })?.rootID, let gallery = galleries[id] else { return }
        let generation = accountGeneration
        let attempt = gallery.attempt
        await withTaskGroup(of: Void.self) { group in
            for token in gallery.tokens where gallery.images[token] == nil {
                group.addTask { @MainActor in
                    let data = try? await cloud.photo(token, root: root, account: account)
                    guard self.matches(account, generation: generation), self.galleries[id] === gallery else { return }
                    gallery.finish(token, data: data, attempt: attempt)
                }
            }
        }
    }

    private func refreshChoices() async {
        let ids = Set(received.compactMap { $0.recap.proposal == nil ? nil : $0.id })
        guard let choiceStore, let accountID, !ids.isEmpty else { return }
        let revision = receivedGeneration
        let generation = accountGeneration
        do {
            let answers = try await choiceStore.choices(for: ids, account: accountID)
            guard revision == receivedGeneration, matches(accountID, generation: generation) else { return }
            verifiedChoices = Set(answers.keys)
            if choices != answers { choices = answers }
            for id in ids where answers[id]?.included != true {
                guard revision == receivedGeneration, matches(accountID, generation: generation) else { return }
                await withdrawUnconfirmedRequest(id, account: accountID)
            }
        } catch {
            if revision == receivedGeneration, matches(accountID, generation: generation) { verifiedChoices = [] }
            // A transient private database failure must not restore a revoked
            // recap or grant credit to a viewer without a known answer.
            if matches(accountID, generation: generation),
               (error as? CKError)?.code == .notAuthenticated || (error as? JournalCloudError) == .accountChanged {
                setAccount(nil)
            }
        }
    }

    func decide(_ participation: SharedParticipation, include: Bool, calendar: Calendar) async throws {
        let id = participation.play.id
        guard let accountID, let session = received.first(where: { $0.id == id }),
              self.participation(for: session, calendar: calendar) == participation else {
            throw JournalCloudError.conflict
        }
        let generation = accountGeneration
        let answer = participation.answer(including: include)
        do {
            try await choiceStore?.saveChoice(answer, for: id, replacing: choices[id], account: accountID)
        } catch {
            await refreshChoices()
            throw error
        }
        guard matches(accountID, generation: generation),
              received.first(where: { $0.id == id })?.recap.proposal?.id == answer.proposalID else {
            throw JournalCloudError.conflict
        }
        receivedGeneration += 1
        if participation.isCounted != include { journal.analytics.capture(.receivedStats(include)) }
        choices[id] = answer
        verifiedChoices.insert(id)
        if !include {
            await withdrawUnconfirmedRequest(id, account: accountID)
            guard matches(accountID, generation: generation) else { throw JournalCloudError.accountChanged }
        }
    }

    // Stopping participation is independent of the signal write. A failed
    // withdrawal retries on verified refresh. A saved link is never removed
    // by a change in stats, nor can a stale choice cancel a newer request.
    private func withdrawUnconfirmedRequest(_ id: String, account: CKRecord.ID) async {
        guard let request = verifiedRequests[id], request.state == .pending, connectionsAvailable else { return }
        do {
            if let cloud {
                try await cloud.changeGuestRequest(request, in: journal, account: account, requireUnconfirmed: true)
            }
            if accountID == account { recordGuestChange(request) }
        } catch {
            if accountID == account, SessionInbox.accountLost(error) { setAccount(nil) }
        }
    }

    func removeFromView(_ id: String) async throws {
        guard let session = received.first(where: { $0.id == id }), removals != nil else {
            throw JournalCloudError.unavailable
        }
        if let participation = participation(for: session, calendar: .current) {
            try await decide(participation, include: false, calendar: .current)
        }
        try removals?.removeFromView(id)
        receivedGeneration += 1
        if verifiedGuests[id]?.accepted != true { verifiedGuests[id] = nil }
        if verifiedRequests[id]?.state != .connected { verifiedRequests[id] = nil }
        updateVisible(received.filter { $0.id != id })
    }

    // Accepting or reopening one recap only verifies that recap's connection.
    private func setVerifiedSession(_ session: ReceivedSession) {
        receivedGeneration += 1
        inbox.accepted([session.id])
        if let link = session.connection, link.matches(session) {
            verifiedGuests[session.id] = link
        } else {
            verifiedGuests[session.id] = nil
        }
        verifiedRequests[session.id] = verifiedRequest(session)
        verifiedAutomatic[session.id] = session.automaticRequest
        updateVisible(received.filter { $0.id != session.id } + [session])
    }

    private func verifiedRequest(_ session: ReceivedSession) -> GuestRequest? {
        guard let accountID, let request = session.guestRequest, request.matches(session, account: accountID),
              request.state == .connected || removals?.contains(session.id) != true else { return nil }
        return request
    }

    private func setReceived(_ sessions: [ReceivedSession]) {
        let unique = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        inbox.accepted(Set(unique.keys))
        // Only a verified refresh can publish requests. Local removal or
        // accepting another invitation must never restore an old prompt.
        let connections = unique.compactMapValues { session -> GuestConnection? in
            guard let link = session.connection, link.matches(session),
                  link.accepted || removals?.contains(session.id) != true else { return nil }
            return link
        }
        if verifiedGuests != connections { verifiedGuests = connections }
        let automatic = unique.compactMapValues(\.automaticRequest)
        if verifiedAutomatic != automatic { verifiedAutomatic = automatic }
        let requests = unique.compactMapValues(verifiedRequest)
        if verifiedRequests != requests { verifiedRequests = requests }
        updateVisible(Array(unique.values))
    }

    private func updateVisible(_ sessions: [ReceivedSession]) {
        let visible = sessions.filter { removals?.contains($0.id) != true }.sorted {
            if $0.recap.day != $1.recap.day { return $0.recap.day > $1.recap.day }
            return $0.id < $1.id
        }
        var remaining = Set(galleries.keys)
        for session in visible {
            guard let tokens = session.recap.photoIDs, !tokens.isEmpty else { continue }
            remaining.remove(session.id)
            if galleries[session.id] == nil { galleries[session.id] = ReceivedGallery() }
            galleries[session.id]?.update(tokens)
        }
        for id in remaining {
            galleries.removeValue(forKey: id)?.update([])
        }
        if received != visible {
            received = visible
            let active = Set(visible.compactMap { $0.recap.proposal == nil ? nil : $0.id })
            choices = choices.filter { active.contains($0.key) }
            verifiedChoices.formIntersection(active)
        }
    }

    private func setAccount(_ account: CKRecord.ID?) {
        guard accountID != account || account == nil else { return }
        accountID = account
        inbox.reset(account == nil ? .signedOut : .checking)
        choices = [:]
        verifiedChoices = []
        ownerGeneration += 1
        invitations = .init()
        sending = []
        reviewedRequests = []
        checkedOwned = false
        setReceived([])
    }

    private func verifiedAccount(_ cloud: InboxTransport, generation: Int) async throws -> CKRecord.ID {
        let account = try await cloud.account()
        try Task.checkCancellation()
        guard generation == accountGeneration else { throw JournalCloudError.accountChanged }
        setAccount(account)
        return account
    }

    private func matches(_ account: CKRecord.ID, generation: Int) -> Bool {
        generation == accountGeneration && accountID == account && !Task.isCancelled
    }

    // Only existing Apple-managed shares use the system participant controls.
    static let managementPermissions: UICloudSharingController.PermissionOptions = [.allowPrivate, .allowReadOnly]

    func controls(for sessionID: UUID) async throws -> UIViewController {
        guard let cloud else { throw JournalCloudError.signedOut }
        let generation = accountGeneration
        let account = try await verifiedAccount(cloud, generation: generation)
        guard let existing = try await cloud.existingShare(for: sessionID, account: account),
              matches(account, generation: generation), existing.recordID == legacyShares[sessionID]?.id,
              CloudKitSessionSharing.hasInvitees(existing) else {
            throw JournalCloudError.unavailable
        }
        let controller = UICloudSharingController(share: existing, container: cloud.container)
        controller.availablePermissions = Self.managementPermissions
        controller.delegate = self
        return controller
    }

    func reportOwnerError(_ error: Error) {
        if (error as? CKError)?.code == .notAuthenticated || (error as? JournalCloudError) == .signedOut {
            ownerError = "Sign in to iCloud in Settings and try again."
        } else if (error as? JournalCloudError) == .conflict {
            ownerError = "The session changed. Check the latest sharing settings and try again."
        } else {
            ownerError = "Check your connection and try again."
        }
    }

    func itemTitle(for controller: UICloudSharingController) -> String? { CloudKitSessionSharing.title }

    func cloudSharingController(_ controller: UICloudSharingController, failedToSaveShareWithError error: Error) {
        reportOwnerError(error)
    }

    func cloudSharingControllerDidSaveShare(_ controller: UICloudSharingController) {
        invalidateConnections()
        Task { await refresh() }
    }

    func cloudSharingControllerDidStopSharing(_ controller: UICloudSharingController) {
        invalidateConnections()
        Task { await refresh() }
    }
}

func sessionSharingConnectivity() -> AsyncStream<Bool> {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { continuation.yield($0.status == .satisfied) }
        continuation.onTermination = { _ in monitor.cancel() }
        monitor.start(queue: DispatchQueue(label: "app.luis.GameJournal.session-sharing"))
    }
}
