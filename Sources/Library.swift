import Foundation

// Everything in this file is plain logic with no windows or players in it,
// so the self-test can check it without opening the app.

enum VideoKind {
    /// Containers macOS plays reliably.
    static let wellSupported: Set<String> = ["mp4", "m4v", "mov"]
    /// Containers that open, but only when macOS can decode what is inside.
    static let mayWork: Set<String> = ["avi", "mkv", "webm",
                                       "3gp", "mpg", "mpeg", "ts", "mts", "m2ts"]   // phones, DVDs, camcorders (AVCHD)
    static let all: Set<String> = wellSupported.union(mayWork)

    static func isVideo(_ url: URL) -> Bool {
        url.isFileURL && isVideoName(resolved(url).lastPathComponent)
    }

    static func isVideoName(_ name: String) -> Bool {
        !name.hasPrefix(".") && all.contains((name as NSString).pathExtension.lowercased())
    }
}

/// A video that lives in iCloud but is not on this Mac yet ("Optimise Mac Storage").
/// Opening one must wait for the download instead of handing AVPlayer a file with no bytes in it.
enum ICloudDownload {
    enum State: Equatable {
        case ready
        case waiting
        case failed
    }

    /// Only in iCloud: a ubiquitous item with no local copy. A `.downloaded` item has a
    /// local copy (perhaps not the newest), so it can play; so can an ordinary file.
    static func isOnlyInICloud(isUbiquitousItem: Bool?, status: URLUbiquitousItemDownloadingStatus?) -> Bool {
        isUbiquitousItem == true && status == .notDownloaded
    }

    /// The same question for a real file. This reads the file's metadata, never its contents,
    /// so it does not start a download by itself.
    static func isOnlyInICloud(_ url: URL) -> Bool {
        var url = url
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]) else {
            return false
        }
        return isOnlyInICloud(isUbiquitousItem: values.isUbiquitousItem, status: values.ubiquitousItemDownloadingStatus)
    }

    /// Where a download we are waiting for has got to. Once a local copy exists an old
    /// error no longer matters; while there is still no copy, an error means it failed.
    /// A missing status mid-download is treated as still waiting, not as ready to play.
    static func state(isUbiquitousItem: Bool?, status: URLUbiquitousItemDownloadingStatus?,
                      hasDownloadingError: Bool, isDownloading: Bool = false) -> State {
        guard isUbiquitousItem == true, status != .current, status != .downloaded else { return .ready }
        // An error left over from an earlier attempt does not end a download that is running.
        return hasDownloadingError && !isDownloading ? .failed : .waiting
    }

    /// "“Film.mp4”", or "“Film.mp4” · 42% downloaded" when macOS reports a percentage.
    static func message(fileName: String, percentDownloaded: Double?) -> String {
        guard let percentDownloaded, percentDownloaded.isFinite else { return "“\(fileName)”" }
        let percent = Int(min(100, max(0, percentDownloaded)))
        return "“\(fileName)” · \(percent)% downloaded"
    }
}

enum Playback {
    static let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    static let skipSeconds: Double = 10
    static let volumeStep: Float = 0.1

    /// The next speed in the list, faster or slower, staying at the ends.
    static func nextSpeed(from speed: Float, faster: Bool) -> Float {
        if faster { return speeds.first { $0 > speed + 0.001 } ?? speeds[speeds.count - 1] }
        return speeds.last { $0 < speed - 0.001 } ?? speeds[0]
    }

    /// The speed picked for each series.
    static let savedSpeeds = SubtitleChoices(name: "chosenSpeed")
    static func savedSpeed(for url: URL) -> Float {
        savedSpeeds.value(for: Series.home(of: url)).flatMap(Float.init).map { min(speeds[speeds.count - 1], max(speeds[0], $0)) } ?? 1
    }

    static func speedLabel(_ speed: Float) -> String {
        speed == 1.0 ? "Normal" : String(format: "%g×", speed)
    }

    /// Volume after one step up or down, kept between silent and full.
    static func steppedVolume(_ volume: Float, up: Bool) -> Float {
        let next = volume + (up ? volumeStep : -volumeStep)
        return min(1, max(0, (next * 10).rounded() / 10))
    }

