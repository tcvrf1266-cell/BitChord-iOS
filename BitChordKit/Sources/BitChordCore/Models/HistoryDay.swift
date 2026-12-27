import Foundation

/// One heading of the account's listening history and the songs played under it, newest first.
public struct HistoryDay: Hashable, Sendable {
    /// As YouTube Music words it ("Today", "Last week"); empty when it gives none.
    public var title: String
    public var songs: [Song]

    public init(title: String, songs: [Song]) {
        self.title = title
        self.songs = songs
    }
}

extension [HistoryDay] {
    /// The days with only the songs that pass; a day left with none goes with them.
    public func keeping(_ passes: (Song) -> Bool) -> [HistoryDay] {
        compactMap { day in
            let songs = day.songs.filter(passes)
            return songs.isEmpty ? nil : HistoryDay(title: day.title, songs: songs)
        }
    }

    /// The history as one queue that opens on `song` of the day at `day`: every song once, though
    /// it may have been played on several days, and the one that was tapped where it was tapped.
    public func queue(startingAt song: Song, inDay day: Int) -> (songs: [Song], index: Int) {
        var seen: Set<String> = [song.videoId]
        var songs: [Song] = []
        var index = 0
        for (position, entry) in enumerated() {
            for candidate in entry.songs {
                if position == day, candidate.videoId == song.videoId {
                    index = songs.count
                } else if !seen.insert(candidate.videoId).inserted {
                    continue
                }
                songs.append(candidate)
            }
        }
        return (songs, index)
    }
}
