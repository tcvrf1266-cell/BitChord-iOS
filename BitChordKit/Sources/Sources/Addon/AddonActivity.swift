import Foundation

/// How an addon has been answering, for the Sources screen and the player's quality sheet. The
/// manifest answers whether the addon is *there* (``SourceHealth``), and goes on answering while
/// the addon refuses every search: a listener whose account had run out saw a row saying all was
/// well and songs that stayed in AAC (log 2026-12-26).
public struct AddonActivity: Equatable, Sendable {
    /// It refused the last request for having had too many, and hasn't taken one since.
    public var atLimit = false
    /// When the limit ends, as the addon said (`Retry-After`), or failing that when BitChord asks
    /// it again. Nil when neither is known.
    public var limitEnds: Date?
    /// Its own server couldn't be reached twice in a row; left alone until then.
    public var downUntil: Date?
    /// What is left of the day's requests, for an addon that says.
    public var allowance: AddonAllowance?
    /// Whether the files it sends to open.
    public var files = Files.open

    /// It finds songs, but the servers it sends to for their audio may refuse them: to the listener
    /// that looks just like an addon that has nothing. Some refused is not all refused: Muzo Data
    /// keeps its files in several stores, and with one of them gone 14 songs of 28 still opened
    /// (log 2026-12-27).
    public enum Files: Equatable, Sendable {
        case open, someRefused, allRefused
    }

    public init(atLimit: Bool = false, limitEnds: Date? = nil, downUntil: Date? = nil, allowance: AddonAllowance? = nil,
                files: Files = .open) {
        self.atLimit = atLimit
        self.limitEnds = limitEnds
        self.downUntil = downUntil
        self.allowance = allowance
        self.files = files
    }
}

/// An account's daily quota. Not part of the addon protocol; Muzo Data has told it three ways:
/// `/usage` on the addon (`{"remainingToday": 61, "dailyLimit": 100}`, gone since its 2.0.0), the
/// same from its account API, and the `X-RateLimit-*` headers of the searches and streams it answers.
public struct AddonAllowance: Equatable, Sendable, Decodable {
    public var remainingToday: Double
    public var dailyLimit: Double

    public init(remainingToday: Double, dailyLimit: Double) {
        self.remainingToday = remainingToday
        self.dailyLimit = dailyLimit
    }

    /// From the headers of an answer, or nil when they don't speak of a day. `X-RateLimit-Limit` and
    /// `-Remaining` alone usually count a minute or an hour, with a `-Reset` beside them; Muzo Data's
    /// come with what the request cost, or with what streaming is allowed.
    init?(headers response: HTTPURLResponse) {
        func value(_ name: String) -> String? { response.value(forHTTPHeaderField: "X-RateLimit-" + name) }
        guard value("Reset") == nil, value("Cost") != nil || value("Stream") != nil,
              let limit = value("Limit").flatMap(Double.init), limit.isFinite, limit > 0,
              let remaining = value("Remaining").flatMap(Double.init), remaining.isFinite else { return nil }
        self.init(remainingToday: max(remaining, 0), dailyLimit: limit)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        remainingToday = max(try values.decode(Double.self, forKey: .remainingToday), 0)
        dailyLimit = try values.decode(Double.self, forKey: .dailyLimit)
        guard dailyLimit > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .dailyLimit, in: values, debugDescription: "no limit stated")
        }
    }

    private enum CodingKeys: String, CodingKey { case remainingToday, dailyLimit }

    public var isSpent: Bool { remainingToday <= 0 }
}