    /// The volume a new launch starts at: the one saved last time, never silent, so a video
    /// that seems to have no sound is not a surprise. Anything unreadable means full.
    static func startVolume(saved: Double) -> Float {
        guard saved.isFinite, saved > 0 else { return saved == 0 ? volumeStep : 1 }
        return Float(min(1, max(Double(volumeStep), saved)))
    }

    /// Where a skip lands, kept inside the video.
    static func skipTarget(from position: Double, by seconds: Double, duration: Double) -> Double {
        let upper = duration.isFinite && duration > 0 ? duration : .greatestFiniteMagnitude
        return min(upper, max(0, position + seconds))
    }
}

/// The sleep timer: pause at the end of this video, or after some minutes of watching,
/// with the sound fading out over the last seconds.
enum SleepTimer {
    /// Menu choices: 0 is off, -1 is the end of this video, anything else is minutes of watching.
    static let choices = [0, -1, 15, 30, 45, 60, 90]
    static let fadeSeconds = 10.0

    static func label(_ choice: Int) -> String {
        choice == 0 ? "Off" : choice < 0 ? "End of This Video" : "\(choice) Minutes"
    }

    /// Full volume until the last `fadeSeconds`, then down to silent.
    static func volumeFactor(remaining: Double) -> Float {
        Float(min(1, max(0, remaining / fadeSeconds)))
    }
}

/// "2:03" or "1:02:03".
func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

/// "23 min left", "1 hr 5 min left", "Under a minute left". Without a known length: "Stopped at 12:03".
func timeLeftLabel(position: Double, duration: Double) -> String {
    guard duration.isFinite, duration > 0, position.isFinite else { return "Stopped at \(formatTime(position))" }
    let left = max(0, duration - position)
    if left < 60 { return "Under a minute left" }
    let minutes = Int((left / 60).rounded())
    if minutes < 60 { return "\(minutes) min left" }
    let h = minutes / 60, m = minutes % 60
    return m == 0 ? "\(h) hr left" : "\(h) hr \(m) min left"
}

/// A short key that stays the same between launches (Swift's own hashValue changes every launch).
func stableKey(_ text: String) -> String {
    var hash: UInt64 = 0xcbf29ce484222325
    for byte in text.utf8 {
        hash ^= UInt64(byte)
        hash &*= 0x100000001b3
    }
    return String(hash, radix: 16)
}

/// Remembers where each video was stopped, so it can carry on from there.
struct ResumeStore {
    static let key = "resumePositions"
    static let limit = 200
    let defaults: UserDefaults

    struct Entry: Equatable {
        let path: String
        let position: Double
        let duration: Double
        let savedAt: Double
    }

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// A position is worth keeping once the video has really started and has not nearly finished.
    static func isWorthKeeping(position: Double, duration: Double) -> Bool {
        guard position.isFinite, duration.isFinite, duration > 0 else { return false }
        return position >= 5 && duration - position >= 15 && !isInCredits(position: position, duration: duration)
    }

    /// Read entry by entry: one entry of the wrong shape (hand-edited, or from another version) is
    /// skipped, rather than making the whole table unreadable and every place forgotten on the next save.
    private var table: [String: [String: Double]] {
        (defaults.dictionary(forKey: Self.key) ?? [:]).compactMapValues { $0 as? [String: Double] }
    }

    /// The same file can arrive as /tmp/… or /private/tmp/…, or through an alias folder; one key for all of them.
    static func key(_ url: URL) -> String { url.resolvingSymlinksInPath().path }

    func position(for url: URL) -> Double? {
        let entries = table
        return (entries[Self.key(url)] ?? entries[url.path])?["position"]
    }

    func save(position: Double, duration: Double, for url: URL, now: Date = Date()) {
        if Self.isWorthKeeping(position: position, duration: duration) {
            put(position: position, duration: duration, for: url, now: now)
        } else if position < 5, self.position(for: url) == 0 {
            return   // the next episode, only glanced at: it goes on waiting
        } else {
            forget(url)
        }
    }

    func put(position: Double, duration: Double, for url: URL, now: Date) {
        var entries = table
        entries[url.path] = nil
        entries[Self.key(url)] = ["position": position, "duration": duration, "savedAt": now.timeIntervalSince1970]
        if entries.count > Self.limit {
            let oldestFirst = entries.sorted { ($0.value["savedAt"] ?? 0) < ($1.value["savedAt"] ?? 0) }
            for (path, _) in oldestFirst.prefix(entries.count - Self.limit) { entries[path] = nil }
        }
        defaults.set(entries, forKey: Self.key)
        rememberFile(url)
    }

