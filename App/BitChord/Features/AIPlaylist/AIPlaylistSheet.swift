import BitChordCore
import PlaybackQueue
import SwiftUI

/// Describe a playlist in your own words; the connected AI suggests the songs, they are matched on
/// YouTube Music, and the result is a draft to listen to and edit (rename it, drop or reorder
/// songs) before it is saved to the library. Saving opens the new playlist.
struct AIPlaylistSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var accounts = AIPlaylistAccounts.shared
    @State private var prompt = ""
    @AppStorage("ai_playlist_by_minutes") private var byMinutes = false
    @AppStorage("ai_playlist_song_count") private var songCount = 25
    @AppStorage("ai_playlist_minutes") private var minutes = 60
    @AppStorage("ai_playlist_use_taste") private var useTaste = true
    @State private var privacy: PlaylistPrivacy = .private
    @State private var phase: Phase?
    @State private var startedAt = Date()
    @State private var failure: String?
    /// The tries that failed on the way, kept for the failure message.
    @State private var failedTries: [String] = []
    @State private var draft: Draft?
    @State private var saving = false
    @State private var saveFailed = false
    @State private var confirmingDiscard = false
    @State private var editMode: EditMode = .inactive
    @State private var job: Task<Void, Never>?
    @FocusState private var numberFocused: Bool

    /// Where a request stands, shown step by step.
    enum Phase: Equatable {
        case readingTaste
        case working(AIPlaylistProgress)
    }

    /// A playlist the AI made, not saved yet: the listener can rename it, drop and reorder songs.
    struct Draft {
        var title: String
        var description: String
        var songs: [Song]
        var missed: Int
        var madeBy: AIPlaylistAttempt
    }

    private var size: AIPlaylistSize {
        byMinutes ? .minutes(min(max(minutes, 5), AIPlaylistSize.maxMinutes)) : .songs(min(max(songCount, 1), AIPlaylistSize.maxSongs))
    }
    private var working: Bool { phase != nil }

    var body: some View {
        NavigationStack {
            Form {
                if draft != nil {
                    draftSections
                } else if let provider = accounts.active {
                    if let phase {
                        progressSection(phase)
                    }
                    requestSections(provider)
                } else {
                    Section {
                        Text(L10n.aiPlaylistConnectPrompt)
                        NavigationLink(L10n.aiPlaylistConnect) { AIPlaylistAccountsScreen() }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .environment(\.editMode, $editMode)
            .navigationTitle(L10n.aiPlaylistTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .confirmationDialog(L10n.aiDiscardTitle, isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button(L10n.aiDiscard, role: .destructive) { dismiss() }
                Button(L10n.aiKeepEditing, role: .cancel) {}
            }
        }
        // An unsaved draft or a request in flight isn't thrown away by a stray swipe.
        .interactiveDismissDisabled(working || draft != nil)
        .onDisappear { job?.cancel() }
        // Keeps what Automatic knows of each key's models current, without making a request wait.
        .task { await accounts.refreshModelLists() }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(draft == nil ? L10n.cancel : L10n.close) {
                if draft != nil {
                    confirmingDiscard = true
                } else {
                    job?.cancel()
                    dismiss()
                }
            }
        }
        if draft != nil {
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView()
                } else {
                    Button(L10n.aiSave) { save() }
                        .fontWeight(.semibold)
                        .disabled(draft?.songs.isEmpty ?? true)
                }
            }
        } else if accounts.active != nil, !working {
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.aiPlaylistCreate) { start() }
                    .fontWeight(.semibold)
                    .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button(L10n.done) { numberFocused = false }
        }
    }

    // MARK: Asking

    @ViewBuilder
    private func requestSections(_ provider: AIProvider) -> some View {
        Section {
            TextField(L10n.aiPlaylistPromptPlaceholder, text: $prompt, axis: .vertical)
                .lineLimit(3...8)
        } header: {
            Text(L10n.aiPlaylistPromptHeader)
        } footer: {
            if let failure {
                VStack(alignment: .leading, spacing: 4) {
                    Text(failure).foregroundStyle(.red)
                    if failedTries.count > 1 {
                        Text(L10n.aiTriesFailed(failedTries.joined(separator: "\n")))
                    }
                }
            }
        }
        .disabled(working)

        Section {
            Picker(L10n.aiPlaylistLength, selection: $byMinutes) {
                Text(L10n.aiPlaylistBySongs).tag(false)
                Text(L10n.aiPlaylistByTime).tag(true)
            }
            .pickerStyle(.segmented)
            if byMinutes {
                AINumberField(value: $minutes, range: 5...AIPlaylistSize.maxMinutes, step: 5, focus: $numberFocused) { value in
                    value >= 60 ? L10n.aiPlaylistMinutesUnitLong(Self.durationLabel(minutes: value)) : L10n.aiPlaylistMinutesUnit
                }
            } else {
                AINumberField(value: $songCount, range: 1...AIPlaylistSize.maxSongs, step: 1, focus: $numberFocused) { _ in
                    L10n.aiPlaylistSongsUnit
                }
            }
        } footer: {
            if size.isLarge {
                Label(L10n.aiPlaylistLargeWarning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                Text(L10n.aiPlaylistSizeFooter(AIPlaylistSize.maxSongs))
            }
        }
        .disabled(working)

        Section {
            Toggle(L10n.aiPlaylistUseTaste, isOn: $useTaste)
        } footer: {
            Text(L10n.aiPlaylistUseTasteFooter(provider.shortName))
        }
        .disabled(working)

        Section {
            if accounts.connected.count > 1 {
                Picker(L10n.aiPlaylistProviderFirst, selection: Binding(get: { provider }, set: { accounts.select($0) })) {
                    ForEach(AIProvider.allCases.filter { accounts.isConnected($0) }) { option in
                        Text(option.shortName).tag(option)
                    }
                }
            }
            Picker(L10n.whoCanSeeIt, selection: $privacy) {
                ForEach(PlaylistPrivacy.allCases, id: \.self) { option in
                    Text(option.label).tag(option)
                }
            }
            NavigationLink(L10n.aiAccountsTitle) { AIPlaylistAccountsScreen() }
        } footer: {
            Text(modelFooter(provider))
        }
        .disabled(working)
    }

    /// Which model starts, and what happens if it can't answer.
    private func modelFooter(_ provider: AIProvider) -> String {
        let model = accounts.model(for: provider)
        let start = accounts.isAutomaticModel(provider) ? L10n.aiModelStartsAutomatic(model) : L10n.aiModelStartsChosen(model)
        let others = accounts.connected.count > 1
        let then = !accounts.autoRetry ? L10n.aiThenStop : others ? L10n.aiThenOtherModelsAndAis : L10n.aiThenOtherModels
        return "\(start) \(then)"
    }

    /// The steps of a request, each ticked off as it finishes, with counts, the model at work, any
    /// try that failed on the way, and the time taken so far, so a long answer reads as work under
    /// way rather than a hang.
    private func progressSection(_ phase: Phase) -> some View {
        Section {
            if useTaste {
                AIStepRow(title: L10n.aiStepTaste, state: phase == .readingTaste ? .active : .done, detail: nil)
            }
            switch phase {
            case .readingTaste:
                AIStepRow(title: L10n.aiStepAsking(accounts.active?.shortName ?? "AI"), state: .pending, detail: nil)
                AIStepRow(title: L10n.aiStepMatching, state: .pending, detail: nil)
            case .working(let progress):
                ForEach(progress.failures, id: \.self) { failed in
                    Label(L10n.aiTryFailed(failed), systemImage: "arrow.uturn.forward.circle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                AIStepRow(title: L10n.aiStepAsking(progress.attempt.provider.shortName),
                          state: progress.writing ? .active : .done,
                          detail: askingDetail(progress))
                AIStepRow(title: L10n.aiStepMatching,
                          state: progress.found >= progress.wanted ? .done : (progress.checked > 0 || !progress.writing) ? .active : .pending,
                          detail: progress.checked > 0 ? L10n.aiStepFound(progress.found, progress.wanted, progress.checked) : nil)
            }
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Self.fraction(phase))
                    .animation(.easeInOut(duration: 0.3), value: Self.fraction(phase))
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    HStack(alignment: .firstTextBaseline) {
                        Text(L10n.aiElapsed(Self.clock(context.date.timeIntervalSince(startedAt))))
                            .monospacedDigit()
                        Spacer()
                        if case .working(let progress) = phase, progress.writing, progress.named == 0 {
                            Text(L10n.aiThinkingHint).multilineTextAlignment(.trailing)
                        } else if size.isLarge {
                            Text(L10n.aiSlowHint).multilineTextAlignment(.trailing)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            Button(L10n.cancel, role: .destructive) {
                job?.cancel()
            }
        } header: {
            HStack {
                Text(L10n.aiProgressHeader)
                Spacer()
                InfoButton(title: L10n.aiProgressInfoTitle, summary: L10n.aiProgressInfoSummary, details: L10n.aiProgressInfoDetails)
                    .textCase(nil)
            }
        }
    }

    private func askingDetail(_ progress: AIPlaylistProgress) -> String {
        let status: String
        if progress.writing {
            status = progress.named == 0 ? L10n.aiStepThinking : L10n.aiStepWritten(min(progress.named, progress.asked), progress.asked)
        } else {
            status = L10n.aiStepWrittenAll(progress.named)
        }
        let model = progress.planned > 1 ? L10n.aiStepModelTry(progress.attempt.model, progress.number, progress.planned) : progress.attempt.model
        return "\(status)\n\(model)"
    }

    static func fraction(_ phase: Phase) -> Double {
        switch phase {
        case .readingTaste: return 0.02
        case .working(let progress): return progress.fraction
        }
    }

    private func start() {
        numberFocused = false
        let plan = accounts.plan()
        var keys: [AIProvider: String] = [:]
        for provider in Set(plan.map(\.provider)) {
            if let key = accounts.key(for: provider) { keys[provider] = key }
        }
        guard let first = plan.first, keys[first.provider] != nil else {
            failure = AIPlaylistError.noKey(accounts.active ?? .gemini).localizedDescription
            return
        }
        let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let size = size
        let fast = accounts.fastAnswers
        let builder = AIPlaylistBuilder(repository: app.repository)
        let useTaste = useTaste
        let app = app
        failure = nil
        failedTries = []
        startedAt = Date()
        phase = useTaste ? .readingTaste : .working(AIPlaylistProgress(attempt: first, number: 1, planned: plan.count,
                                                                         asked: size.songsToAsk, wanted: size.songsWanted))
        TrackLog.i("AIPlaylist", "request: \(size), taste \(useTaste ? "on" : "off"), quick thinking \(fast ? "on" : "off"); "
                   + "plan: \(plan.map(\.label).joined(separator: " → "))", about: nil)
        job = Task {
            do {
                var taste: AITasteProfile?
                if useTaste {
                    // The profile is a nicety: never worth holding the request for.
                    taste = await withDeadline(.seconds(10)) { await AITasteReader.read(app: app) }
                    if taste == nil { TrackLog.w("AIPlaylist", "listening profile took too long; asking without it", about: nil) }
                }
                try Task.checkCancellation()
                let outcome = try await builder.build(prompt: request, size: size, taste: taste, plan: plan, keys: keys,
                                                      fast: fast) { step in
                    await MainActor.run {
                        guard !Task.isCancelled else { return }
                        phase = .working(step)
                        failedTries = step.failures
                    }
                }
                try Task.checkCancellation()
                let title = outcome.draft.title.isEmpty ? String(request.prefix(60)) : outcome.draft.title
                draft = Draft(title: title, description: outcome.draft.description, songs: outcome.songs,
                              missed: outcome.missed.count, madeBy: outcome.attempt)
                TrackLog.i("AIPlaylist", "draft ready: \(outcome.songs.count) songs from \(outcome.attempt.label) "
                           + "in \(Int(Date().timeIntervalSince(startedAt)))s", about: nil)
            } catch is CancellationError {
                TrackLog.i("AIPlaylist", "request cancelled after \(Int(Date().timeIntervalSince(startedAt)))s", about: nil)
            } catch {
                if Task.isCancelled {
                    TrackLog.i("AIPlaylist", "request cancelled after \(Int(Date().timeIntervalSince(startedAt)))s", about: nil)
                } else {
                    TrackLog.w("AIPlaylist", "request failed", error: error, about: nil)
                    failure = L10n.aiPlaylistFailed(error.localizedDescription)
                }
            }
            phase = nil
        }
    }

    // MARK: The draft

    @ViewBuilder
    private var draftSections: some View {
        if let draft {
            Section {
                TextField(L10n.aiPlaylistName, text: Binding(get: { self.draft?.title ?? "" }, set: { self.draft?.title = $0 }))
                    .font(.headline)
                    .submitLabel(.done)
                if !draft.description.isEmpty {
                    Text(draft.description).font(.subheadline).foregroundStyle(.secondary)
                }
                Text(L10n.aiPlaylistSummary(draft.songs.count, Self.durationLabel(seconds: Self.totalSeconds(draft.songs))))
                    .font(.footnote).foregroundStyle(.secondary)
                Text(L10n.aiMadeBy(draft.madeBy.label))
                    .font(.caption).foregroundStyle(.tertiary)
            } footer: {
                if saveFailed {
                    Text(L10n.aiPlaylistNotSaved).foregroundStyle(.red)
                } else {
                    Text(L10n.aiDraftHint)
                }
            }

            Section {
                Button {
                    play(from: 0, shuffled: false)
                } label: {
                    Label(L10n.play, systemImage: "play.fill")
                }
                Button {
                    play(from: 0, shuffled: true)
                } label: {
                    Label(L10n.shuffle, systemImage: "shuffle")
                }
                Button {
                    self.draft = nil
                    saveFailed = false
                } label: {
                    Label(L10n.aiPlaylistAgain, systemImage: "sparkles")
                }
            }

            Section {
                ForEach(Array(draft.songs.enumerated()), id: \.element.videoId) { index, song in
                    Button {
                        play(from: index, shuffled: false)
                    } label: {
                        AIDraftRow(song: song, playing: app.player.currentSong?.videoId == song.videoId)
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { offsets in self.draft?.songs.remove(atOffsets: offsets) }
                .onMove { from, to in self.draft?.songs.move(fromOffsets: from, toOffset: to) }
            } header: {
                HStack {
                    Text(L10n.aiPlaylistSongCount(draft.songs.count))
                    Spacer()
                    Button(editMode.isEditing ? L10n.done : L10n.aiReorder) {
                        withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                    }
                    .font(.footnote.weight(.semibold))
                    .textCase(nil)
                }
            } footer: {
                if draft.missed > 0 { Text(L10n.aiPlaylistMissed(draft.missed)) }
            }
        }
    }

    /// Plays the draft from `index` (shuffled from a random song) without closing it or saving
    /// it: listening is how the songs get chosen.
    private func play(from index: Int, shuffled: Bool) {
        guard let draft, !draft.songs.isEmpty else { return }
        var songs = draft.songs
        var start = index
        if shuffled {
            songs.shuffle()
            start = 0
        }
        _ = app.player.play(songs, startAt: start, source: QueueSource(title: draft.title, type: .browse, id: nil))
    }

    /// Saves the draft to YouTube Music, marks it as the AI's, and opens it.
    private func save() {
        guard let draft, !draft.songs.isEmpty else { return }
        saving = true
        saveFailed = false
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L10n.aiPlaylistTitle : draft.title
        let privacy = privacy
        Task {
            let playlistId = await CollectionsStore.shared(for: app).createPlaylist(title: title, privacy: privacy, songs: draft.songs)
            saving = false
            guard let playlistId else {
                TrackLog.w("AIPlaylist", "saving '\(title)' failed", about: nil)
                saveFailed = true
                return
            }
            AIPlaylistRegistry.add(playlistId)
            TrackLog.i("AIPlaylist", "saved '\(title)' (\(draft.songs.count) songs) as \(playlistId)", about: nil)
            let browseId = "VL\(playlistId)"
            let seed = BrowseItem(browseId: browseId, title: title, subtitle: L10n.songCountPlural(draft.songs.count),
                                  thumbnailUrl: draft.songs.first?.thumbnailUrl, type: .playlist)
            dismiss()
            app.router.open(AppRoute.browse(browseId, seed: seed))
        }
    }

    // MARK: Formatting

    static func totalSeconds(_ songs: [Song]) -> Int {
        songs.reduce(0) { $0 + AIPlaylistSize.seconds(of: $1) }
    }

    static func durationLabel(seconds: Int) -> String {
        durationLabel(minutes: (seconds + 30) / 60)
    }

    static func durationLabel(minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return L10n.aiPlaylistMinutes(rest) }
        return L10n.aiPlaylistHoursMinutes(hours, rest)
    }

    /// "1:07" for an elapsed time.
    static func clock(_ seconds: TimeInterval) -> String {
        let whole = max(Int(seconds), 0)
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// A whole number typed in or stepped: the field takes any number in range (23 songs, 95
/// minutes), the stepper moves by `step`. While typing only the top of the range is enforced, so
/// "15" can be typed through its "1"; leaving the field brings it up to the bottom.
private struct AINumberField: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    var focus: FocusState<Bool>.Binding
    let unit: (Int) -> String
    @State private var text = ""

    var body: some View {
        HStack(spacing: 10) {
            TextField(String(range.lowerBound), text: $text)
                .keyboardType(.numberPad)
                .focused(focus)
                .multilineTextAlignment(.center)
                .monospacedDigit()
                .frame(width: 64)
                .padding(.vertical, 6)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(unit(value))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Stepper("", value: $value, in: range, step: step)
                .labelsHidden()
        }
        .onAppear {
            value = min(max(value, range.lowerBound), range.upperBound)
            text = String(value)
        }
        .onChange(of: text) { _, typed in
            let digits = String(typed.filter(\.isWholeNumber).prefix(4))
            if digits != typed {
                text = digits
                return
            }
            if let number = Int(digits), number > 0 { value = min(number, range.upperBound) }
        }
        .onChange(of: value) { _, now in
            if Int(text) != now { text = String(now) }
        }
        .onChange(of: focus.wrappedValue) { _, focused in
            guard !focused else { return }
            value = min(max(value, range.lowerBound), range.upperBound)
            text = String(value)
        }
    }
}

/// One step of a request: a tick once done, a spinner while under way, a dim dot before.
private struct AIStepRow: View {
    enum State { case done, active, pending }

    let title: String
    let state: State
    let detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Group {
                switch state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .active: ProgressView().controlSize(.small)
                case .pending: Image(systemName: "circle").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(state == .pending ? .secondary : .primary)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: detail)
        .accessibilityElement(children: .combine)
    }
}

/// A song of the draft: its cover, title and artist, and a speaker on the one playing.
private struct AIDraftRow: View {
    let song: Song
    let playing: Bool

    var body: some View {
        HStack(spacing: 12) {
            ArtworkImage(song.thumbnailUrl, pixels: ArtworkSize.row, cornerRadius: 6)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).foregroundStyle(playing ? Color.accentColor : .primary).lineLimit(1)
                Text(song.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if playing {
                Image(systemName: "speaker.wave.2.fill")
                    .foregroundStyle(Color.accentColor)
                    .symbolEffect(.variableColor.iterative, options: .repeating)
            }
        }
        .contentShape(Rectangle())
    }
}
