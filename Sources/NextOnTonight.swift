import AVFoundation

/// When an episode ends, the next one waits on the Tonight screen, so a series does not
/// disappear from it between two evenings.
extension ResumeStore {
    /// Clips from a camera or a phone follow each other too, but nobody is waiting to see the next one.
    static let shortestEpisode: Double = 5 * 60

    /// Puts a video that has not been started on Tonight.
    func wait(for url: URL, duration: Double, now: Date = Date()) {
        guard duration.isFinite, duration >= Self.shortestEpisode, position(for: url) == nil else { return }
        put(position: 0, duration: duration, for: url, now: now)
    }

    /// Its length is read in the background; a video only in iCloud is left alone, as reading it would download it.
    func waitForNext(after url: URL) {
        guard let next = Series.next(after: url), Series.isSameSeries(url, next), !ICloudDownload.isOnlyInICloud(next) else { return }
        Task { @MainActor in
            guard let duration = try? await AVURLAsset(url: next).load(.duration) else { return }
            wait(for: next, duration: duration.seconds)
            NotificationCenter.default.post(name: Self.nextIsWaiting, object: nil)
        }
    }

    static let nextIsWaiting = Notification.Name("TonightNextIsWaiting")
}

extension Series {
    /// Several episodes opened or dropped together start at the first one, in Next's order,
    /// not at whichever Finder happened to name first.
    static func inOrder(_ urls: [URL]) -> [URL] {
        urls.sorted { orderKey($0.lastPathComponent).localizedStandardCompare(orderKey($1.lastPathComponent)) == .orderedAscending }
    }

    static func firstVideo(of urls: [URL]) -> URL? { inOrder(urls).first(where: VideoKind.isVideo) ?? urls.first }

    /// Whether the next file continues this one, rather than only being next in a folder such as Downloads:
    /// both names begin the same way up to a number ("Show S01E01", "Show S01E02") or are both numbered ("01 Pilot").
    static func isSameSeries(_ a: URL, _ b: URL) -> Bool {
        func lead(_ url: URL) -> String? {
            let name = url.deletingPathExtension().lastPathComponent.lowercased()
            guard let digit = name.firstIndex(where: { $0.isNumber || "一二三四五六七八九十".contains($0) }) else { return nil }
            return String(name[..<digit])
        }
        guard let first = lead(a), let second = lead(b) else { return false }
        return first == second
    }
}
