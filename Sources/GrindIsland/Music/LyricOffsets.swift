import Foundation

/// Per-song lyric timing correction in seconds (positive = lyrics earlier), added to the global `lyricLead`.
/// Kept in UserDefaults by title and artist, so the same song from Music or Spotify shares it.
final class LyricOffsets {
    static let shared = LyricOffsets()
    static let range: ClosedRange<Double> = -3...3
    static let step = 0.1
    static let maxSongs = 500
    private static let storeKey = "lyricOffsets"

    private let defaults: UserDefaults
    private var map: [String: Double]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        map = (defaults.dictionary(forKey: Self.storeKey) as? [String: Double]) ?? [:]
    }

    static func key(title: String, artist: String) -> String { "\(title)\u{1F}\(artist)" }

    func offset(title: String, artist: String) -> Double { map[Self.key(title: title, artist: artist)] ?? 0 }

    /// Stores `value` clamped to `range` and rounded to `step`; 0 removes the song. Returns what was stored.
    @discardableResult
    func set(_ value: Double, title: String, artist: String) -> Double {
        guard !title.isEmpty else { return 0 }
        let v = (min(max(value, Self.range.lowerBound), Self.range.upperBound) / Self.step).rounded() * Self.step
        let key = Self.key(title: title, artist: artist)
        if v == 0 { map[key] = nil } else { map[key] = v }
        // shortcut: drops arbitrary songs past the cap (no last-used date kept); add timestamps if people hit 500.
        while map.count > Self.maxSongs, let drop = map.keys.first(where: { $0 != key }) { map[drop] = nil }
        defaults.set(map, forKey: Self.storeKey)
        return v
    }
}
