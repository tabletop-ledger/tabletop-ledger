import SwiftUI
import PhotosUI
import AVFoundation
import PostHog

struct SessionEditor: View {
    private enum PhotoSource: String { case library, camera }

    @Environment(JournalStore.self) var store
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @Environment(\.dismiss) var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State var session: GameSession
    @State var players: [Player]
    @State private var selectedScoreFormat: ScoreFormat
    @Environment(\.gameCatalog) private var gameCatalog
    @State private var titleSearch = GameTitleSearch()
    @State private var expansionLookup = ExpansionLookup()
    @State private var showingExpansions = false
    @FocusState private var gameNameFocused: Bool
    @State private var expandedEntryID: UUID?
    @State private var showingCategories = false
    @State private var playerToRemove: Entry?
    @State private var subtotalToReveal: SubtotalField?
    @FocusState private var focusedSubtotal: SubtotalField?
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var photoWork: Task<Void, Never>?
    @State private var showCamera = false
    @State private var error: String?
    @State private var discard = false
    @State private var automaticSelection = AutomaticShareSelection()
    @State private var usage = EditorUsage()

    private func finishUsage(discarded: Bool) {
        guard let summary = usage.finish(selected: titleSearch.selectedCatalog, outcome: titleSearch.searchOutcome) else { return }
        store.analytics.capture(summary)
        if discarded {
            store.recordDiscard(of: session, creationSource: creationSource, stage: usage.stage)
        }
    }
    private var isNewSession: Bool {
        !store.data.sessions.contains { $0.id == session.id }
    }

    private let creationSource: SessionCreationSource
    private let onSave: (JournalStore.SavedSession) -> Void
    private let photoBaseline: SessionPhotoBaseline

    init(
        session: GameSession,
        players: [Player],
        creationSource: SessionCreationSource = .manual,
        onSave: @escaping (JournalStore.SavedSession) -> Void = { _ in }
    ) {
        _session = State(initialValue: session)
        _players = State(initialValue: players)
        _selectedScoreFormat = State(initialValue: session.scoreFormat)
        photoBaseline = SessionPhotoBaseline(session)
        self.creationSource = creationSource
        self.onSave = onSave
    }

    var body: some View {
        ScrollViewReader { scroll in
            GeometryReader { area in
                let wide = area.size.width >= 800 && !typeSize.isAccessibilitySize
                let columns = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 32))
                                   : AnyLayout(VStackLayout(spacing: 22))
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        columns {
                            VStack(alignment: .leading, spacing: 22) {
                                section("Game name") {
                                    gameNameField
                                    if !session.game.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        ExpansionRow(session: session) {
                                            finishTitleEntry()
                                            expansionLookup.select(session.bgdb, catalog: gameCatalog)
                                            showingExpansions = true
                                        }
                                        .sheet(isPresented: $showingExpansions, onDismiss: expansionLookup.cancel) {
                                            ExpansionPicker(session: $session, lookup: expansionLookup)
                                        }
                                    }
                                }
                                section("Date") {
                                    DatePicker("Played on", selection: $session.date, displayedComponents: .date)
                                        .datePickerStyle(.compact)
                                }
                                photoSection
                            }
                            .frame(maxWidth: .infinity)
                            VStack(alignment: .leading, spacing: 22) {
                                playersAndScores(scroll: scroll)
                                section("Session enjoyment") { ratingPicker }
                                section("Notes · optional") {
                                    TextField("The highlights, the rivalries, the rematch…", text: $session.notes, axis: .vertical)
                                        .lineLimit(4...8).padding(13).background(fieldBackground)
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                        saveSection
                            .frame(maxWidth: wide ? 420 : .infinity)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .frame(maxWidth: wide ? 1060 : 620)
                    .padding(22)
                    .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("session-editor-scroll")
                .scrollDismissesKeyboard(.interactively)
                .task(id: subtotalToReveal) {
                    if let field = subtotalToReveal {
                        scroll.scrollTo(field, anchor: .center)
                        subtotalToReveal = nil
                    }
                }
            }
        }
        .background(Theme.cream).foregroundStyle(Theme.ink).navigationTitle(isNewSession ? "Log a game" : "Edit session").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .postHogScreenView("Session Editor")
        .onAppear {
            if let event = usage.start(new: isNewSession, source: creationSource) {
                store.analytics.capture(event)
            }
        }
        .onChange(of: session.entries) { old, new in
            usage.stage = old.map { $0.playerID } == new.map { $0.playerID } ? .scoring : .players
        }
        .onChange(of: session.scoreCategories) { usage.stage = .scoring }
        .onChange(of: session.notes) { usage.stage = .review }
        .onChange(of: session.photos) { usage.stage = .review }
        .onChange(of: session.expansions) { old, new in
            usage.stage = .gameLookup
            for item in new where !old.contains(item) {
                store.analytics.capture(.expansionSelected(catalog: item.bgdbID != nil))
            }
        }
        .toolbar(.visible, for: .navigationBar)
        .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Cancel") { discard = true } } }
        .interactiveDismissDisabled()
        .alert("Discard unsaved changes?", isPresented: $discard) {
            Button("Discard changes", role: .destructive) {
                photoWork?.cancel()
                titleSearch.cancel()
                expansionLookup.cancel()
                finishUsage(discarded: true)
                dismiss()
            }
            Button("Keep editing", role: .cancel) {}
        }
        .alert("Couldn’t complete that", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") { error = nil } } message: { Text(error ?? "") }
        .sheet(isPresented: $showCamera) { CameraPicker(completion: cameraFinished) }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            importPhotos(items, source: .library) { item in
                guard let photo = try await item.loadTransferable(type: PreparedSessionPhoto.self) else {
                    throw SessionPhotoError.invalid
                }
                return photo
            }
        }
    }