    func forget(_ url: URL) {
        var entries = table
        entries[url.path] = nil
        entries[Self.key(url)] = nil
        defaults.set(entries, forKey: Self.key)
    }

    /// Unfinished videos, most recently watched first.
    func entries() -> [Entry] {
        table.compactMap { path, values in
            guard let position = values["position"] else { return nil }
            return Entry(path: path, position: position, duration: values["duration"] ?? 0, savedAt: values["savedAt"] ?? 0)
        }
        .sorted { $0.savedAt > $1.savedAt }
    }

    /// The entries whose file is still there. A moved or deleted video stays saved
    /// (it comes back if its drive is plugged in again) but is not shown.
    static func onDisk(_ entries: [Entry], exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [Entry] {
        entries.filter { exists($0.path) }
    }
}

/// The last few videos opened, newest first.
struct RecentFiles {
    static let key = "recentFiles"
    static let limit = 8
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var paths: [String] { defaults.stringArray(forKey: Self.key) ?? [] }

    func note(_ url: URL) {
        var list = paths.filter { $0 != url.path }
        list.insert(url.path, at: 0)
        defaults.set(Array(list.prefix(Self.limit)), forKey: Self.key)
    }

    func clear() { defaults.removeObject(forKey: Self.key) }

    /// Menu titles for `paths`: the file name, plus its folder when two files share a name
    /// ("Episode 1.mp4 — Season 2"), so they can be told apart.
    static func titles(for paths: [String]) -> [String] {
        let names = paths.map { ($0 as NSString).lastPathComponent }
        return zip(paths, names).map { path, name in
            guard names.filter({ $0 == name }).count > 1 else { return name }
            let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            return "\(name) \u{2014} \(folder)"
        }
    }
}

/// The next episode: the next video in the same folder, in the order Finder shows them.
enum Series {
    static func next(after current: String, in names: [String]) -> String? {
        let videos = names.filter { VideoKind.isVideoName($0) && ($0 == current || !isSample($0)) }
            .sorted { orderKey($0).localizedStandardCompare(orderKey($1)) == .orderedAscending }
        guard let index = videos.firstIndex(of: current) else { return nil }
        // the same episode again in another format (E1.mkv, E1.mp4) is not the next one
        return videos[(index + 1)...].first { !isSameVideo($0, current) }
    }

    /// Where to start in a folder: the first video stopped part-way, otherwise the first video.
    /// The folder is walked with Next from the video no other leads to, so the order is the one
    /// Next uses (Finder's, or episode numbers such as 第十集).
    static func startingPoint(in names: [String], started: Set<String>) -> String? {
        let real = names.filter { VideoKind.isVideoName($0) && !isSample($0) }
        let videos = (real.isEmpty ? names.filter(VideoKind.isVideoName) : real)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let followers = Set(videos.compactMap { next(after: $0, in: names) })
        var order: [String] = []
        var current = videos.first { !followers.contains($0) } ?? videos.first
        while let video = current, order.count < videos.count, !order.contains(video) {
            order.append(video)
            current = next(after: video, in: names)
        }
        return order.first { started.contains($0) } ?? order.first
    }

    static func next(after url: URL) -> URL? {
        let folder = url.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
              let name = next(after: url.lastPathComponent, in: names) else { return nextSeason(after: url) }
        return folder.appendingPathComponent(name)
    }

    private static func isSameVideo(_ a: String, _ b: String) -> Bool {
        (a as NSString).deletingPathExtension.lowercased() == (b as NSString).deletingPathExtension.lowercased()
    }

