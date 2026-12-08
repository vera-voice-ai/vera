import Foundation

/// How many times each track was listened to, as music services count it: a play counts once the track has played for
/// half its length or 4 minutes, whichever comes first, and only for tracks longer than 30 s (Last.fm's rule); one
/// count per start of the track, however long it plays after. Kept by the player in a file of its own, by the track's
/// path inside the library (it survives rescans and new builds).
public struct PlayCounts: Codable, Sendable {
    public struct Entry: Codable, Sendable, Equatable {
        public var plays: Int
        /// The last counted play, seconds since 1970.
        public var last: Double
    }

    public private(set) var tracks: [String: Entry] = [:]

    public init() {}

    /// The seconds of `length` after which a play counts; nil — too short to count.
    public static func threshold(length: Double) -> Double? {
        length > 30 ? min(length / 2, 240) : nil
    }

    public func plays(_ key: String) -> Int { tracks[key]?.plays ?? 0 }
    public func last(_ key: String) -> Date? { tracks[key].map { Date(timeIntervalSince1970: $0.last) } }
    public var total: Int { tracks.values.reduce(0) { $0 + $1.plays } }

    public mutating func add(_ key: String, at date: Date = Date()) {
        tracks[key, default: Entry(plays: 0, last: 0)].plays += 1
        tracks[key]?.last = date.timeIntervalSince1970
    }

    public static func load(_ url: URL) -> PlayCounts {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(PlayCounts.self, from: $0) } ?? PlayCounts()
    }

    public func save(_ url: URL) {
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        try? enc.encode(self).write(to: url, options: .atomic)
    }
}