    private var saveSection: some View {
        let additions = session.photos.filter { !photoBaseline.ids.contains($0.id) }
        let enabled = sharing?.legacyShares[session.id]?.includesPhotos == true || sharing?.groups[session.id]?.includesPhotos == true
        let unknown = sharing?.isAvailable == true && sharing?.checkedOwned == false
        let targets = isNewSession ? sharing?.automaticTargets(in: session) ?? [] : []
        let selected = automaticSelection.selected(targets)
        let existing = sharing?.deliveries(for: session.id) ?? []
        let warn = !isNewSession && !additions.isEmpty && (enabled || unknown)
        return VStack(spacing: 12) {
            if warn { NewSharedPhotosNotice(photos: additions, confirmed: enabled) }
            if isNewSession && sharing?.needsExplicitInvitation(in: session) == true {
                Label("Some sharing permissions couldn’t be verified. Use Invite to session after saving for anyone not listed.",
                      systemImage: "lock").font(.subheadline).foregroundStyle(Theme.forest)
            }
            if !targets.isEmpty {
                InlineRecipients(targets: targets, selection: $automaticSelection)
            } else if !existing.isEmpty {
                let names = existing.map { store.playerLabel($0.target.playerID) }.formatted()
                Label("Edits update the read-only recap for \(names). Remove access from the saved game to stop updates.",
                      systemImage: "arrow.triangle.2.circlepath").font(.subheadline).foregroundStyle(Theme.forest)
            }
            Button { save(sharingWith: selected) } label: {
                Group {
                    if selected.count == 1 {
                        Text("Save & share with 1 player")
                    } else if !selected.isEmpty {
                        Text("Save & share with \(selected.count) players")
                    } else if warn && enabled {
                        if additions.count == 1 { Text("Save and share 1 new photo") }
                        else { Text("Save and share \(additions.count) new photos") }
                    } else {
                        Text("Save session")
                    }
                }
                .modifier(PrimaryButton())
            }
            .disabled(session.game.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                      session.entries.isEmpty || preparingPhotos)
        }
    }

    private var preparingPhotos: Bool { photoWork != nil || !photoItems.isEmpty || showCamera }
    private var remainingPhotoCount: Int { SessionPhoto.limit - session.photos.count }