    /// "Show.S01E01.sample.mkv", the half-minute taster that comes with some downloads, is no episode.
    static func isSample(_ name: String) -> Bool {
        (name as NSString).deletingPathExtension.range(of: #"(?i)(^|[ ._\-(\[])sample[)\]]?$"#, options: .regularExpression) != nil
    }

    /// The video Next would come from: so back and forward always follow the same order,
    /// whatever order Next uses (Finder's, or episode numbers such as 第十集).
    static func previous(before current: String, in names: [String]) -> String? {
        if let last = lastPrevious, last.current == current, last.names == names { return last.result }
        // usually the one before it in Finder's order, so that one is tried first
        let videos = names.filter(VideoKind.isVideoName).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let guess = videos.firstIndex(of: current).flatMap { $0 > 0 ? [videos[$0 - 1]] : nil } ?? []
        let result = (guess + videos).first { $0 != current && next(after: $0, in: names) == current }
            // nothing leads to the second format of an episode: what comes before the first one, then
            ?? videos.first { isSameVideo($0, current) && $0 != current }.flatMap { twin in
                videos.first { next(after: $0, in: names) == twin }
            }
        lastPrevious = (names, current, result)
        return result
    }

    /// The menu asks on every open whether there is a previous video; asking Next of each video
    /// takes a moment in a big folder, so the last answer is kept while the folder is unchanged.
    nonisolated(unsafe) private static var lastPrevious: (names: [String], current: String, result: String?)?

    static func previous(before url: URL) -> URL? {
        let folder = url.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
              let name = previous(before: url.lastPathComponent, in: names) else { return previousSeason(before: url) }
        return folder.appendingPathComponent(name)
    }
}

struct SubtitleCue: Equatable {
    let start: Double
    let end: Double
    let text: String
}

/// Reads .srt and .vtt subtitle files.
enum Subtitles {
    static let extensions: Set<String> = ["srt", "vtt", "ass", "ssa"]

    /// Turns the bytes of a subtitle file into text, trying the encodings subtitle files are usually saved in.
    static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(data: data.dropFirst(3), encoding: .utf8) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = detected(data) { return text }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let text = String(data: data, encoding: gb18030) { return text }
        return String(data: data, encoding: .windowsCP1252)
    }

    static func parse(_ text: String) -> [SubtitleCue] {
        if text.contains("[Events]") { return parseASS(text) }
        let normalised = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // A blank line ends a cue, including one that holds only spaces or tabs,
        // which some subtitle editors write.
        var blocks: [[String]] = [[]]
        for line in normalised.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !(blocks.last?.isEmpty ?? true) { blocks.append([]) }
            } else {
                blocks[blocks.count - 1].append(line)
            }
        }
        var cues: [SubtitleCue] = []
        for lines in blocks {
            guard let timing = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timing].components(separatedBy: "-->")
            guard parts.count == 2, let start = time(parts[0]), let end = time(parts[1]), end > start else { continue }
            // some files break lines with <br> or \N; dropping those would run two words together
            let written = lines[(timing + 1)...].joined(separator: "\n")
                .replacingOccurrences(of: #"\s*(<br\s*/?>|\\N)\s*"#, with: "\n", options: [.regularExpression, .caseInsensitive])
                // captions saved from YouTube time every word: "so<00:00:01.480><c> this</c>"
                .replacingOccurrences(of: #"<\d[\d:.]*>"#, with: "", options: .regularExpression)
            let body = decodeEntities(stripTags(written))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { cues.append(SubtitleCue(start: start, end: end, text: body)) }
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// Advanced SubStation (.ass, .ssa), as fansubs are often made: the Dialogue lines of [Events].
    /// Lines that share their times (a translation over the original, say) are shown together.
    static func parseASS(_ text: String) -> [SubtitleCue] {
        var start = 1, end = 2, body = 9                  // the usual Format order
        var byTime: [String: SubtitleCue] = [:]
        var order: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Format:") {
                let fields = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                if let s = fields.firstIndex(of: "start"), let e = fields.firstIndex(of: "end"), let t = fields.firstIndex(of: "text") {
                    (start, end, body) = (s, e, t)
                }
                continue
            }
            guard line.hasPrefix("Dialogue:") else { continue }
            // the text is the last field and may itself hold commas
            let fields = line.dropFirst(9).split(separator: ",", maxSplits: body, omittingEmptySubsequences: false).map(String.init)
            guard fields.count > max(start, end, body), let from = time(fields[start]), let to = time(fields[end]), to > from else { continue }
            // {\p1}m 0 0 l 100 0… is a drawn shape, not words to show
            guard fields[body].range(of: #"\\p[1-9]"#, options: .regularExpression) == nil else { continue }
            let words = stripTags(fields[body])
                .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: "\u{00A0}")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { continue }
            let key = "\(from)-\(to)"
            if let same = byTime[key] {
                byTime[key] = SubtitleCue(start: from, end: to, text: same.text + "\n" + words)
            } else {
                byTime[key] = SubtitleCue(start: from, end: to, text: words)
                order.append(key)
            }
        }
        return order.compactMap { byTime[$0] }.sorted { $0.start < $1.start }
    }

