import Foundation
import AppKit
import QuartzCore
import Combine

public struct LyricLine: Identifiable, Equatable, Sendable {
    public let id: Int
    public let startTime: Double
    public let endTime: Double
    public let text: String
    public let translation: String?

    public init(id: Int, startTime: Double, endTime: Double, text: String, translation: String? = nil) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.translation = translation
    }
}

extension LyricLine {
    /// Rough time a singer needs for this text (CJK ≈ 0.3s per character, Latin ≈ 0.08s).
    static func estimatedSingingTime(for text: String) -> Double {
        var t = 0.0
        for c in text.unicodeScalars {
            if c.value >= 0x2E80 { t += 0.3 }
            else if CharacterSet.letters.contains(c) { t += 0.08 }
            else if c == " " { t += 0.05 }
            else { t += 0.1 }
        }
        return max(t, 1.2)
    }

    /// How long the highlight sweep should take. Normally the whole gap to the next line, but when most of
    /// that gap is instrumental the sweep only takes the estimated singing time and then holds.
    var sweepDuration: Double {
        let gap = max(endTime - startTime, 0.5)
        let sung = Self.estimatedSingingTime(for: text) * 1.25
        return gap > sung * 1.6 ? sung : gap
    }

    /// Long instrumental after this line was sung: at least `minGap` seconds of music before the next line.
    /// True only in the middle of that stretch, so the sung line stays a moment and the next one is back in time.
    func isInterlude(at pos: Double, minGap: Double = 8, margin: Double = 1.5) -> Bool {
        interludeProgress(at: pos, minGap: minGap, margin: margin) != nil
    }

    /// 0...1 through the interlude (Apple Music style: the dots fill in over the break), nil outside it.
    func interludeProgress(at pos: Double, minGap: Double = 8, margin: Double = 1.5) -> Double? {
        let sungEnd = startTime + Self.estimatedSingingTime(for: text) * 1.25
        guard endTime - sungEnd >= minGap else { return nil }
        let from = sungEnd + margin, to = endTime - margin
        guard pos > from, pos < to else { return nil }
        return (pos - from) / (to - from)
    }
}

extension LyricDoc {
    /// A copy whose translations went through `transform`.
    func convertingTranslations(_ transform: (String) -> String) -> LyricDoc {
        LyricDoc(lines: lines.map {
            LyricLine(id: $0.id, startTime: $0.startTime, endTime: $0.endTime, text: $0.text,
                      translation: $0.translation.map(transform))
        })
    }
}

public struct LyricDoc: Equatable, Sendable {
    public let lines: [LyricLine]

    public init(lines: [LyricLine]) {
        self.lines = lines
    }
}

public final class LyricService: ObservableObject, @unchecked Sendable {
    public static let shared = LyricService()

    @Published public var currentLyrics: LyricDoc?
    @Published public var currentLineIndex: Int = 0
    /// The collapsed island's own copy: long lines split to fit its width. The expanded view keeps `currentLyrics`.
    @Published public var compactLyrics: LyricDoc?
    @Published public var compactLineIndex: Int = 0
    @Published public var compactLineProgress: CGFloat = 0.0
    /// True while the playback position is before the first lyric line (the intro): show only the title.
    @Published public var isIntro: Bool = false
    /// A long instrumental between two lines (the compact row shows breathing dots instead of the old line).
    @Published public var isInterlude: Bool = false
    /// How far through it, only while paused (a seek then redraws the dots, which take no frames).
    @Published public var interludeProgress: CGFloat = 0
    /// The translations are on-device machine translations (the source had none), not human ones.
    @Published public var translationIsMachine: Bool = false
    /// True from the moment a track change starts a lyric search until it finishes (found or not).
    @Published public var isLoading: Bool = false

    var payloadMemo: [String: LyricPayload] = [:]
    private var missCache: [String: Date] = [:]
    private var fetchGeneration = 0
    private var activeTitle: String = ""
    private var activeArtist: String = ""
    private var activeDuration = 0   // whole seconds: "Song" and "Song - Live" clean to the same title
    private var syncTimer: Timer?
    private(set) var syncLink: CADisplayLink?
    private var syncTarget: SyncTarget?