    private var photoSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SessionGallery(photos: session.photos, coverID: session.coverPhoto?.id) { id in
                session.coverPhotoID = id
            } remove: { id in
                session.removePhoto(id)
            }
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                choosePhotosButton
                Button(action: requestCamera) {
                    photoSourceLabel("Take photo", symbol: "camera", filled: false)
                }
                .disabled(!cameraAvailable)
            }
            .buttonStyle(.plain)
            .disabled(remainingPhotoCount == 0 || preparingPhotos)

            if photoWork != nil { ProgressView("Preparing photos…") }
            if remainingPhotoCount == 0 {
                Text("Photo limit reached (\(SessionPhoto.limit))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Label("Stored in your journal and included in iCloud Sync when it’s on.", systemImage: "lock")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var choosePhotosButton: some View {
        #if DEBUG && targetEnvironment(simulator)
        if UITestJournal.usesSyntheticPhotoSources {
            Button {
                importPhotos(UITestJournal.libraryPhotos(), source: .library, prepare: PreparedSessionPhoto.init(image:))
            } label: {
                photoSourceLabel("Choose photos", symbol: "photo.on.rectangle", filled: true)
            }
        } else {
            nativePhotoPicker
        }
        #else
        nativePhotoPicker
        #endif
    }

    private var nativePhotoPicker: some View {
        PhotosPicker(selection: $photoItems, maxSelectionCount: max(1, remainingPhotoCount),
                     selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current,
                     photoLibrary: .shared()) {
            photoSourceLabel("Choose photos", symbol: "photo.on.rectangle", filled: true)
        }
    }

    private func photoSourceLabel(_ title: LocalizedStringKey, symbol: String, filled: Bool) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(Theme.forest)
            .background(filled ? Theme.sage : .white.opacity(0.35), in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Theme.forest.opacity(filled ? 0.08 : 0.2))
                    .allowsHitTesting(false)
            }
            .opacity(preparingPhotos || remainingPhotoCount == 0 || (!filled && !cameraAvailable) ? 0.55 : 1)
    }

    private func importPhotos<Item>(_ items: [Item], source: PhotoSource,
                                    prepare: @escaping (Item) async throws -> PreparedSessionPhoto) {
        let selection = items.prefix(remainingPhotoCount)
        guard !selection.isEmpty, photoWork == nil else { return }
        photoWork = Task {
            defer { photoWork = nil }
            var added = 0
            var failed = 0
            for item in selection {
                guard !Task.isCancelled else { return }
                do {
                    let photo = try await prepare(item)
                    try Task.checkCancellation()
                    try session.appendPhoto(photo.data)
                    added += 1
                } catch {
                    guard !Task.isCancelled else { return }
                    failed += 1
                }
            }
            if added > 0 {
                PostHogSDK.shared.capture("session_photo_added", properties: ["source": source.rawValue])
            }
            if failed > 0 {
                error = failed == 1 ? "A photo couldn’t be loaded. Try choosing it again."
                    : "Some photos couldn’t be loaded. Try choosing them again."
            }
        }
    }

    private var ratingPicker: some View {
        HStack(spacing: 13) {
            ForEach(1...5, id: \.self) { value in
                Button {
                    session.rating = session.rating == value ? 0 : value
                } label: {
                    Image(systemName: value <= session.rating ? "star.fill" : "star")
                        .font(.system(size: 30))
                        .foregroundStyle(Theme.gold)
                        .frame(minHeight: 44)
                }
                .accessibilityLabel("\(value) stars")
                .accessibilityAddTraits(session.rating == value ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var gameNameField: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("e.g. Everdell", text: Binding(get: { session.game }, set: { value in
                // Only typing starts a title search. Expansion reads require a selected link.
                guard session.game != value else { return }
                session.game = value
                // Trimming a linked title preserves its selection and attribution.
                guard session.bgdb == nil else { return }
                expansionLookup.cancel()
                usage.stage = .gameLookup
                titleSearch.update(value, catalog: gameNameFocused ? gameCatalog : nil)
            }))
                .accessibilityLabel("Game name")
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { finishTitleEntry() }
                .onChange(of: gameNameFocused) { _, focused in
                    if !focused { titleSearch.cancel() }
                }
                .onDisappear { titleSearch.cancel() }
                .focused($gameNameFocused)
                .padding(.trailing, titleSearch.isSearching ? 22 : 0)
                .overlay(alignment: .trailing) {
                    if titleSearch.isSearching {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Theme.forest)
                            .accessibilityLabel("Searching board games")
                            .allowsHitTesting(false)
                    }
                }
                .padding(13)
                .background(.white.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(gameNameFocused ? Theme.forest : Theme.ink.opacity(0.2),
                                      lineWidth: gameNameFocused ? 1.5 : 1)
                        .allowsHitTesting(false)
                }
            if gameNameFocused {
                let titles = GameSession.recentTitles(in: store.data.sessions, matching: session.game)
                if !titles.isEmpty {
                    Label("Recent games", systemImage: "clock")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.forest)
                        .accessibilityAddTraits(.isHeader)
                    GameTitleSuggestions(titles: titles) { selectTitle($0, from: .recent) }
                }
                if !titleSearch.matches.isEmpty {
                    CatalogAttribution()
                    GameTitleSuggestions(titles: titleSearch.matches) { selectTitle($0, from: .catalog) }
                        .onAppear { titleSearch.didShowMatches() }
                } else if let gameCatalog {
                    Group {
                        if gameCatalog.usesBackend {
                            Text("Searches go through Ledger’s server to [The Board Game Database](https://theboardgamedb.com/).")
                        } else {
                            Text("Searches go to [The Board Game Database](https://theboardgamedb.com/).")
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func selectTitle(_ suggestion: GameTitleSuggestion, from list: GameTitleSearch.Selection) {
        usage.stage = .gameLookup
        titleSearch.select(suggestion, from: list, in: &session)
        gameNameFocused = false
        expansionLookup.select(session.bgdb, catalog: gameCatalog)
    }

    private func finishTitleEntry() {
        titleSearch.cancel()
        gameNameFocused = false
    }

    private func playersAndScores(scroll: ScrollViewProxy) -> some View {
        section("Players & scores") {
            if typeSize.isAccessibilitySize {
                scoreFormatPicker.pickerStyle(.menu)
            } else {
                scoreFormatPicker.pickerStyle(.segmented)
            }

            if session.scoreFormat == .breakdown {
                manageCategoriesButton
                VStack(spacing: 8) {
                    ForEach($session.entries) { $entry in breakdownCard($entry) }
                }
            } else {
                ForEach($session.entries) { $entry in singleScoreRow($entry) }
            }

            Text("Scores are optional. Tap a trophy to mark each winner.")
                .font(.caption).foregroundStyle(.secondary)
            PlayerSearchField(players: players, journalPlayers: store.data.players,
                              inGame: Set(session.entries.map(\.playerID)), addPlayer: addPlayer) {
                scroll.scrollTo(PlayerSearchField.scrollID, anchor: .top)
            }
            Text("Select multiple winners for a tie or team victory, or leave all unselected when there’s no recorded winner.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: selectedScoreFormat) { _, format in
            guard format != session.scoreFormat else { return }
            usage.stage = .scoring
            guard validateSubtotals() else {
                selectedScoreFormat = session.scoreFormat
                return
            }
            focusedSubtotal = nil
            session.scoreFormat = format
            PostHogSDK.shared.capture("score_format_changed", properties: ["score_format": format.rawValue])
        }
        .onChange(of: hasBreakdownCards, initial: true) { _, hasCards in
            if hasCards && expandedEntryID == nil {
                expandedEntryID = session.entries.first?.id
            }
        }
        .sheet(isPresented: $showingCategories) { ScoreCategoriesSheet(session: $session) }
        .alert("Remove player?", isPresented: Binding(
            get: { playerToRemove != nil },
            set: { if !$0 { playerToRemove = nil } }
        ), presenting: playerToRemove) { entry in
            Button("Remove player", role: .destructive) {
                session.removeEntry(entry.id)
                PostHogSDK.shared.capture("player_removed_from_session", properties: ["player_count": session.entries.count])
                if expandedEntryID == entry.id { expandedEntryID = nil }
            }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("This removes \(playerName(entry.playerID)) and their scores in both formats from this session.")
        }
    }

    private var hasBreakdownCards: Bool {
        session.scoreFormat == .breakdown && !session.scoreCategories.isEmpty && !session.entries.isEmpty
    }

    private var scoreFormatPicker: some View {
        Picker("Score format", selection: $selectedScoreFormat) {
            Text("Single score").tag(ScoreFormat.single)
            Text("Score breakdown").tag(ScoreFormat.breakdown)
        }
    }

    private var manageCategoriesButton: some View {
        let title: LocalizedStringKey = session.scoreCategories.isEmpty ? "Add score categories" : "Manage categories"
        return Button {
            focusedSubtotal = nil
            showingCategories = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "list.bullet").frame(minWidth: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text("Shared by all players").font(.caption).foregroundStyle(Theme.ink.opacity(0.75))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(true)
            }
            .foregroundStyle(Theme.forest)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(Theme.sage, in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityHint("Shared by all players")
    }

    private var playerHeaderLayout: AnyLayout {
        if typeSize.isAccessibilitySize {
            AnyLayout(VStackLayout(alignment: .trailing, spacing: 12))
        } else {
            AnyLayout(HStackLayout(spacing: 6))
        }
    }

    private func singleScoreRow(_ entry: Binding<Entry>) -> some View {
        let name = playerName(entry.wrappedValue.playerID)
        let fields = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return playerHeaderLayout {
            fields {
                Text(name).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                TextField("Score", text: entry.score)
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
                    .frame(width: typeSize.isAccessibilitySize ? nil : 86)
                    .frame(minHeight: 44)
                    .background(fieldBackground)
                    .accessibilityLabel("Score for \(name)")
            }
            playerActions(entry, name: name)
        }
    }

    private func breakdownCard(_ entry: Binding<Entry>) -> some View {
        let id = entry.wrappedValue.id
        let name = playerName(entry.wrappedValue.playerID)
        let hasCategories = !session.scoreCategories.isEmpty
        let isExpanded = hasCategories && expandedEntryID == id
        let total = session.finalScore(for: entry.wrappedValue)
        let spokenTotal = total ?? String(localized: "No score")
        let shape = RoundedRectangle(cornerRadius: 14)

        return VStack(spacing: 0) {
            playerHeaderLayout {
                let header = breakdownHeader(name: name, total: total, hasCategories: hasCategories, isExpanded: isExpanded)
                if hasCategories {
                    Button {
                        focusedSubtotal = nil
                        expandedEntryID = isExpanded ? nil : id
                    } label: {
                        header.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name)
                    .accessibilityValue(isExpanded ? Text("Expanded, total \(spokenTotal)") : Text("Collapsed, total \(spokenTotal)"))
                } else {
                    header.accessibilityElement(children: .combine)
                }
                playerActions(entry, name: name)
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)

            if isExpanded {
                Divider().padding(.horizontal, 12)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(session.scoreCategories) { category in
                        subtotalRow(entry, category: category, name: name)
                    }
                }
                .padding(.leading, typeSize.isAccessibilitySize ? 14 : 34)
                .padding(.trailing, 14)
                .padding(.vertical, 10)
            }
        }
        .background(.white.opacity(0.52), in: shape)
        .overlay { shape.strokeBorder(Theme.ink.opacity(0.11)).allowsHitTesting(false) }
    }

    private func breakdownHeader(name: String, total: String?, hasCategories: Bool, isExpanded: Bool) -> some View {
        HStack(spacing: 8) {
            if hasCategories {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.forest)
                    .frame(width: 14)
                    .accessibilityHidden(true)
            }
            Text(name).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                Text("Total").font(.caption2).foregroundStyle(Theme.ink.opacity(0.75))
                Text(total ?? "—")
                    .font(.body.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.forest)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .accessibilityLabel(total ?? String(localized: "No score"))
            }
        }
        .frame(minHeight: 52)
    }

    private func subtotalRow(_ entry: Binding<Entry>, category: ScoreCategory, name: String) -> some View {
        let field = SubtotalField(entryID: entry.wrappedValue.id, categoryID: category.id)
        let showsError = entry.wrappedValue.subtotal(for: category.id) == .invalid && focusedSubtotal != field
        let text = Binding(
            get: { entry.wrappedValue.subtotals[category.id, default: ""] },
            set: { entry.wrappedValue.subtotals[category.id] = $0.isEmpty ? nil : $0 }
        )
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 12))
        let shape = RoundedRectangle(cornerRadius: 10)

        return VStack(alignment: .leading, spacing: 4) {
            layout {
                Text(category.name).font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TextField("—", text: text)
                    .font(.subheadline.monospacedDigit())
                    .keyboardType(.numbersAndPunctuation)
                    .submitLabel(.done)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 6)
                    .frame(width: typeSize.isAccessibilitySize ? nil : 66)
                    .frame(minHeight: 44)
                    .background(.white.opacity(0.55), in: shape)
                    .overlay { shape.strokeBorder(showsError ? Theme.rust : Theme.ink.opacity(0.22)).allowsHitTesting(false) }
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { focusedSubtotal = field })
                    .accessibilityLabel("\(category.name) subtotal for \(name)")
                    .accessibilityHint(showsError ? "Enter a whole number" : "")
                    .focused($focusedSubtotal, equals: field)
                    .onSubmit { focusedSubtotal = nil }
            }
            if showsError {
                Text("Enter a whole number.").font(.caption).foregroundStyle(Theme.rust)
            }
        }
        .id(field)
    }

    private func playerActions(_ entry: Binding<Entry>, name: String) -> some View {
        let isWinner = entry.wrappedValue.isWinner
        return HStack(spacing: typeSize.isAccessibilitySize ? 16 : 0) {
            Button {
                entry.wrappedValue.isWinner.toggle()
            } label: {
                Image(systemName: isWinner ? "trophy.fill" : "trophy")
                    .font(.title3)
                    .foregroundStyle(isWinner ? Theme.gold : .secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Winner for \(name)")
            .accessibilityValue(isWinner ? Text("Selected") : Text("Unselected"))

            Button {
                playerToRemove = entry.wrappedValue
            } label: {
                Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Remove \(name)")
        }
        .buttonStyle(.plain)
    }

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.35))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.ink.opacity(0.2)).allowsHitTesting(false) }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func playerName(_ id: UUID) -> String {
        guard let player = players.first(where: { $0.id == id }) else { return "Player" }
        return PlayerSearch.label(for: player, in: players)
    }

    private func addPlayer(_ player: Player) {
        guard session.addPlayer(player.id) else { return }
        let isNewPlayer = !players.contains(where: { $0.id == player.id })
        if isNewPlayer { players.append(player) }
        PostHogSDK.shared.capture("player_added_to_session", properties: ["source": "search", "is_new_player": isNewPlayer, "player_count": session.entries.count])
    }

    private func validateSubtotals() -> Bool {
        guard let field = session.blockingSubtotal else { return true }
        focusedSubtotal = nil
        expandedEntryID = field.entryID
        subtotalToReveal = field
        return false
    }

    private func save(sharingWith targets: [AutomaticTarget]) {
        usage.stage = .review
        guard !preparingPhotos else { return }
        session.game = session.game.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !session.game.isEmpty, !session.entries.isEmpty else { return }
        guard validateSubtotals() else { return }
        let isEdit = store.data.sessions.contains { $0.id == session.id }
        do {
            let sessionPlayers = players.filter { player in session.entries.contains { $0.playerID == player.id } }
            let saved = try store.save(session, players: sessionPlayers, creationSource: creationSource,
                                       gameName: titleSearch.gameNameEntry(for: session.game),
                                       photoBaseline: isEdit ? photoBaseline : nil)
            if isEdit { PostHogSDK.shared.capture("session_saved", properties: [
                "is_edit": isEdit,
                "player_count": session.entries.count,
                "winner_count": session.entries.filter(\.isWinner).count,
                "score_format": session.scoreFormat.rawValue,
                "score_category_count": session.scoreCategories.count,
                "has_photo": !session.photos.isEmpty,
                "has_notes": !session.notes.isEmpty
            ]) }
            PostHogSDK.shared.logger?.info("session saved", attributes: [
                "is_edit": isEdit,
                "player_count": session.entries.count
            ])
            titleSearch.cancel()
            expansionLookup.cancel()
            if !isEdit && !targets.isEmpty { sharing?.shareSavedSession(saved.id, with: targets) }
            finishUsage(discarded: false)
            onSave(saved)
            dismiss()
        } catch {
            self.error = "Your session was not saved. \(error.localizedDescription)"
        }
    }
    private var cameraAvailable: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if UITestJournal.usesSyntheticPhotoSources { return true }
        #endif
        return UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    private func requestCamera() {
        guard cameraAvailable, remainingPhotoCount > 0, !preparingPhotos else { return }
        #if DEBUG && targetEnvironment(simulator)
        if UITestJournal.usesSyntheticPhotoSources {
            cameraFinished(UITestJournal.cameraPhoto(number: session.photos.count + 1))
            return
        }
        #endif
        photoWork = Task {
            defer { photoWork = nil }
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled else { return }
            if granted { showCamera = true }
            else { error = "Camera access is disabled. You can enable it in Settings or choose a photo instead." }
        }
    }

    private func cameraFinished(_ image: UIImage?) {
        showCamera = false
        if let image {
            importPhotos([image], source: .camera, prepare: PreparedSessionPhoto.init(image:))
        }
    }
}