    /// "00:01:02,500" or "01:02.500", ignoring any cue settings after it.
    static func time(_ raw: String) -> Double? {
        let token = raw.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        let fields = token.replacingOccurrences(of: ",", with: ".").split(separator: ":").map(String.init)
        guard (2...3).contains(fields.count) else { return nil }
        var total = 0.0
        for field in fields {
            guard let value = Double(field) else { return nil }
            total = total * 60 + value
        }
        return total
    }

    /// Removes <i>, </font>, <font …> and {\an8}-style tags. A "<" or "{" that does
    /// not start a tag ("a < b", "{laughs}") is kept as written.
    static func stripTags(_ text: String) -> String {
        let characters = Array(text)
        var out = ""
        var closing: Character? = nil
        for (index, character) in characters.enumerated() {
            if let end = closing {
                if character == end { closing = nil }
                continue
            }
            let next: Character? = index + 1 < characters.count ? characters[index + 1] : nil
            // a tag only if it is closed later on: "if a<b then stop" keeps its words
            let closes = { (end: Character) in characters[(index + 1)...].contains(end) }
            if character == "<", let next, next.isLetter || next == "/", closes(">") { closing = ">"; continue }
            if character == "{", next == "\\", closes("}") { closing = "}"; continue }
            out.append(character)
        }
        return out
    }

    /// Subtitle files found online are often out of step by a fixed amount: a positive delay
    /// shows each line later. Steps of a tenth of a second, kept within a minute either way.
    static let delayStep = 0.1
    static func steppedDelay(_ delay: Double, later: Bool) -> Double {
        let next = ((delay + (later ? delayStep : -delayStep)) * 10).rounded() / 10
        return min(60, max(-60, next))
    }

    static func delayLabel(_ delay: Double) -> String {
        if delay == 0 { return "Subtitles in step with the video" }
        return String(format: "Subtitles %.1f s %@", abs(delay), delay > 0 ? "later" : "earlier")
    }

    /// Where the line just heard starts; within a second of its start, the line before, so asking
    /// again goes back one more.
    static func lineStart(before time: Double, in cues: [SubtitleCue]) -> Double? {
        cues.last { $0.start < time - 1 }?.start
    }

    /// The cue showing at a moment, if any.
    static func cue(at time: Double, in cues: [SubtitleCue]) -> SubtitleCue? {
        // Bilingual subtitles are often two cues with the same start: both show. A cue that only
        // runs on into the next one (loose timing) gives way to it, as before.
        var low = 0, high = cues.count - 1, found = -1
        while low <= high {
            let mid = (low + high) / 2
            if cues[mid].start <= time { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        guard found >= 0 else { return nil }
        guard let latest = cues[max(0, found - 7)...found].last(where: { $0.end > time }) else { return nil }
        let together = cues[max(0, found - 7)...found].filter { $0.end > time && abs($0.start - latest.start) < 0.05 }
        guard together.count > 1 else { return latest }
        return SubtitleCue(start: latest.start, end: together.map(\.end).min() ?? latest.end,
                           text: together.map(\.text).joined(separator: "\n"))
    }

    /// WebVTT writes "&", "<" and ">" in the text as "&amp;", "&lt;" and "&gt;", and many files
    /// use "&nbsp;" and "&quot;" too: show the characters, not the codes.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named = ["&lt;": "<", "&gt;": ">", "&nbsp;": "\u{00A0}", "&quot;": "\"", "&apos;": "'",
                     "&lrm;": "\u{200E}", "&rlm;": "\u{200F}", "&#39;": "'"]
        let out = named.reduce(text) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
        return out.replacingOccurrences(of: "&amp;", with: "&")   // last, so "&amp;lt;" stays "&lt;"
    }

