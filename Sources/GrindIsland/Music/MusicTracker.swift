import Foundation
import AppKit
import Combine
import SwiftUI

public struct TrackInfo: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var duration: Double
    public var position: Double
    public var isPlaying: Bool

    public init(
        title: String = String(localized: "未在播放"),
        artist: String = "Apple Music",
        duration: Double = 0.0,
        position: Double = 0.0,
        isPlaying: Bool = false
    ) {
        self.title = title
        self.artist = artist
        self.duration = duration
        self.position = position
        self.isPlaying = isPlaying
    }

    public var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1.0)
    }

    public var formattedPosition: String {
        formatTime(position)
    }

    public var formattedDuration: String {
        formatTime(duration)
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds >= 0, !seconds.isNaN, !seconds.isInfinite else { return "0:00" }
        let total = Int(seconds)
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

/// The player app the island follows.
public enum PlayerSource: String, Sendable { case music, spotify }

/// One poll of a player, parsed (see `MusicTracker.parseReading`).
struct PlayerReading: Equatable {
    var title: String
    var artist: String
    var duration: Double
    var position: Double
    var playing: Bool
    var favorited: Bool
    var shuffle: Bool?
    var repeatMode: String?
    var artworkURL: String?
}

/// At most one poll waits in the queue, so polls do not pile up behind a player that hangs.
final class PollGate: @unchecked Sendable {
    private let lock = NSLock()
    private var queued = false

    /// False when a poll is already waiting.
    func enqueue() -> Bool {
        lock.withLock {
            defer { queued = true }
            return !queued
        }
    }

    /// Call when the poll starts, not when it ends: a notification arriving while it runs still gets its own poll.
    func started() { lock.withLock { queued = false } }
}

public final class MusicTracker: ObservableObject, @unchecked Sendable {
    public static let shared = MusicTracker()

    @Published public var currentTrack: TrackInfo = TrackInfo()
    @Published public var currentArtwork: NSImage? = nil
    @Published public var isPlaying: Bool = false
    @Published public var isFavorited: Bool = false
    @Published public var shuffle: Bool = false
    @Published public var repeatMode: String = "off"   // "off" / "all" / "one"
    /// True while Music has a current track (playing or paused); false once it stopped or quit.
    @Published public var hasTrack: Bool = false
    /// The user said "Don't Allow" to controlling Music or Spotify: every poll fails with -1743 and looks like no music.
    @Published public private(set) var automationDenied = false
    private var deniedBy: [Int: Bool] = [:]   // queue: per script source
    /// Vivid color sampled from the artwork, used to tint the highlighted lyric.
    @Published public var artworkTint: Color = .white
    /// Which app the current track comes from. Spotify has no favourite and only repeat on/off.
    @Published public var source: PlayerSource = .music
    private var artworkURL: String?   // Spotify: the cover's web address (main thread)

    private var anchorTime: Double = 0.0
    private var anchorPosition: Double = 0.0
    private var pollTimer: Timer?
    private var playerInfoObserver: NSObjectProtocol?
    private var idleStreak = 0    // consecutive polls without a track (main thread)
    private var tick = 0          // timer ticks (main thread)
    private let pollGate = PollGate()
    private var pollScript: NSAppleScript?   // only touched on `queue`
    private var spotifyScript: NSAppleScript?   // only touched on `queue`; compiled only once Spotify runs
    private var queueSource: PlayerSource = .music   // `source` as seen on `queue`
    static let spotifyID = "com.spotify.client"

    /// Continuous playback position (main thread): the last polled position plus elapsed time, so
    /// lyrics and the progress bar advance smoothly between the 1s AppleScript polls.
    /// This song's own lyric correction (`LyricOffsets`), on top of the global lead.
    @Published private(set) var songOffset: Double = 0

    /// Moves this song's lyrics earlier (positive) or later; remembered for the song.
    func nudgeSongOffset(by delta: Double) {
        guard hasTrack else { return }   // not stored under the "未在播放" placeholder
        songOffset = LyricOffsets.shared.set(songOffset + delta, title: currentTrack.title, artist: currentTrack.artist)
    }

    func resetSongOffset() {
        guard hasTrack else { return }
        songOffset = LyricOffsets.shared.set(0, title: currentTrack.title, artist: currentTrack.artist)
    }

    func anchor(at position: Double, now: Double = CACurrentMediaTime()) {
        anchorTime = now
        anchorPosition = position
        if !isPlaying { LyricService.shared.updateSync() }   // a seek while paused: the sync loop is at rest
    }

    public func livePosition(forLyrics: Bool = false) -> Double {
        // The lyric lead applies while paused too, or pausing just before a line would step back to the previous one.
        let lead = forLyrics ? AppSettings.shared.lyricLead + songOffset : 0
        let p = anchorPosition + (isPlaying ? CACurrentMediaTime() - anchorTime : 0) + lead
        let d = currentTrack.duration
        return d > 0 ? min(p, d) : p
    }
    private let queue = DispatchQueue(label: "com.grindisland.music.tracker", qos: .userInitiated)

    private init() {}

    public func start() {
        stop()
        poll()
        DispatchQueue.main.async { [weak self] in
            self?.pollTimer = Timer.commonModeTimer(interval: 0.5, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.tick += 1
                if Self.shouldPoll(tick: self.tick, playing: self.isPlaying, expanded: NotchGeometry.anyExpanded,
                                   idleStreak: self.idleStreak) { self.poll() }
            }
        }
        // Music posts this on track change, play and pause: sync immediately instead of waiting for the timer.
        playerInfoObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.Music.playerInfo"), object: nil, queue: nil
        ) { [weak self] _ in
            self?.poll()
        }
        spotifyObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.spotify.client.PlaybackStateChanged"), object: nil, queue: nil
        ) { [weak self] _ in
            self?.poll()
        }
    }
    private var spotifyObserver: NSObjectProtocol?

    public func stop() {
        DispatchQueue.main.async { [weak self] in
            self?.pollTimer?.invalidate()
            self?.pollTimer = nil
        }
    }

    private static let musicPollSource = """
    set sep to character id 31
    if application "Music" is running then
        tell application "Music"
            set pState to player state as string
            if pState is "playing" or pState is "paused" then
                set tName to name of current track
                set tArtist to artist of current track
                set tDur to duration of current track
                set tPos to player position
                set fav to "0"
                try
                    if favorited of current track then set fav to "1"
                end try
                set sh to "0"
                try
                    if shuffle enabled then set sh to "1"
                end try
                set rp to "off"
                try
                    set rp to song repeat as string
                end try
                return tName & sep & tArtist & sep & tDur & sep & tPos & sep & pState & sep & fav & sep & sh & sep & rp
            end if
        end tell
    end if
    return "IDLE"
    """

    /// Same fields as Music's, plus the cover's web address (Spotify gives no image data). Duration is in ms.
    private static let spotifyPollSource = """
    set sep to character id 31
    if application "Spotify" is running then
        tell application "Spotify"
            set pState to player state as string
            if pState is "playing" or pState is "paused" then
                set t to current track
                set sh to "0"
                try
                    if shuffling then set sh to "1"
                end try
                set rp to "false"
                try
                    if repeating then set rp to "true"
                end try
                set art to ""
                try
                    set a to artwork url of t
                    if a is not missing value then set art to a
                end try
                return (name of t) & sep & (artist of t) & sep & (duration of t) & sep & player position & sep & pState & sep & "-" & sep & sh & sep & rp & sep & art
            end if
        end tell
    end if
    return "IDLE"
    """

    /// Runs a poll script, compiling it the first time (compiling on every poll, twice a second, was a steady CPU cost).
    private func run(_ script: inout NSAppleScript?, _ source: String) -> String {
        var error: NSDictionary?
        if script == nil, let s = NSAppleScript(source: source), s.compileAndReturnError(&error) { script = s }
        let result = script?.executeAndReturnError(&error).stringValue
        deniedBy[source.hashValue] = (error?[NSAppleScript.errorNumber] as? Int) == -1743
        let denied = deniedBy.values.contains(true)
        DispatchQueue.main.async { if self.automationDenied != denied { self.automationDenied = denied } }
        return result ?? "IDLE"
    }

    /// Whether this timer tick asks the players. Playing with the island closed: once a second, which only a seek made
    /// in the player waits for. Nothing playing and nobody looking: every 4th tick (2 s) is enough,
    /// as both players announce play, pause and track changes themselves. After 1-2 empty answers it goes back to
    /// the full pace, so a player that quit is confirmed gone quickly.
    static func shouldPoll(tick: Int, playing: Bool, expanded: Bool, idleStreak: Int) -> Bool {
        expanded || (1...2).contains(idleStreak) || tick % (playing ? 2 : 4) == 0
    }

    public func poll() {
        guard pollGate.enqueue() else { return }
        queue.async { [weak self] in
            guard let self = self else { return }
            self.pollGate.started()

            let music = Self.parseReading(self.run(&self.pollScript, Self.musicPollSource), source: .music)
            // Only while Spotify runs: its script is compiled against Spotify's dictionary, and compiling it without
            // Spotify installed would make macOS ask where Spotify is.
            var spotify: PlayerReading?
            if !NSRunningApplication.runningApplications(withBundleIdentifier: Self.spotifyID).isEmpty {
                spotify = Self.parseReading(self.run(&self.spotifyScript, Self.spotifyPollSource), source: .spotify)
            } else {
                self.deniedBy[Self.spotifyPollSource.hashValue] = nil   // Spotify quit: its old refusal no longer counts
            }

            guard let (src, r) = Self.choose(music: music, spotify: spotify, current: self.queueSource) else {
                DispatchQueue.main.async {
                    if self.isPlaying {
                        // Freeze where playback got to: the anchor can be minutes old (last seek or track start).
                        self.anchorPosition = self.livePosition()
                        self.anchorTime = CACurrentMediaTime()
                        self.isPlaying = false
                        self.currentTrack.isPlaying = false
                    }
                    // A single failed poll must not wipe the state; 3 in a row (~1.5s) means the player stopped or quit.
                    self.idleStreak += 1
                    if self.idleStreak >= 3 && self.hasTrack { self.resetToIdle() }
                }
                return
            }
            self.queueSource = src
            let now = CACurrentMediaTime()

            DispatchQueue.main.async {
                self.idleStreak = 0
                if !self.hasTrack { self.hasTrack = true }
                let sourceChanged = self.source != src
                if sourceChanged { self.source = src }
                // Assign only what changed: every assignment to a @Published redraws the whole island.
                if r.favorited != self.isFavorited { self.isFavorited = r.favorited }
                // Right after a click the player still reports the old shuffle / repeat for a moment: keep what was clicked.
                if let sh = r.shuffle, let rp = r.repeatMode, CACurrentMediaTime() > self.modeHoldUntil {
                    if sh != self.shuffle { self.shuffle = sh }
                    if rp != self.repeatMode { self.repeatMode = rp }
                }
                let trackChanged = sourceChanged || Self.isNewTrack(self.currentTrack, r)
                let stateChanged = (self.isPlaying != r.playing)
                let artChanged = r.artworkURL != self.artworkURL
                self.artworkURL = r.artworkURL

                if stateChanged { self.isPlaying = r.playing }

                // Re-anchor on track/state change, while paused (position must not drift), or when the
                // extrapolated clock disagrees with the player by more than 0.5s (seek).
                let expectedPos = self.anchorPosition + (now - self.anchorTime)
                if trackChanged || stateChanged || !r.playing || abs(r.position - expectedPos) > 0.5 {
                    self.anchor(at: r.position, now: now)
                }

                // No position here (it changes on every poll): read `livePosition()`.
                let track = Self.track(from: r, after: self.currentTrack, changed: trackChanged)
                if track != self.currentTrack { self.currentTrack = track }

                if trackChanged || artChanged { self.artworkTries = 0 }
                // A missing cover is retried every second a few times (Music often has no artwork yet right after a change), not all song long.
                if trackChanged || artChanged || (self.currentArtwork == nil && self.artworkTries < 6 && now - self.lastArtworkTry > 1) {
                    self.lastArtworkTry = now
                    self.artworkTries += 1
                    self.fetchArtwork()
                }

                if trackChanged {
                    self.songOffset = LyricOffsets.shared.offset(title: r.title, artist: r.artist)
                    LyricService.shared.fetchLyrics(title: r.title, artist: r.artist, duration: r.duration)
                }
            }
        }
    }

    /// Two versions of a song (studio, live) can carry the same title and artist: the length tells them apart.
    /// A length still unknown (0) is no difference.
    static func isNewTrack(_ old: TrackInfo, _ new: PlayerReading) -> Bool {
        old.title != new.title || old.artist != new.artist
            || (old.duration > 0 && new.duration > 0 && abs(old.duration - new.duration) > 2)
    }

    /// The same track with its length missing for a moment keeps the length: forgotten, another version of the song
    /// could never be told apart from it.
    static func track(from r: PlayerReading, after old: TrackInfo, changed: Bool) -> TrackInfo {
        TrackInfo(title: r.title, artist: r.artist, duration: !changed && r.duration == 0 ? old.duration : r.duration, isPlaying: r.playing)
    }

    /// Between the fields of a poll script's line (`character id 31`, a control character no title has any use for).
    static let separator = "\u{1F}"

    /// Parses a poll script's line: title, artist, duration, position, state, fav, shuffle, repeat[, art].
    static func parseReading(_ result: String, source: PlayerSource) -> PlayerReading? {
        let spotify = source == .spotify, all = result.components(separatedBy: separator)
        guard all.count >= (spotify ? 9 : 8) else { return nil }
        // Counted from the end: whatever a title contains, it is never read as a number.
        let p = Array(all.suffix(spotify ? 7 : 6))
        return PlayerReading(title: all[0], artist: all[1..<(all.count - p.count)].joined(separator: " "),
                             duration: number(p[0], per: spotify ? 1000 : 1), position: number(p[1]),
                             playing: p[2].lowercased() == "playing", favorited: !spotify && p[3] == "1",
                             shuffle: p[4] == "1", repeatMode: spotify ? (p[5] == "true" ? "all" : "off") : repeatMode(p[5]),
                             artworkURL: spotify && !p[6].isEmpty ? p[6] : nil)
    }

    /// Seconds. AppleScript writes reals with the system's decimal separator ("12,25" in many locales) and no grouping.
    /// Not a length a track can have ("inf", 1e300: they come from the file's tags): 0, unknown. `Int()` crashes on those.
    static func number(_ s: String, per unit: Double = 1) -> Double {
        let v = (Double(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) ?? 0) / unit
        return (0...1_000_000).contains(v) ? v : 0
    }

    /// The player to follow: the one playing; when both or neither play, stay with the current one.
    static func choose(music: PlayerReading?, spotify: PlayerReading?, current: PlayerSource) -> (PlayerSource, PlayerReading)? {
        let open = [(PlayerSource.music, music), (PlayerSource.spotify, spotify)].compactMap { s, r in r.map { (s, $0) } }
        let playing = open.filter { $0.1.playing }
        let pool = playing.isEmpty ? open : playing
        return pool.first { $0.0 == current } ?? pool.first
    }

    private var lastArtworkTry: Double = 0
    private var artworkTries = 0   // main thread

    /// Music stopped or quit: forget the track, artwork and lyrics so nothing stale stays on screen.
    private func resetToIdle() {
        artworkURL = nil
        // Back to Music: a control pressed now must not relaunch a Spotify that was quit.
        source = .music
        queue.async { self.queueSource = .music }
        isPlaying = false
        hasTrack = false
        currentTrack = TrackInfo()
        currentArtwork = nil
        isFavorited = false
        artworkTint = .white
        anchorPosition = 0
        songOffset = 0
        LyricService.shared.clear()
    }

    /// Saturation-weighted average of a tiny downsample, lifted to a readable brightness.
    private static func dominantTint(of image: NSImage) -> Color {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .white }
        let w = 8, h = 8
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .white }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        var r = 0.0, g = 0.0, b = 0.0, total = 0.0
        for i in 0..<(w * h) {
            let pr = Double(px[i * 4]) / 255, pg = Double(px[i * 4 + 1]) / 255, pb = Double(px[i * 4 + 2]) / 255
            let mx = max(pr, pg, pb), mn = min(pr, pg, pb)
            let sat = mx == 0 ? 0 : (mx - mn) / mx
            let weight = 0.05 + sat * sat
            r += pr * weight; g += pg * weight; b += pb * weight; total += weight
        }
        guard total > 0 else { return .white }
        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        NSColor(red: r / total, green: g / total, blue: b / total, alpha: 1)
            .usingColorSpace(.deviceRGB)?
            .getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
        // Soft, slightly desaturated tint: readable on black without looking neon.
        return Color(hue: Double(hue), saturation: Double(min(max(sat * 0.6, 0.18), 0.5)), brightness: 0.78)
    }

    /// Sends one command to the player the island follows (nil = that player cannot do it).
    private func tell(music: String, spotify: String?) {
        let app = source == .spotify ? "Spotify" : "Music"
        guard let command = source == .spotify ? spotify : music else { return }
        queue.async {
            var error: NSDictionary?
            NSAppleScript(source: "tell application \"\(app)\" to \(command)")?.executeAndReturnError(&error)
            self.poll()
        }
    }

    public func seek(to position: Double) {
        tell(music: "set player position to \(position)", spotify: "set player position to \(position)")
    }

    /// Spotify has no favourite in its AppleScript dictionary.
    public var canFavorite: Bool { source == .music }

    public func toggleFavorite() {
        guard canFavorite else { return }
        let target = !isFavorited
        isFavorited = target
        tell(music: "set favorited of current track to \(target)", spotify: nil)
    }

    /// The player's own shuffle / repeat (the same as switching them in the app).
    /// Until this time, polls do not overwrite shuffle / repeat (the value just clicked).
    private var modeHoldUntil: CFTimeInterval = 0

    public func toggleShuffle() {
        let target = !shuffle
        shuffle = target
        modeHoldUntil = CACurrentMediaTime() + 1.5
        tell(music: "set shuffle enabled to \(target)", spotify: "set shuffling to \(target)")
    }

    /// Music: off → all → one → off, like its button. Spotify: off ↔ on.
    public func cycleRepeat() {
        let target = Self.nextRepeat(repeatMode, source: source)
        repeatMode = target
        modeHoldUntil = CACurrentMediaTime() + 1.5
        tell(music: "set song repeat to \(target)", spotify: "set repeating to \(target != "off")")
    }

    static func nextRepeat(_ mode: String, source: PlayerSource = .music) -> String {
        if source == .spotify { return mode == "off" ? "all" : "off" }
        return mode == "off" ? "all" : mode == "all" ? "one" : "off"
    }

    /// Music reports "off" / "one" / "all"; anything else counts as off.
    static func repeatMode(_ s: String) -> String { ["one", "all"].contains(s.lowercased()) ? s.lowercased() : "off" }

    public func togglePlayPause() { tell(music: "playpause", spotify: "playpause") }
    public func nextTrack() { tell(music: "next track", spotify: "next track") }
    public func previousTrack() { tell(music: "previous track", spotify: "previous track") }

    private func fetchArtwork() {
        if source == .spotify { fetchSpotifyArtwork(); return }
        let title = currentTrack.title, artist = currentTrack.artist
        queue.async { [weak self] in
            let path = NSTemporaryDirectory() + "grindisland_artwork.bin"
            try? FileManager.default.removeItem(atPath: path)
            defer { try? FileManager.default.removeItem(atPath: path) }
            // Writing the raw bytes to a file is the only reliable way to move artwork out of Music via AppleScript.
            let script = """
            tell application "Music"
                if player state is stopped then return "none"
                try
                    tell current track
                        set rawData to raw data of artwork 1
                    end tell
                on error
                    return "none"
                end try
            end tell
            set f to open for access POSIX file "\(path)" with write permission
            set eof f to 0
            write rawData to f
            close access f
            return "ok"
            """
            var error: NSDictionary?
            let result = NSAppleScript(source: script)?.executeAndReturnError(&error).stringValue
            var img: NSImage? = nil
            if result == "ok", let data = try? Data(contentsOf: URL(fileURLWithPath: path)), !data.isEmpty {
                img = NSImage(data: data)
            }
            DispatchQueue.main.async {
                // A late answer for the previous track must not touch the new one's cover.
                guard self?.source == .music, self?.currentTrack.title == title, self?.currentTrack.artist == artist else { return }
                if let img = img { self?.show(artwork: img) }
                // No cover, or reading it failed: drop the previous track's (a failure is retried while it is nil).
                else if self?.currentArtwork != nil { self?.clearArtwork() }
            }
        }
    }

    /// No cover: its colour goes too, or the lyrics keep the previous song's.
    private func clearArtwork() {
        currentArtwork = nil
        artworkTint = .white
    }

    private func show(artwork img: NSImage) {
        currentArtwork = img
        artworkTint = Self.dominantTint(of: img)
    }

    /// Spotify gives only the cover's address: download it (Spotify's image servers only, https, small files).
    func fetchSpotifyArtwork() {
        guard let wanted = artworkURL, let url = Self.allowedArtworkURL(wanted) else { clearArtwork(); return }
        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 10)
        request.setValue("GrindIsland/1.0", forHTTPHeaderField: "User-Agent")
        LimitedDownload.start(request, limit: 5_000_000, session: .shared) { [weak self] data, http in
            // Also checks where a redirect ended up.
            let ok = http?.statusCode == 200 && http?.url.flatMap { Self.allowedArtworkURL($0.absoluteString) } != nil
            let img = ok ? data.flatMap { NSImage(data: $0) } : nil
            DispatchQueue.main.async {
                guard let self = self, self.source == .spotify, self.artworkURL == wanted else { return }   // the song moved on
                if let img = img { self.show(artwork: img) } else { self.clearArtwork() }
            }
        }
    }

    static func allowedArtworkURL(_ s: String) -> URL? {
        guard let u = URL(string: s), u.scheme == "https", let host = u.host?.lowercased(),
              host == "i.scdn.co" || host.hasSuffix(".scdn.co") || host.hasSuffix(".spotifycdn.com") else { return nil }
        return u
    }
}
