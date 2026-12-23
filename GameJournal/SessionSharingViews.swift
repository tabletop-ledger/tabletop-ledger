import SwiftUI

struct OwnerSessionSharingRow: View {
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    let session: GameSession
    let invite: () -> Void

    var body: some View {
        let managing = sharing?.legacyShares[session.id] != nil || sharing?.groups[session.id] != nil
        Button(action: invite) {
            SessionSharingRow(title: Text("Invite to session"),
                              detail: managing ? Text("Manage access or invite more people") : Text("Choose players or add a viewer"),
                              icon: "person.badge.plus", emphasizedIcon: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("invite-to-session")
    }
}

struct ShareNameSheet: View {
    @State private var reported = false
    @Environment(JournalStore.self) private var journal
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var editing = false
    @State private var name = ""
    @State private var saveFailed = false
    @FocusState private var nameFocused: Bool
    let continueToPreview: () -> Void

    private var cleanName: String { PlayerSearch.trimmedName(name) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    if editing {
                        Button {
                            nameFocused = false
                            editing = false
                        } label: {
                            circleIcon("chevron.backward")
                        }
                        .accessibilityLabel("Back")
                    } else {
                        Image(systemName: "person.text.rectangle")
                            .font(.system(size: 25, weight: .semibold))
                            .frame(width: 52, height: 52)
                            .background(Theme.sage, in: .rect(cornerRadius: 16))
                            .accessibilityHidden(true)
                    }
                    Spacer()
                    Button {
                        journal.analytics.capture(.prompt(.displayName, .cancel))
                        dismiss()
                    } label: { circleIcon("xmark") }
                        .accessibilityLabel("Cancel")
                        .accessibilityIdentifier("cancel-share-name")
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text(editing ? "Edit display name" : "Your name on recaps")
                        .font(.title.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(editing
                         ? "This updates your profile and the name shown in all your sessions."
                         : "Other players might think “Me” means them. Pick a name they’ll recognize.")
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if editing {
                    TextField("Name or nickname", text: $name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 54)
                        .background(.white.opacity(0.85), in: .rect(cornerRadius: 14))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(Theme.forest.opacity(nameFocused ? 0.8 : 0.25), lineWidth: 2)
                        }
                        .focused($nameFocused)
                        .onAppear { nameFocused = true }
                        .submitLabel(.done)
                        .accessibilityIdentifier("share-display-name")
                    Button(action: save) {
                        Text("Save and preview").modifier(PrimaryButton())
                    }
                    .disabled(cleanName.isEmpty)
                    .opacity(cleanName.isEmpty ? 0.5 : 1)
                } else {
                    VStack(spacing: 8) {
                        Button { editing = true } label: {
                            Text("Change name").modifier(PrimaryButton())
                        }
                        Button {
                            journal.analytics.capture(.prompt(.displayName, .skip))
                            continueToPreview()
                        } label: {
                            Text("Continue without changing")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(.rect)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 26)
            .padding(.bottom, 16)
        }
        .onAppear {
            guard !reported else { return }
            reported = true
            journal.analytics.capture(.prompt(.displayName, .shown))
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Theme.forest)
        .buttonStyle(.plain)
        .presentationBackground(Theme.cream)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(Theme.sheetCornerRadius)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(editing ? 341 : 321)])
        .alert("Couldn’t save your name", isPresented: $saveFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your name hasn’t changed. Please try again.")
        }
    }

    private func circleIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.headline)
            .frame(width: 44, height: 44)
            .background(.white.opacity(0.68), in: Circle())
    }

    private func save() {
        guard !cleanName.isEmpty else { return }
        do {
            try journal.renameMe(cleanName)
            journal.analytics.capture(.prompt(.displayName, .continued))
            continueToPreview()
        } catch {
            saveFailed = true
        }
    }
}

struct LegacyAccessButton: View {
    @Environment(SessionSharing.self) private var sharing
    @State private var presenter = SharePresenter()
    @State private var opening = false
    let sessionID: UUID