    /// Subtitle files next to a video: "Film.srt", "Film.en.srt", "Film.zh.vtt".
    static func sidecars(for video: URL) -> [URL] {
        let folder = video.deletingLastPathComponent()
        if let inSubsFolder = subsFolderSidecars(for: video) { return inSubsFolder }
        let base = video.deletingPathExtension().lastPathComponent
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return sidecarNames(for: base, in: names).map { folder.appendingPathComponent($0) }
    }

    /// The subtitle names that belong to a video called `base`, best first: one in a language you
    /// read ("Episode 1.chs.ass" for Chinese), then one with no language in its name, then the rest;
    /// shortest first within each. "Episode 1.srt" and "Episode 1.en.srt" belong to "Episode 1";
    /// "Episode 10.srt" does not.
    static func sidecarNames(for base: String, in names: [String], preferring languages: [String] = Locale.preferredLanguages) -> [String] {
        let wanted = base.lowercased()
        let matching = names.filter { name in
            guard extensions.contains((name as NSString).pathExtension.lowercased()) else { return false }
            return suffix(of: name, after: base) != nil
        }
        func rank(_ name: String) -> Int {
            let tag = String((name as NSString).deletingPathExtension.lowercased().dropFirst(wanted.count))
            let parts = Set(tag.split(whereSeparator: { ".-_& ()[]（）【】".contains($0) }).map(String.init))
            if parts.isEmpty { return languages.count * 2 }
            // a file in the script you read (简体 for zh-Hans) before one in the other script (繁體)
            for (i, language) in languages.enumerated() {
                // "zh-Hant" carries the plain "zh" too: a tag naming the other script never counts as yours
                let otherScript = languageNames(language, anyScript: true).subtracting(languageNames(language))
                if !languageNames(language).isDisjoint(with: parts), otherScript.isDisjoint(with: parts) { return i * 2 }
                if !languageNames(language, anyScript: true).isDisjoint(with: parts) { return i * 2 + 1 }
            }
            return languages.count * 2 + 1
        }
        return matching.sorted { (rank($0), $0.count) < (rank($1), $1.count) }
    }

    /// What subtitle files call a language in their names: "en", "eng", "english"; for Chinese also "chs",
    /// "简体" and the like, only those of the script you read unless `anyScript`; for Japanese "jpn", "日本語".
    static func languageNames(_ identifier: String, anyScript: Bool = false) -> Set<String> {
        let language = Locale(identifier: identifier).language
        guard let code = language.languageCode else { return [] }
        var names: Set<String> = [code.identifier.lowercased()]
        if let three = code.identifier(.alpha3) { names.insert(three.lowercased()) }
        if let english = Locale(identifier: "en").localizedString(forLanguageCode: code.identifier) { names.insert(english.lowercased()) }
        if code.identifier == "zh" {
            names.formUnion(["chi", "zho", "中文", "中字"])
            let simplified: Set<String> = ["chs", "sc", "cn", "gb", "hans", "简体", "簡體", "简中", "簡中", "简", "简体中文", "簡體中文"]
            let traditional: Set<String> = ["cht", "tc", "tw", "hk", "big5", "hant", "繁体", "繁體", "繁中", "繁", "繁体中文", "繁體中文"]
            let region = language.region?.identifier
            let readsTraditional = language.script?.identifier == "Hant" || ["TW", "HK", "MO"].contains(region ?? "")
            if anyScript { names.formUnion(simplified.union(traditional)) }
            else { names.formUnion(readsTraditional ? traditional : simplified) }
        }
        if code.identifier == "ja" { names.formUnion(["jp", "jap", "日本語", "日语", "日文", "日字"]) }
        return names
    }

    static func load(_ url: URL) -> [SubtitleCue]? {
        // Never read a subtitle file that is still only in iCloud: that would download
        // it on whichever thread called this, usually the main one.
        guard !ICloudDownload.isOnlyInICloud(url),
              let data = try? Data(contentsOf: url), let text = decode(data) else { return nil }
        let cues = parse(separatingCues(text))
        return cues.isEmpty ? nil : cues
    }
}

/// The user's choices, with their defaults.
enum Prefs {
    static let roomLight = "roomLightFollowsVideo"
    static let autoNext = "playNextAutomatically"
    static let subtitleScale = "subtitleScale"
    static let volume = "volume"
    static let bedtime = "bedtime"
    static let fillScreen = "fillFullScreen"
    static let hideSounds = "hideSoundDescriptions"