private struct ScoreCategoriesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var session: GameSession
    @State private var newCategoryName = ""
    @State private var categoryToRemove: ScoreCategory?

    var body: some View {
        NavigationStack {
            List {
                ForEach($session.scoreCategories) { $category in
                    HStack {
                        TextField("Category name", text: $category.name)
                            .textInputAutocapitalization(.words)
                        Button(role: .destructive) { categoryToRemove = category } label: {
                            Image(systemName: "minus.circle.fill")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(trimmed(category.name).isEmpty ? Text("Remove unnamed category") : Text("Remove \(category.name)"))
                    }
                }
                HStack {
                    TextField("New category name", text: $newCategoryName)
                        .textInputAutocapitalization(.words)
                        .onSubmit(addCategory)
                    Button("Add", action: addCategory)
                        .frame(minHeight: 44)
                        .buttonStyle(.borderless)
                        .disabled(trimmed(newCategoryName).isEmpty)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.cream)
            .navigationTitle("Score categories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        for index in session.scoreCategories.indices {
                            session.scoreCategories[index].name = trimmed(session.scoreCategories[index].name)
                        }
                        dismiss()
                    }
                    .disabled(session.scoreCategories.contains { trimmed($0.name).isEmpty })
                }
            }
            .alert("Remove category?", isPresented: Binding(
                get: { categoryToRemove != nil },
                set: { if !$0 { categoryToRemove = nil } }
            ), presenting: categoryToRemove) { category in
                Button("Remove category", role: .destructive) { session.removeScoreCategory(category.id) }
                Button("Cancel", role: .cancel) {}
            } message: { category in
                if trimmed(category.name).isEmpty {
                    Text("This removes the unnamed category and its subtotals for every player.")
                } else {
                    Text("This removes \(trimmed(category.name)) and its subtotals for every player.")
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private func trimmed(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func addCategory() {
        let name = trimmed(newCategoryName)
        guard !name.isEmpty else { return }
        session.scoreCategories.append(ScoreCategory(name: name))
        PostHogSDK.shared.capture("score_category_added", properties: ["score_category_count": session.scoreCategories.count])
        newCategoryName = ""
    }
}

private struct GameTitleSuggestions: View {
    let titles: [GameTitleSuggestion]
    let select: (GameTitleSuggestion) -> Void

    var body: some View {
        SuggestionFlow {
            ForEach(titles) { title in
                Button { select(title) } label: {
                    Text(verbatim: title.label)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .frame(minHeight: 44)
                        .background(Theme.sage, in: RoundedRectangle(cornerRadius: 12))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: title.label))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SuggestionFlow: Layout {
    private let spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(availableWidth: proposal.width ?? .infinity, for: subviews)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(availableWidth: bounds.width, for: subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(availableWidth: CGFloat, for subviews: Subviews) -> [CGRect] {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        return subviews.map { view in
            let width = min(availableWidth, view.sizeThatFits(.unspecified).width)
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0 && x + size.width > availableWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            return frame
        }
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    var completion: (UIImage?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController { let picker = UIImagePickerController(); picker.sourceType = .camera; picker.delegate = context.coordinator; return picker }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var completion: (UIImage?) -> Void
        init(completion: @escaping (UIImage?) -> Void) { self.completion = completion }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { completion(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) { completion(info[.originalImage] as? UIImage) }
    }
}