    var body: some View {
        Button { opening = true } label: {
            SessionSharingRow(title: Text("Manage access"), detail: Text("Original iCloud invitation"),
                              icon: "person.2")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("manage-session-access")
        .disabled(opening)
        .overlay { if opening { ProgressView().accessibilityLabel("Opening iCloud sharing") } }
        .background(SharePresentationAnchor(presenter: presenter))
        .task(id: opening) {
            guard opening else { return }
            defer { opening = false }
            do {
                let controller = try await sharing.controls(for: sessionID)
                try Task.checkCancellation()
                presenter.present(controller)
            } catch where !Task.isCancelled {
                sharing.reportOwnerError(error)
            } catch { }
        }
    }
}

struct SessionSharingRow: View {
    let title: Text
    var detail: Text? = nil
    let icon: String?
    var emphasizedIcon = false

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(emphasizedIcon ? .white : Theme.forest)
                    .frame(width: 38, height: 38)
                    .background(emphasizedIcon ? Theme.forest : Theme.sage, in: .rect(cornerRadius: 11))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                title.font(.headline).foregroundStyle(Theme.forest)
                if let detail { detail.font(.subheadline).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.forest)
                .accessibilityHidden(true)
        }
        .padding(14)
        .background(.white.opacity(0.64), in: .rect(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(Theme.forest.opacity(0.10))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct SharedRecapCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let recap: SharedSessionRecap
    var linking: RecapLinkControls?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text(recap.game)
                    .font(.title.bold())
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("shared-game")
                SharingLabel(recap.dateLabel, icon: "calendar")
                    .font(.subheadline)
                    .foregroundStyle(Theme.sage)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, linking == nil ? 16 : 20)
            .background(Theme.forest, in: .rect(cornerRadius: linking == nil ? 0 : 20))

            VStack(alignment: .leading, spacing: linking == nil ? 9 : 10) {
                Text("Players & scores").font(.headline).foregroundStyle(Theme.forest).accessibilityAddTraits(.isHeader)
                RecapScores(players: recap.players, categories: recap.breakdown,
                            spacing: linking == nil ? 9 : 10) { index in
                    if let linking {
                        linkedScoreRow(recap.players[index], at: index, linking: linking)
                    } else {
                        scoreRow(recap.players[index], at: index)
                            .accessibilityIdentifier("shared-score-row-\(index)")
                    }
                }
                if recap.winnerCount == 0 { Text("No winner recorded").font(.footnote).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, linking == nil ? 20 : 18)
            .padding(.vertical, linking == nil ? 16 : 18)
        }
        .background(.white.opacity(0.76))
        .clipShape(.rect(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.forest.opacity(0.13))
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func linkedScoreRow(_ player: SharedSessionRecap.PlayerScore, at row: Int,
                                linking: RecapLinkControls) -> some View {
        let name = HStack(spacing: 10) {
            Text("\(row + 1)").font(.footnote.monospacedDigit()).foregroundStyle(Theme.ink.opacity(0.75))
            playerName(player, at: row)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("shared-score-row-\(row)")
        let control = linking.control(row: row, player: player)
        return ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                HStack(spacing: 12) {
                    name.fixedSize()
                    Spacer(minLength: 0)
                    control.fixedSize()
                    score(player).frame(minWidth: 34, alignment: .trailing).fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    name
                    Spacer(minLength: 4)
                    score(player)
                }
                control
            }
        }
        .frame(minHeight: 44)
    }

    private func scoreRow(_ player: SharedSessionRecap.PlayerScore, at index: Int) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))
        return layout {
            playerName(player, at: index).frame(maxWidth: .infinity, alignment: .leading)
            score(player).frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func playerName(_ player: SharedSessionRecap.PlayerScore, at index: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(linking == nil ? "\(index + 1). \(player.displayName)" : player.displayName)
                .font(.body.weight(.medium)).foregroundStyle(Theme.ink)
            if player.isWinner {
                SharingLabel(recap.winnerCount > 1 ? String(localized: "Co-winner") : String(localized: "Winner"), icon: "trophy.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(red: 0.45, green: 0.30, blue: 0.10))
            }
            if recap.proposal?.row == index, linking?.showsYou != true {
                SharingLabel(String(localized: "Suggested for you"), icon: "person.crop.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.forest)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func score(_ player: SharedSessionRecap.PlayerScore) -> some View {
        Text(player.score ?? String(localized: "No score"))
            .font(player.score == nil ? .caption : .title3.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(player.score == nil ? Theme.ink.opacity(0.72) : Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SharingLabel: View {
    let title: String
    let icon: String

    init(_ title: String, icon: String) {
        self.title = title
        self.icon = icon
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(title)
        }
    }
}

struct SharedSessionBadge: View {
    var body: some View {
        Label("Shared", systemImage: "eye")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.forest)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Theme.sage, in: Capsule())
            .accessibilityLabel("Shared, read-only")
    }
}

struct ReceivedSessionView: View {
    @Environment(JournalStore.self) private var journal
    @State private var opened = false
    @State private var editingLink: SharedPlayerLinkView.Target?
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @State private var removing = false
    @State private var confirmsRemoval = false
    @State private var removalFailed = false
    let id: String

    var body: some View {
        Group {
            if let sharing, let session = sharing.received.first(where: { $0.id == id }) {
                let participation = sharing.participation(for: session, calendar: calendar)
                let counted = participation?.isCounted == true
                let links = sharing.playerLinks(for: session)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if session.feed != nil {
                            AutomaticRecapHeader(sharing: sharing, session: session)
                        } else {
                            PlayerRequestHeader(session: session, sharing: sharing)
                        }
                        SharedRecapCard(recap: session.recap, linking: RecapLinkControls(
                            links: links, roster: journal.data.players, showsYou: counted || session.matchApproved
                        ) { row in
                            editingLink = .init(session: session, row: row, previous: links.players[row])
                        })
                        .onAppear {
                            guard !opened else { return }
                            opened = true
                            journal.analytics.capture(.receivedRecapOpened)
                            journal.analytics.capture(.sessionOpened(.sharedRecap))
                        }
                        if let link = sharing.incomingConnections.first(where: { $0.id == id }) {
                            GuestConnectionPrompt(sharing: sharing, link: link)
                        } else if let request = sharing.guestRequests.first(where: { $0.id == id }) {
                            GuestRequestControl(sharing: sharing, request: request)
                        }
                        GuestRequestStatus(session: session, sharing: sharing)
                        if let participation {
                            ParticipationCard(participation: participation, sharing: sharing, approved: session.matchApproved)
                                .id(participation.proposal.id)
                        }
                        if !links.keys.isEmpty {
                            Label {
                                if counted {
                                    Text("Only you can see your links. Each linked player counts once in Most played with.")
                                } else if session.matchRoute != nil {
                                    Text("Only you can see your links to saved players.")
                                } else {
                                    Text("Your links are private. View-only sessions don’t count in your stats.")
                                }
                            } icon: {
                                Image(systemName: "lock").foregroundStyle(Theme.forest)
                            }
                            .font(.subheadline)
                            .foregroundStyle(Theme.ink.opacity(0.75))
                            .padding(.horizontal, 4)
                        } else if session.recap.rowIDs == nil {
                            Text("Player links will be available when the owner refreshes this recap in an updated app.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let gallery = sharing.galleries[id] {
                            ReceivedGalleryView(gallery: gallery, offline: sharing.offline)
                                .padding(.top, 6)
                                .task(id: gallery.attempt) { await sharing.loadPhotos(for: id) }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, 20)
                }
                .sheet(item: $editingLink) { target in
                    SharedPlayerLinkView(target: target, sharing: sharing)
                }
                .onChange(of: session) { _, _ in editingLink = nil }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("Shared session actions", systemImage: "ellipsis") {
                            Button("Remove from my view", systemImage: "trash", role: .destructive) { confirmsRemoval = true }
                        }
                        .disabled(removing)
                        .accessibilityIdentifier("shared-session-actions")
                    }
                }
            } else {
                ContentUnavailableView("Session unavailable", systemImage: "eye.slash")
            }
        }
        .background(Theme.cream)
        .navigationTitle("Shared session")
        .toolbar(UIDevice.current.userInterfaceIdiom == .pad ? .visible : .hidden, for: .tabBar)
        .onChange(of: sharing?.receivedIDs.contains(id), initial: true) { _, available in
            if available == false { dismiss() }
        }
        .navigationBarTitleDisplayMode(.inline)
        .alert("Remove shared session?", isPresented: $confirmsRemoval) {
            Button("Cancel", role: .cancel) { }
            Button("Remove", role: .destructive) {
                removing = true
                Task {
                    defer { removing = false }
                    do { try await sharing?.removeFromView(id) }
                    catch { removalFailed = true }
                }
            }
        } message: {
            Text("This hides the recap on this device and stops counting it in your stats. Your logged sessions and the owner’s session stay unchanged.")
        }
        .alert("Couldn’t remove shared session", isPresented: $removalFailed) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Check your connection and try again.")
        }
    }
}

private struct ParticipationCard: View {
    @Environment(\.calendar) private var calendar
    let participation: SharedParticipation
    let sharing: SessionSharing
    let approved: Bool
    @State private var reviewing = false
    @State private var duplicate: SharedParticipation?
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if participation.isCounted {
                Label("Counted in your stats", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                Text("You played as \(participation.player.displayName) (player \(participation.proposal.row + 1)). Your stats follow the owner’s updates.")
                    .font(.subheadline)
                statsAction("Stop counting in my stats", icon: "minus.circle",
                            hint: "You can still view this recap.", identifier: "stop-counting") {
                    save(participation, include: false)
                }
            } else if participation.choice?.included == false && !reviewing {
                Label("View only", systemImage: "eye").font(.headline)
                Text("This session doesn’t count in your stats.").font(.subheadline)
                statsAction(approved ? "Review stats choice" : "Review suggested player", icon: "person.text.rectangle",
                            hint: "Your stats won’t change until you confirm.", identifier: "review-player") {
                    reviewing = true
                }
            } else {
                if approved {
                    Label("Match approved", systemImage: "checkmark.circle.fill")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    Text("Your stats haven’t changed. Only you can see your choice.")
                        .font(.subheadline).foregroundStyle(Theme.ink.opacity(0.86))
                } else {
                    Text("Did you play as \(participation.player.displayName)?")
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    let row = participation.proposal.row + 1
                    let score = participation.player.score.map { String(localized: "Score \($0)") } ?? String(localized: "No score")
                    Text("Player \(row) · \(score) · \(participation.play.resultLabel)")
                        .font(.subheadline.weight(.medium))
                    Text("Your stats won’t change unless you confirm. Your choice stays private.")
                        .font(.subheadline)
                }
                if !participation.matches.isEmpty {
                    Label("You logged the same game that day.", systemImage: "exclamationmark.triangle")
                        .font(.subheadline.weight(.semibold))
                }
                Button {
                    if participation.matches.isEmpty { save(participation, include: true) }
                    else { duplicate = participation }
                } label: {
                    Text("Count in my stats").modifier(PrimaryButton())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("count-shared-session")
                Button(approved ? "Don’t count" : "Keep view only") { save(participation, include: false) }
                    .font(approved ? .headline : .body)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("decline-participation")
            }
            if saving { ProgressView("Saving…") }
        }
        .disabled(saving)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Theme.forest)
        .padding(16)
        .background(Theme.sage.opacity(0.76), in: .rect(cornerRadius: 18))
        .alert("Already logged this game?", isPresented: Binding(
            get: { duplicate != nil }, set: { if !$0 { duplicate = nil } }
        ), presenting: duplicate) { snapshot in
            Button("Count both") { save(snapshot, include: true) }
            Button("Keep view only", role: .cancel) { save(snapshot, include: false) }
        } message: { snapshot in
            Text("You logged \(snapshot.play.game) on the same day. Count both only if these were separate plays. Your logged session stays unchanged.")
        }
        .alert("Couldn’t save your choice", isPresented: $failed) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Check the latest recap and your connection, then try again.")
        }
    }

    private func statsAction(_ title: LocalizedStringKey, icon: String, hint: LocalizedStringKey,
                             identifier: String, action: @escaping () -> Void) -> some View {
        let accent = participation.isCounted ? Color(red: 0.65, green: 0.15, blue: 0.16) : Theme.forest
        let fill = participation.isCounted ? Color(red: 1, green: 0.95, blue: 0.93) : Color.white.opacity(0.35)
        let shape = RoundedRectangle(cornerRadius: 14)

        return VStack(spacing: 8) {
            Button(action: action) {
                // An inline symbol lets each line of the title center independently as it wraps.
                Text("\(Image(systemName: icon))  \(Text(title))")
                    .font(.headline)
                    .foregroundStyle(accent)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(fill, in: shape)
                    .overlay { shape.strokeBorder(accent, lineWidth: 1.5) }
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityHint(hint)
            .accessibilityIdentifier(identifier)
            Text(hint)
                .font(.footnote)
                .foregroundStyle(Theme.ink.opacity(0.8))
                .accessibilityHidden(true)
        }
        .multilineTextAlignment(.center)
        .padding(.top, 4)
    }

    private func save(_ snapshot: SharedParticipation, include: Bool) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await sharing.decide(snapshot, include: include, calendar: calendar)
                reviewing = false
            } catch {
                failed = true
            }
        }
    }
}

