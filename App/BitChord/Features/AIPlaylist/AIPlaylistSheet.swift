import BitChordCore
import PlaybackQueue
import SwiftUI

/// Describe a playlist in your own words; the connected AI suggests the songs, they are matched on
/// YouTube Music and the playlist is saved to the library, ready to play.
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
    @State private var working = false
    @State private var status: String?
    @State private var failed = false
    @State private var result: Finished?
    @State private var job: Task<Void, Never>?

    /// A playlist that was made.
    struct Finished {
        var title: String
        var description: String
        var songs: [Song]
        var missed: Int
        /// Nil when it couldn't be saved to YouTube Music (it can still be played).
        var playlistId: String?
    }

    private var size: AIPlaylistSize { byMinutes ? .minutes(minutes) : .songs(songCount) }

    var body: some View {
        NavigationStack {
            Form {
                if let result {
                    finishedSections(result)
                } else if let provider = accounts.active {
                    requestSections(provider)
                } else {
                    Section {
                        Text(L10n.aiPlaylistConnectPrompt)
                        NavigationLink(L10n.aiPlaylistConnect) { AIPlaylistAccountsScreen() }
                    }
                }
            }
            .navigationTitle(L10n.aiPlaylistTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(result == nil ? L10n.cancel : L10n.done) {
                        job?.cancel()
                        dismiss()
                    }
                }
                if result == nil, accounts.active != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        if working {
                            ProgressView()
                        } else {
                            Button(L10n.aiPlaylistCreate) { start() }
                                .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
        }
        .interactiveDismissDisabled(working)
    }

    // MARK: Asking

    @ViewBuilder
    private func requestSections(_ provider: AIProvider) -> some View {
        Section {
            TextField(L10n.aiPlaylistPromptPlaceholder, text: $prompt, axis: .vertical)
                .lineLimit(3...8)
                .disabled(working)
        } header: {
            Text(L10n.aiPlaylistPromptHeader)
        }

        Section {
            Picker(L10n.aiPlaylistLength, selection: $byMinutes) {
                Text(L10n.aiPlaylistBySongs).tag(false)
                Text(L10n.aiPlaylistByTime).tag(true)
            }
            .pickerStyle(.segmented)
            if byMinutes {
                Stepper(value: $minutes, in: 15...300, step: 15) {
                    Text(Self.durationLabel(minutes: minutes))
                }
            } else {
                Stepper(value: $songCount, in: 5...AIPlaylistSize.maxSongs, step: 5) {
                    Text(L10n.aiPlaylistSongCount(songCount))
                }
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
                Picker(L10n.aiPlaylistProvider, selection: Binding(get: { provider }, set: { accounts.select($0) })) {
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
            if let status {
                Text(status).foregroundStyle(failed ? .red : .secondary)
            } else {
                Text(L10n.aiPlaylistModelFooter(accounts.model(for: provider)))
            }
        }
        .disabled(working)
    }

    private func start() {
        guard let provider = accounts.active, let key = accounts.key(for: provider) else {
            status = AIPlaylistError.noKey(accounts.active ?? .gemini).localizedDescription
            failed = true
            return
        }
        let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let size = size
        let model = accounts.model(for: provider)
        let privacy = privacy
        let builder = AIPlaylistBuilder(repository: app.repository)
        working = true
        failed = false
        job = Task {
            do {
                var taste: AITasteProfile?
                if useTaste {
                    status = L10n.aiPlaylistReadingTaste
                    taste = await AITasteReader.read(app: app)
                }
                let outcome = try await builder.build(prompt: request, size: size, taste: taste, provider: provider,
                                                      key: key, model: model) { step in
                    await MainActor.run {
                        switch step {
                        case .asking: status = L10n.aiPlaylistAsking(provider.shortName)
                        case .matching(let done, let total): status = L10n.aiPlaylistMatching(done, total)
                        }
                    }
                }
                try Task.checkCancellation()
                status = L10n.aiPlaylistSaving
                let title = outcome.draft.title.isEmpty ? String(request.prefix(60)) : outcome.draft.title
                let playlistId = await CollectionsStore.shared(for: app).createPlaylist(title: title, privacy: privacy, songs: outcome.songs)
                result = Finished(title: title, description: outcome.draft.description, songs: outcome.songs,
                                  missed: outcome.missed.count, playlistId: playlistId)
                status = nil
            } catch is CancellationError {
                status = nil
            } catch {
                status = L10n.aiPlaylistFailed(error.localizedDescription)
                failed = true
            }
            working = false
        }
    }

    // MARK: The result

    @ViewBuilder
    private func finishedSections(_ result: Finished) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(result.title).font(.headline)
                if !result.description.isEmpty {
                    Text(result.description).font(.subheadline).foregroundStyle(.secondary)
                }
                Text(L10n.aiPlaylistSummary(result.songs.count, Self.durationLabel(seconds: Self.totalSeconds(result.songs))))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        } footer: {
            Text(result.playlistId == nil ? L10n.aiPlaylistNotSaved : L10n.aiPlaylistSaved)
                .foregroundStyle(result.playlistId == nil ? .red : .secondary)
        }

        Section {
            Button {
                play(result, shuffled: false)
            } label: {
                Label(L10n.play, systemImage: "play.fill")
            }
            Button {
                play(result, shuffled: true)
            } label: {
                Label(L10n.shuffle, systemImage: "shuffle")
            }
            if let playlistId = result.playlistId {
                Button {
                    dismiss()
                    app.router.open(AppRoute.browse("VL\(playlistId)"))
                } label: {
                    Label(L10n.aiPlaylistOpen, systemImage: "music.note.list")
                }
            }
            Button {
                self.result = nil
            } label: {
                Label(L10n.aiPlaylistAgain, systemImage: "sparkles")
            }
        }

        Section {
            ForEach(Array(result.songs.enumerated()), id: \.offset) { index, song in
                Button {
                    play(result, from: index)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title).foregroundStyle(.primary).lineLimit(1)
                        Text(song.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        } footer: {
            if result.missed > 0 { Text(L10n.aiPlaylistMissed(result.missed)) }
        }
    }

    private func play(_ result: Finished, from index: Int = 0, shuffled: Bool = false) {
        var songs = result.songs
        var start = index
        if shuffled {
            songs.shuffle()
            start = 0
        }
        let source = QueueSource(title: result.title, type: .browse, id: result.playlistId.map { "VL\($0)" })
        _ = app.player.play(songs, startAt: start, source: source)
        dismiss()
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
}