    static func register() {
        UserDefaults.standard.register(defaults: [roomLight: true, autoNext: true, subtitleScale: 1.0, volume: 1.0, bedtime: -1])
    }

    static func flag(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
    static func toggle(_ key: String) { UserDefaults.standard.set(!flag(key), forKey: key) }
}

/// The arithmetic behind the Tonight screen: bars as long as the time left, drawn on a clock.
enum Tonight {
    /// Points per minute so the longest bar fits the width, but never more than `maximum`.
    static func pointsPerMinute(longest minutes: Double, width: Double, maximum: Double = 14) -> Double {
        guard minutes > 0, width > 0 else { return maximum }
        return min(maximum, width / minutes)
    }

    /// The marks to draw: every half hour, or only every hour, two, … when `spacing`, the points
    /// between half hours, leaves no room for their times side by side. Bedtime is always one of them.
    static func marks(after now: Date, within minutes: Double, spacing: Double, bedtime: Date? = nil, calendar: Calendar = .current) -> [Date] {
        let room = 62.0, all = halfHours(after: now, within: minutes, calendar: calendar)
        let step = [1, 2, 4, 6, 8, 12].first { Double($0) * spacing >= room } ?? 24
        return all.filter { mark in
            if let bedtime {
                let away = mark.timeIntervalSince(bedtime) / 1800 * spacing
                if abs(away) < 1 { return true }
                if away > -room, away < room + 20 { return false }
            }
            let parts = calendar.dateComponents([.hour, .minute], from: mark)
            return ((parts.hour ?? 0) * 2 + (parts.minute ?? 0) / 30) % step == 0
        }
    }

    /// The half-hour marks after `now` and up to `minutes` later (21:37 → 22:00, 22:30 …).
    static func halfHours(after now: Date, within minutes: Double, calendar: Calendar = .current) -> [Date] {
        guard minutes > 0 else { return [] }
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        var start = parts
        start.minute = (parts.minute ?? 0) < 30 ? 30 : 0
        guard var mark = calendar.date(from: start) else { return [] }
        if (parts.minute ?? 0) >= 30 { mark = mark.addingTimeInterval(3600) }
        if mark <= now { mark = mark.addingTimeInterval(1800) }
        let end = now.addingTimeInterval(minutes * 60)
        var marks: [Date] = []
        while mark <= end && marks.count < 48 {
            marks.append(mark)
            mark = mark.addingTimeInterval(1800)
        }
        return marks
    }

    /// The clock time a video would end if started now, in the Mac's own time format (21:44 or 9:44 PM).
    static func clock(_ date: Date, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// The screen's heading for the time of day: the app is made for the evening, but says so honestly.
    static func heading(at date: Date, calendar: Calendar = .current) -> String {
        let hour = calendar.component(.hour, from: date)
        switch hour {
        case 5..<12: return "This morning"
        case 12..<17: return "This afternoon"
        default: return "Tonight"
        }
    }

    /// "4 videos to finish", "1 video to finish".
    static func countLabel(_ count: Int) -> String {
        count == 1 ? "1 video to finish" : "\(count) videos to finish"
    }

    /// "2 more on “T7”, which is not connected."; `disks` has one name for each video.
    static func elsewhereLabel(_ disks: [String]) -> String? {
        guard let first = disks.first else { return nil }
        let names = Set(disks)
        return "\(disks.count) more on " + (names.count == 1 ? "“\(first)”, which is not connected." : "\(names.count) disks that are not connected.")
    }

    /// Which of `count` rows are on screen when `fit` fit, scrolled down by `offset` rows.
    static func visibleRows(count: Int, fit: Int, offset: Int) -> Range<Int> {
        let fit = max(1, fit)
        let start = min(max(0, offset), max(0, count - fit))
        return start..<min(count, start + fit)
    }

    /// What the heading adds when some rows are off screen.
    static func moreLabel(above: Int, below: Int) -> String? {
        switch (above, below) {
        case (0, 0): return nil
        case (0, _): return "scroll for \(below) more"
        case (_, 0): return "\(above) above"
        default: return "\(above) above, \(below) below"
        }
    }
}
