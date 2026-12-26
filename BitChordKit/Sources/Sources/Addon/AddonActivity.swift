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

    public init(atLimit: Bool = false, limitEnds: Date? = nil, downUntil: Date? = nil, allowance: AddonAllowance? = nil) {
        self.atLimit = atLimit
        self.limitEnds = limitEnds
        self.downUntil = downUntil
        self.allowance = allowance
    }
}

/// An account's daily quota, as `/usage` on the addon tells it: `{"remainingToday": 61, "dailyLimit":
/// 100}`. Not part of the addon protocol: Muzo Data's own setup page reads it ("Check key and
/// quota"), and an addon without it answers 404.
public struct AddonAllowance: Equatable, Sendable, Decodable {
    public var remainingToday: Double
    public var dailyLimit: Double

    public init(remainingToday: Double, dailyLimit: Double) {
        self.remainingToday = remainingToday
        self.dailyLimit = dailyLimit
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