    /// Lyrics exactly as fetched; `currentLyrics` is this after optional line splitting.
    private var rawDoc: LyricDoc?
    private var settingsObserver: AnyCancellable?
    private var activityObserver: AnyCancellable?

    private init() {
        startSyncLoop()
        // The loop only runs while lyrics move: it woke the app 15 times a second all day, without music too. Whatever
        // else moves the position while it rests (pause, a song's correction) gets one update.
        activityObserver = $currentLyrics.map { _ in }
            .merge(with: MusicTracker.shared.$isPlaying.map { _ in }, MusicTracker.shared.$songOffset.map { _ in })
            .receive(on: DispatchQueue.main)   // @Published sends before the value is set
            .sink { [weak self] in self?.pauseOrRunSync() }
        // The display link belongs to one screen: rebuild it when screens change (it can stop with an unplugged display).
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [weak self] _ in self?.startSyncLoop() }
        // Re-split when the font size, island width or the split option changes.
        settingsObserver = AppSettings.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.rebuildLyrics(); self?.updateSync() }   // the lead may have changed while paused
            }
    }

    /// Asks again for this track even if it was just fetched or missed (menu "重新抓取", or one automatic retry).
    public func refetch(title: String, artist: String, duration: Double) {
        missCache.removeAll()
        activeTitle = ""
        fetchLyrics(title: title, artist: artist, duration: duration, skipCache: true)
    }
    private var retriedKey: String?   // the track already retried once after a miss

    /// Drops the current lyrics and cancels any in-flight request (Music stopped).
    public func clear() {
        fetchGeneration += 1
        isLoading = false
        isIntro = false
        activeTitle = ""
        activeArtist = ""
        activeDuration = 0
        rawDoc = nil
        translationIsMachine = false
        currentLyrics = nil
        compactLyrics = nil
        currentLineIndex = 0
        LyricProgress.shared.expanded = 0
        compactLineIndex = 0
        compactLineProgress = 0
    }

    private func rebuildLyrics() {
        guard let rawSource = rawDoc else { return }
        let settings = AppSettings.shared
        let raw = settings.translationTraditional ? rawSource.convertingTranslations(ChineseConverter.toTraditional) : rawSource
        if raw != currentLyrics { currentLyrics = raw }     // expanded view: lines exactly as sung

        // Collapsed island: long lines are split to fit its width (the expanded view keeps the lines as sung).
        let lyricWidth = NotchGeometry.shared.compactLyricWidth
        let sideBySide = settings.showTranslation && settings.translationSideBySide
        // Side by side, the original only gets half of the row.
        let usable = sideBySide ? (lyricWidth - 13) / 2 - 8 : lyricWidth - 8
        let compact = LyricSplitter.split(
            raw, maxWidth: usable, fontSize: 13 * CGFloat(settings.lyricFontScale),
            translationFontSize: sideBySide ? 13 * CGFloat(settings.lyricFontScale) : nil)
        if compact != compactLyrics { compactLyrics = compact }
    }

    /// Line index and sweep progress for `pos` within `lines`.
    private static func locate(_ lines: [LyricLine], at pos: Double) -> (index: Int, progress: CGFloat) {
        var found = 0
        for (i, line) in lines.enumerated() {
            if pos >= line.startTime { found = i } else { break }
        }
        let line = lines[found]
        let elapsed = max(pos - line.startTime, 0.0)
        // Finish at 92% of the line's time so the last character is fully lit for a moment before the next line.
        return (found, CGFloat(min(max(elapsed / (line.sweepDuration * 0.92), 0.0), 1.0)))
    }

    private func startSyncLoop() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.syncLink?.invalidate(); self.syncLink = nil
            self.syncTimer?.invalidate(); self.syncTimer = nil
            // Tick with the display (a 30Hz timer beats against a 60/120Hz screen, so the sweep advanced unevenly).
            if let screen = NSScreen.main {
                let target = SyncTarget { [weak self] in self?.updateSync() }
                let link = screen.displayLink(target: target, selector: #selector(SyncTarget.tick(_:)))
                // Which line is current and how many characters are lit: 15 times a second is plenty (the collapsed
                // sweep reads the live position itself, every frame it draws).
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 15, preferred: 15)
                link.add(to: .main, forMode: .common)
                self.syncTarget = target
                self.syncLink = link
            } else {
                self.syncTimer = Timer.commonModeTimer(interval: 1.0 / 15.0, repeats: true) { [weak self] _ in
                    self?.updateSync()
                }
            }
            self.pauseOrRunSync()
        }
    }

    private func pauseOrRunSync() {
        syncLink?.isPaused = currentLyrics == nil || !MusicTracker.shared.isPlaying
        updateSync()
    }

    /// How far through the current interlude the live position is (0 when not in one); read every frame by the dots.
    public func liveInterludeProgress() -> CGFloat {
        guard let lines = compactLyrics?.lines, lines.indices.contains(compactLineIndex) else { return 0 }
        let pos = MusicTracker.shared.livePosition(forLyrics: true)
        return CGFloat(lines[compactLineIndex].interludeProgress(at: pos) ?? 0)
    }

    /// Sweep progress of compact line `index` at the live position (read by the karaoke view on every frame).
    public func liveCompactProgress(forLine index: Int) -> CGFloat {
        guard let lines = compactLyrics?.lines, lines.indices.contains(index) else { return 0 }
        let line = lines[index]
        let pos = MusicTracker.shared.livePosition(forLyrics: true)
        return CGFloat(min(max((pos - line.startTime) / (line.sweepDuration * 0.92), 0.0), 1.0))
    }

    public func updateSync() {
        guard let doc = currentLyrics, !doc.lines.isEmpty else {
            if currentLineIndex != 0 { currentLineIndex = 0 }
            if LyricProgress.shared.expanded != 0 { LyricProgress.shared.expanded = 0 }
            if compactLineIndex != 0 { compactLineIndex = 0 }
            if compactLineProgress != 0 { compactLineProgress = 0 }
            if isIntro { isIntro = false }
            if isInterlude { isInterlude = false }
            return
        }

        let pos = MusicTracker.shared.livePosition(forLyrics: true)

        let expanded = Self.locate(doc.lines, at: pos)
        if expanded.index != currentLineIndex { currentLineIndex = expanded.index }
        // Every frame, so it lives in its own object that only the lyric rows watch: publishing it here redrew the
        // whole island 60 times a second, and clicks on the tab bar got lost between redraws.
        // (Paused: set for a closed island too, there is no next frame to do it after opening.)
        if NotchGeometry.anyExpanded || !MusicTracker.shared.isPlaying, expanded.progress != LyricProgress.shared.expanded { LyricProgress.shared.expanded = expanded.progress }

        if let compact = compactLyrics, !compact.lines.isEmpty {
            let c = Self.locate(compact.lines, at: pos)
            if c.index != compactLineIndex { compactLineIndex = c.index }
            // Only while paused: publishing it redraws the whole island (see `expanded` above).
            if !MusicTracker.shared.isPlaying, c.progress != compactLineProgress { compactLineProgress = c.progress }
            let interlude = pos >= compact.lines[0].startTime && compact.lines[c.index].isInterlude(at: pos)
            if interlude != isInterlude { isInterlude = interlude }
            if interlude, !MusicTracker.shared.isPlaying {
                let p = liveInterludeProgress()
                if p != interludeProgress { interludeProgress = p }
            }
        }

        let intro = pos < doc.lines[0].startTime
        if intro != isIntro { isIntro = intro }
    }

    /// `skipCache`: go to the network even if memory or disk has this track (the cached lyrics may be the wrong song).
    public func fetchLyrics(title: String, artist: String, duration: Double, skipCache: Bool = false) {
        let cleanTitle = cleanQuery(title)
        let cleanArtist = cleanQuery(artist)

        guard cleanTitle != activeTitle || cleanArtist != activeArtist || Int(duration) != activeDuration else { return }
        self.activeTitle = cleanTitle
        self.activeArtist = cleanArtist
        self.activeDuration = Int(duration)

        // New track: drop the previous song's lyrics right away, and ignore any in-flight request for it.
        fetchGeneration += 1
        let generation = fetchGeneration
        DispatchQueue.main.async { [weak self] in
            self?.isLoading = true
            self?.rawDoc = nil
            self?.translationIsMachine = false
            self?.currentLyrics = nil
            self?.compactLyrics = nil
            self?.currentLineIndex = 0
            LyricProgress.shared.expanded = 0
        }

        // "v1" lets a future change of the stored format invalidate old files.
        let cacheKey = "v1|\(cleanTitle)|\(cleanArtist)|\(Int(duration))"

        // Parse and display a payload (on the main thread), unless another track started in the meantime.
        let show: (LyricPayload?) -> Void = { [weak self] payload in
            DispatchQueue.main.async {
                guard let self = self, self.fetchGeneration == generation else { return }
                self.isLoading = false
                var doc: LyricDoc?
                if let payload = payload {
                    let parsed = Self.parseLRC(lrc: payload.lrc, translationLrc: payload.translation)
                    doc = parsed.lines.isEmpty ? nil : parsed
                }
                self.rawDoc = doc
                self.translationIsMachine = false
                if doc == nil { self.currentLyrics = nil; self.compactLyrics = nil } else { self.rebuildLyrics() }
                // No translation from the source: fill one in on-device, then swap it in if the track is unchanged.
                if let doc = doc, MachineTranslator.sourceLanguage(of: doc) != nil {
                    Task {
                        guard let translated = await MachineTranslator.translate(doc) else { return }
                        await MainActor.run {
                            guard self.fetchGeneration == generation else { return }
                            self.rawDoc = translated
                            self.translationIsMachine = true
                            self.rebuildLyrics()
                        }
                    }
                }
            }
        }

        // 1) memory, 2) a recent miss, 3) disk, 4) the network. Only hits are written to disk; a miss is
        //    remembered for 90 seconds so a missing song does not hit the services again and again.
        if !skipCache, let memo = payloadMemo[cacheKey] { show(memo); return }
        if let missedAt = missCache[cacheKey], Date().timeIntervalSince(missedAt) < 90 { show(nil); return }

        let load: (@escaping (LyricPayload?) -> Void) -> Void = { done in
            if skipCache { done(nil) } else { LyricCache.shared.load(key: cacheKey, days: LyricCache.retentionDays, completion: done) }
        }
        load { [weak self] cached in
            guard let self = self, self.fetchGeneration == generation else { return }
            if let cached = cached {
                self.payloadMemo[cacheKey] = cached
                show(cached)
                return
            }
            self.fetchFromNetwork(title: cleanTitle, artist: cleanArtist, duration: duration) { [weak self] payload in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if let payload = payload {
                        self.payloadMemo[cacheKey] = payload
                        LyricCache.shared.store(key: cacheKey, payload: payload)
                    } else if let known = self.payloadMemo[cacheKey] {
                        show(known)   // "重新抓取" while offline, or nothing better found: keep the lyrics we had
                        return
                    } else {
                        self.missCache[cacheKey] = Date()
                        // A miss can be a dropped connection (just woke up, a source timed out): one retry in 20 s.
                        if self.retriedKey != cacheKey {
                            self.retriedKey = cacheKey
                            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                                guard let self = self, self.fetchGeneration == generation else { return }
                                self.refetch(title: title, artist: artist, duration: duration)
                            }
                        }
                    }
                    show(payload)
                }
            }
        }
    }

    private func fetchFromNetwork(title cleanTitle: String, artist cleanArtist: String, duration: Double,
                                  completion: @escaping (LyricPayload?) -> Void) {
        let isCJK = hasCJK(cleanTitle) || hasCJK(cleanArtist)

        // Try sources in order until one returns lyrics. CJK songs start with NetEase (it has the original text and
        // translations); the others start with LRCLIB. Every source has a fallback: NetEase is rate limited at times,
        // and LRCLIB lists many songs under a romanized title, so a fuzzy search by duration is tried as well.
        let netEase: LyricSource = { [weak self] done in
            self?.fetchNetEase(title: cleanTitle, artist: cleanArtist, duration: duration, completion: done) ?? done(nil)
        }
        let lrclibExact: LyricSource = { [weak self] done in
            self?.fetchLRCLIB(title: cleanTitle, artist: cleanArtist, duration: duration, requireCJK: isCJK, completion: done) ?? done(nil)
        }
        let lrclibSearch: LyricSource = { [weak self] done in
            self?.searchLRCLIB(title: cleanTitle, artist: cleanArtist, duration: duration, requireCJK: isCJK, completion: done) ?? done(nil)
        }
        runChain(isCJK ? [netEase, lrclibExact, lrclibSearch] : [lrclibExact, lrclibSearch, netEase], completion: completion)
    }

    private typealias LyricSource = (@escaping (LyricPayload?) -> Void) -> Void

    /// Tries each source in turn; a source "succeeds" only if its text parses into at least one lyric line.
    private func runChain(_ sources: [LyricSource], completion: @escaping (LyricPayload?) -> Void) {
        guard let first = sources.first else { completion(nil); return }
        first { [weak self] payload in
            if let payload = payload.flatMap(Self.usable) {
                completion(payload)
            } else {
                self?.runChain(Array(sources.dropFirst()), completion: completion)
            }
        }
    }

    /// What is worth showing and keeping: nil without a single lyric line, and without a translation of absurd size.
    static func usable(_ payload: LyricPayload) -> LyricPayload? {
        guard !parseLRC(lrc: payload.lrc, translationLrc: nil).lines.isEmpty else { return nil }
        let small = (payload.translation?.utf8.count ?? 0) <= maxLRCBytes
        return LyricPayload(lrc: payload.lrc, translation: small ? payload.translation : nil)
    }

    private static func jsonRequest(_ url: URL, post form: [String: String]? = nil) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        if let form = form {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var comps = URLComponents()
            comps.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
            request.httpBody = comps.percentEncodedQuery?.data(using: .utf8)
        }
        return request
    }

    /// Picks the search hit that best matches the playing track: duration within a few seconds first, then the
    /// title / artist text; falls back to the first hit.
    private static func bestNetEaseSong(_ songs: [[String: Any]], title: String, artist: String, duration: Double) -> Int? {
        func score(_ song: [String: Any]) -> Double {
            var sc = 0.0
            if let ms = song["duration"] as? Double ?? (song["duration"] as? Int).map(Double.init), duration > 0 {
                let diff = abs(ms / 1000 - duration)
                sc += diff <= 3 ? 10 : (diff <= 8 ? 4 : -4)
            }
            if let name = song["name"] as? String, name.localizedCaseInsensitiveContains(title) || title.localizedCaseInsensitiveContains(name) { sc += 3 }
            let artists = (song["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
            if artists.contains(where: { $0.localizedCaseInsensitiveContains(artist) || artist.localizedCaseInsensitiveContains($0) }) { sc += 2 }
            return sc
        }
        return songs.max(by: { score($0) < score($1) })?["id"] as? Int
    }

    private func fetchNetEase(title: String, artist: String, duration: Double, completion: @escaping (LyricPayload?) -> Void) {
        let query = artist.isEmpty ? title : "\(title) \(artist)"
        guard let searchURL = URL(string: "https://music.163.com/api/search/get") else { completion(nil); return }
        // POST is not rate limited the way the old GET search endpoint is.
        let form = ["s": query, "type": "1", "offset": "0", "limit": "6"]

        LimitedDownload.start(Self.jsonRequest(searchURL, post: form), limit: Self.maxAnswerBytes) { data, _ in
            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let result = json["result"] as? [String: Any],
                  let songs = result["songs"] as? [[String: Any]], !songs.isEmpty,
                  let songId = Self.bestNetEaseSong(songs, title: title, artist: artist, duration: duration),
                  let lyricURL = URL(string: "https://music.163.com/api/song/lyric?os=pc&id=\(songId)&lv=-1&kv=-1&tv=-1") else {
                completion(nil)
                return
            }

            LimitedDownload.start(Self.jsonRequest(lyricURL), limit: Self.maxAnswerBytes) { lrcData, _ in
                guard let lrcData = lrcData,
                      let lrcJson = try? JSONSerialization.jsonObject(with: lrcData) as? [String: Any],
                      let lrcObj = lrcJson["lrc"] as? [String: Any],
                      let lrcText = lrcObj["lyric"] as? String else {
                    completion(nil)
                    return
                }
                let transText = (lrcJson["tlyric"] as? [String: Any])?["lyric"] as? String
                completion(LyricPayload(lrc: lrcText, translation: transText))
            }
        }
    }

    private func fetchLRCLIB(title: String, artist: String, duration: Double, requireCJK: Bool, completion: @escaping (LyricPayload?) -> Void) {
        var comps = URLComponents(string: "https://lrclib.net/api/get")
        comps?.queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
            URLQueryItem(name: "duration", value: String(Int(duration)))
        ]
        guard let url = comps?.url else { completion(nil); return }

        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("GrindIsland/1.0", forHTTPHeaderField: "User-Agent")

        LimitedDownload.start(request, limit: Self.maxAnswerBytes) { [weak self] data, _ in
            guard let self = self,
                  let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let synced = json["syncedLyrics"] as? String, !synced.isEmpty else {
                completion(nil)
                return
            }
            // Reject an English translation for an Asian song.
            if requireCJK && !self.hasCJK(synced) { completion(nil); return }
            completion(LyricPayload(lrc: synced, translation: nil))
        }
    }

    /// Fuzzy search: finds the entry whose length matches the track even when the title is written differently
    /// (e.g. "ハルカ" is listed as "Haruka").
    private func searchLRCLIB(title: String, artist: String, duration: Double, requireCJK: Bool, completion: @escaping (LyricPayload?) -> Void) {
        var comps = URLComponents(string: "https://lrclib.net/api/search")
        comps?.queryItems = [URLQueryItem(name: "q", value: artist.isEmpty ? title : "\(title) \(artist)")]
        guard let url = comps?.url else { completion(nil); return }

        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("GrindIsland/1.0", forHTTPHeaderField: "User-Agent")

        LimitedDownload.start(request, limit: Self.maxAnswerBytes) { [weak self] data, _ in
            guard let self = self,
                  let data = data,
                  let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                completion(nil)
                return
            }
            let candidates = list
                .filter { ($0["syncedLyrics"] as? String)?.isEmpty == false }
                .filter { duration <= 0 || abs((($0["duration"] as? Double) ?? 0) - duration) <= 4 }
                .sorted { abs((($0["duration"] as? Double) ?? 0) - duration) < abs((($1["duration"] as? Double) ?? 0) - duration) }
            for item in candidates {
                guard let synced = item["syncedLyrics"] as? String else { continue }
                if requireCJK && !self.hasCJK(synced) { continue }
                completion(LyricPayload(lrc: synced, translation: nil))
                return
            }
            completion(nil)
        }
    }

    /// ASCII digits only: `\d` would also take full-width ones, which Double() cannot read (lyrics come from the network).
    private static let timeTag = #/\[([0-9]{1,3}):([0-9]{1,2})(?:[.:]([0-9]{1,3}))?\]/#   // once: building it is slow

    /// The leading time tags of one LRC line and its text: `[00:12.00][01:30.00]副歌` → ([12, 90], "副歌").
    /// Accepts `[mm:ss]`, `[mm:ss.x]`, `[mm:ss.xx]`, `[mm:ss.xxx]` (also `:` before the fraction); nil without a tag.
    static func timeTags(_ line: String) -> (times: [Double], text: String)? {
        var rest = line.drop { $0 == "\u{FEFF}" }   // a file's byte order mark is not text: it cost the first line
        var times: [Double] = []
        while rest.first == "[",   // blank and other lines without the cost of the expression
              let m = rest.prefixMatch(of: timeTag),
              let min = Double(m.1), let sec = Double(m.2) {
            let frac = m.3.flatMap { f in Double(f).map { $0 / pow(10, Double(f.count)) } } ?? 0
            times.append(min * 60 + sec + frac)
            rest = rest[m.range.upperBound...]
        }
        // Cut by scalars: one character can carry any number of combining marks. Trimming also takes a CRLF file's \r.
        return times.isEmpty ? nil : (times, String(rest.unicodeScalars.prefix(maxLineScalars)).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func isLyricText(_ text: String) -> Bool {
        !text.isEmpty && !isPlaceholder(text) && !isCreditLine(text) && !isCopyrightLine(text)
    }

    /// Real lyric files are a few KB and a few hundred lines; anything far bigger is broken or hostile
    /// (the translation match below compares every line with every translation).
    static let maxLRCBytes = 200_000, maxLRCLines = 2_000
    /// Lines looked at, also blank and useless ones.
    static let maxFileLines = 4_000
    /// Text kept of one line: it is checked and laid out whole on the main thread.
    static let maxLineScalars = 500
    /// One answer of a lyric service: a search lists about 20 songs with their whole lyrics.
    static let maxAnswerBytes = 4_000_000

    /// `[offset:+500]` in a file's head, in seconds: all its lines come that much earlier. nil when it has none.
    private static func offset(_ lines: [String]) -> Double? {
        let tag = #/^\uFEFF?\[offset:\s*([+-]?[0-9]{1,5})\s*\]/#.ignoresCase()
        return lines.prefix(40).lazy.compactMap { $0.firstMatch(of: tag).flatMap { Double($0.1) } }
            .first.map { $0 / 1000 }
    }

    private static func fileLines(_ text: String) -> [String] {
        text.utf8.split(separator: UInt8(ascii: "\n"), maxSplits: maxFileLines, omittingEmptySubsequences: false)
            .prefix(maxFileLines).map { String(Substring($0)) }
    }

    static func parseLRC(lrc: String, translationLrc: String?) -> LyricDoc {
        guard lrc.utf8.count <= maxLRCBytes else { return LyricDoc(lines: []) }
        let translationLrc = (translationLrc?.utf8.count ?? 0) <= maxLRCBytes ? translationLrc : nil
        let lines = fileLines(lrc), translated = fileLines(translationLrc ?? "")
        let early = offset(lines) ?? 0, translationEarly = offset(translated) ?? early   // the times are the same ones
        var rawLines: [(time: Double, text: String)] = []
        for line in lines where rawLines.count < maxLRCLines {
            guard let (times, text) = timeTags(line), isLyricText(text) else { continue }
            rawLines += times.prefix(maxLRCLines - rawLines.count).map { ($0 - early, text) }
        }
        // Files are not always in time order (and repeated choruses list several times on one line).
        rawLines.sort { $0.time < $1.time }

        // Translation map: [timeSecs -> transText]. NetEase puts its notice in the translation too
        // ("(翻译水平有限 授权网易云音乐使用)"), so the same filters apply.
        var transMap: [Double: String] = [:]
        for line in translated where transMap.count < maxLRCLines {
            guard let (times, text) = timeTags(line), isLyricText(text) else { continue }
            for t in times.prefix(maxLRCLines - transMap.count) { transMap[t - translationEarly] = text }
        }

        // Bilingual files (many on LRCLIB) give the translation as a second line with the same time. Kept as two lines,
        // the original would last 0 s and only the translation would ever show.
        if transMap.isEmpty {
            var originals: [(time: Double, text: String)] = [], pairs: [Double: String] = [:]
            for l in rawLines {
                if originals.last?.time == l.time { pairs[l.time] = l.text } else { originals.append(l) }
            }
            // Only when it is the file's pattern: a few shared times are two voices, not translations.
            if pairs.count * 2 >= originals.count { rawLines = originals; transMap = pairs }
        }

        // Build LyricLine array with endTimes
        var finalLines: [LyricLine] = []
        for i in 0..<rawLines.count {
            let item = rawLines[i]
            let nextTime = (i + 1 < rawLines.count) ? rawLines[i + 1].time : (item.time + 5.0)

            // Find closest translation within 0.5s tolerance
            let matchTrans = transMap.filter { abs($0.key - item.time) <= 0.5 }
                .min { abs($0.key - item.time) < abs($1.key - item.time) }?.value

            finalLines.append(LyricLine(
                id: i,
                startTime: item.time,
                endTime: nextTime,
                text: item.text,
                translation: matchTrans
            ))
        }

        return LyricDoc(lines: finalLines)
    }

    private static let placeholderScalars = CharacterSet.punctuationCharacters.union(.whitespaces).union(.symbols)

    /// A line with no words, only a dash or dots ("-", "—", "…"): a slot some files keep for a notice.
    static func isPlaceholder(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy(placeholderScalars.contains)
            && !text.contains("♪")   // a music note marks a pause on purpose
    }

    /// Credit / metadata lines that lyric files carry at the top ("作词：…", "编曲：…", "Composer: …").
    private static let creditExact: Set<String> = ["词", "詞", "曲", "编", "編", "OP", "SP"]
    private static let creditContains = [
        "作词", "作詞", "作曲", "编曲", "編曲", "制作", "製作", "混音", "母带", "母帶", "录音", "錄音", "和声", "和聲",
        "合声", "吉他", "贝斯", "貝斯", "策划", "监制", "監製", "出品", "发行", "發行", "歌手", "专辑", "專輯", "演唱",
        "原唱", "翻唱", "lyric", "compos", "arrang", "produc", "written", "mixed", "master", "words by", "music by"
    ]

    static func isCreditLine(_ text: String) -> Bool {
        guard let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
        let key = text[..<colon].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, key.count <= 16 else { return false }
        if creditExact.contains(key) { return true }
        return creditContains.contains { key.localizedCaseInsensitiveContains($0) }
    }

    /// Copyright / licensing notices that some sources append after the last lyric ("(2020年作品)", "授权…使用").
    /// Patterns are narrow on purpose, so a real lyric that merely mentions a year or "授权" is kept.
    private static let copyrightPatterns: [NSRegularExpression] = [
        #"^[（(]\s*\d{4}\s*年\s*作(品)?\s*[）)]$"#,
        #"(授权|授權).{0,30}(使用|翻唱|发行|發行)"#,
        #"(未经|未經).{0,12}(许可|許可|授权|授權)"#,
        #"(版权所有|版權所有|All rights reserved)"#,
        #"^\s*(©|℗|Copyright\b)"#,
        #"(享有|享有本).{0,12}(著作权|著作權)"#,
        #"(著作权人|著作權人)"#,
        #"^\s*(本歌曲|本作品)来自|^\s*(本歌曲|本作品)來自"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    static func isCopyrightLine(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return copyrightPatterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    private func cleanQuery(_ text: String) -> String {
        var str = text
        // Strip trailing subtitle patterns like " - Spinning Globe", " (feat. ...)"
        if let range = str.range(of: " - ") {
            str = String(str[..<range.lowerBound])
        }
        if let range = str.range(of: " (feat.") {
            str = String(str[..<range.lowerBound])
        }
        if let range = str.range(of: " (with ") {
            str = String(str[..<range.lowerBound])
        }
        return str.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func hasCJK(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            // CJK Unified Ideographs, Hiragana, Katakana, Hangul
            if (0x4E00...0x9FFF).contains(scalar.value) ||
               (0x3040...0x309F).contains(scalar.value) ||
               (0x30A0...0x30FF).contains(scalar.value) ||
               (0xAC00...0xD7AF).contains(scalar.value) {
                return true
            }
        }
        return false
    }
}

/// Receiver for the display link's callback.
private final class SyncTarget: NSObject {
    private let block: () -> Void
    init(_ block: @escaping () -> Void) { self.block = block }
    @objc func tick(_ link: CADisplayLink) { block() }
}

/// The sung share of the expanded page's current line, updated every frame. Kept apart from LyricService so only
/// the view that draws it redraws (not the whole island).
final class LyricProgress: ObservableObject {
    static let shared = LyricProgress()
    @Published var expanded: CGFloat = 0
}