/// Reuse each screen's existing winner, score and linking controls in both layouts.
struct RecapScores<Row: View>: View {
    typealias Category = SharedSessionRecap.Category
    @Environment(\.dynamicTypeSize) private var typeSize
    let players: [SharedSessionRecap.PlayerScore]
    let categories: [Category]?
    let spacing: CGFloat
    @ViewBuilder let row: (Int) -> Row

    var body: some View {
        if let categories, !categories.isEmpty, !players.isEmpty,
           categories.allSatisfy({ $0.points.count == players.count }) {
            VStack(alignment: .leading, spacing: spacing) {
                if typeSize.isAccessibilitySize {
                    summaries(details: categories)
                } else {
                    ViewThatFits(in: .horizontal) {
                        VStack(alignment: .leading, spacing: spacing) {
                            summaries(details: [])
                            Divider()
                            Text("Score breakdown").font(.headline).foregroundStyle(Theme.forest)
                                .accessibilityAddTraits(.isHeader)
                            table(categories)
                        }
                        summaries(details: categories)
                    }
                }
                if categories.contains(where: { $0.points.contains(nil) }) {
                    Text("—  No score entered").font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            summaries(details: [])
        }
    }

    private func summaries(details: [Category]) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(players.indices, id: \.self) { index in
                if index > 0 { Divider().accessibilityHidden(true) }
                row(index)
                if !details.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(details.indices, id: \.self) { offset in
                            let category = details[offset]
                            HStack(alignment: .firstTextBaseline) {
                                Text(verbatim: category.name).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                Text(category.points[index].map(String.init) ?? "—").monospacedDigit()
                                    .layoutPriority(1)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(label(index, category.name, category.points[index].map(String.init)))
                        }
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    private func label(_ index: Int, _ category: String, _ score: String?) -> Text {
        Text(verbatim: [players[index].displayName, category, score ?? String(localized: "No score entered")]
            .joined(separator: ", "))
    }

    private func table(_ categories: [Category]) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 10) {
            GridRow {
                Text("Category").gridColumnAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(players.indices, id: \.self) { index in
                    Text(verbatim: players[index].displayName)
                }
            }
            .fontWeight(.semibold).foregroundStyle(Theme.forest)
            ForEach(categories.indices, id: \.self) { offset in
                let category = categories[offset]
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    Text(verbatim: category.name)
                    ForEach(players.indices, id: \.self) { index in
                        let value = category.points[index].map(String.init)
                        Text(value ?? "—").accessibilityLabel(label(index, category.name, value))
                    }
                }
            }
            Divider().overlay(Theme.forest).gridCellUnsizedAxes(.horizontal)
            GridRow {
                Text("Total")
                ForEach(players.indices, id: \.self) { index in
                    let value = players[index].score
                    Text(value ?? "—").accessibilityLabel(label(index, String(localized: "Total"), value))
                }
            }
            .font(.headline).foregroundStyle(Theme.forest)
        }
        .font(.subheadline).monospacedDigit()
    }
}
