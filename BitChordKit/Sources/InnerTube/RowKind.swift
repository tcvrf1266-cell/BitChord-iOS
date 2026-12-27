/// What a row, card or header says it is, in the word that leads its subtitle: "Song • Daft Punk",
/// "Singolo • 2023".
///
/// YouTube Music writes that word in the language the request asked for, and the app asks in the
/// listener's own. Reading only the English words lost the artist of every track on an Italian
/// single's page, and could print "Brano" where a name belongs.
///
/// Only a whole word counts, never one inside a longer text, so a song called "Video Games" is not
/// a video.
public enum RowKind: Sendable {
    case song, video, album, single, ep, artist, playlist, podcast, episode, profile

    public init?(word: String) {
        guard let kind = Self.byWord[word.trimmedText.lowercased()] else { return nil }
        self = kind
    }

    /// Whether a page headed by this word is a release, whose rows share its credit.
    public var isRelease: Bool { self == .album || self == .single || self == .ep }

    /// The words of the languages the app is translated into, as YouTube Music's own answers spell
    /// them (read off a search in each, December 2026).
    private static let byWord: [String: RowKind] = {
        let words: [(RowKind, [String])] = [
            (.song, ["song", "brano", "titel", "canción", "titre", "שיר", "गाना", "lagu", "曲", "utwór", "música",
                     "композиция", "เพลง", "şarkı", "bài hát", "歌曲"]),
            (.video, ["video", "vídeo", "vidéo", "סרטון", "वीडियो", "動画", "film", "видео", "วิดีโอ", "视频"]),
            (.album, ["album", "álbum", "אלבום", "एल्बम", "アルバム", "альбом", "อัลบั้ม", "albüm", "đĩa nhạc", "专辑"]),
            (.single, ["single", "singolo", "סינגל", "सिंगल", "シングル", "singiel", "сингл", "ซิงเกิล", "đĩa đơn", "单曲"]),
            (.ep, ["ep"]),
            (.artist, ["artist", "artista", "künstler", "artiste", "אומן/ית", "कलाकार", "artis", "アーティスト", "wykonawca",
                       "исполнитель", "ศิลปิน", "sanatçı", "nghệ sĩ", "音乐人"]),
            (.playlist, ["playlist", "lista de reproducción", "פלייליסט", "प्लेलिस्ट", "プレイリスト", "playlista", "плейлист",
                         "เพลย์ลิสต์", "oynatma listesi", "danh sách phát", "播放列表"]),
            (.podcast, ["podcast", "pódcast", "פודקאסט", "पॉडकास्ट", "ポッドキャスト", "подкаст", "播客"]),
            (.episode, ["episode", "puntata", "folge", "episodio", "épisode", "פרק", "एपिसोड", "エピソード", "odcinek", "episódio",
                        "выпуск", "ตอน", "bölüm", "tập podcast", "分集"]),
            (.profile, ["profile", "profilo", "profil", "perfil", "פרופיל", "प्रोफ़ाइल", "プロフィール", "профиль", "โปรไฟล์",
                        "hồ sơ", "个人资料"]),
        ]
        var table: [String: RowKind] = [:]
        for (kind, list) in words {
            for word in list { table[word.lowercased()] = kind }
        }
        return table
    }()
}
