import Foundation

/// Tidying the Movies folder should not lose your place. Each unfinished video is remembered as a
/// macOS bookmark too, which still finds the file after it is renamed or moved.
extension ResumeStore {
    static let filesKey = "videoFiles"
    private var files: [String: Data] { (defaults.dictionary(forKey: Self.filesKey) ?? [:]).compactMapValues { $0 as? Data } }

    func rememberFile(_ url: URL) {
        let key = Self.key(url)
        guard files[key] == nil, let bookmark = try? url.bookmarkData() else { return }
        let listed = Set(entries().map(\.path))
        var kept = files.filter { listed.contains($0.key) }
        kept[key] = bookmark
        defaults.set(kept, forKey: Self.filesKey)
    }

    /// Gives videos that are no longer where they were their new path. One on a disk that is not
    /// connected is left alone, and so is one in the Trash.
    func followMovedFiles() {
        var known = files
        for entry in entries() where !FileManager.default.fileExists(atPath: entry.path) && Self.missingDisk(entry.path) == nil {
            var stale = false
            guard let bookmark = known[entry.path],
                  let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale),
                  FileManager.default.fileExists(atPath: url.path), !url.pathComponents.contains(".Trash"), VideoKind.isVideo(url) else { continue }
            if position(for: url) == nil {
                put(position: entry.position, duration: entry.duration, for: url, now: Date(timeIntervalSince1970: entry.savedAt))
            }
            forget(URL(fileURLWithPath: entry.path))
            known[entry.path] = nil
            known[Self.key(url)] = (try? url.bookmarkData()) ?? bookmark
            defaults.set(known, forKey: Self.filesKey)
        }
    }

    /// "T7" for "/Volumes/T7/Films/a.mp4" while that disk is not connected; nil otherwise.
    static func missingDisk(_ path: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String? {
        let parts = path.split(separator: "/", maxSplits: 2).map(String.init)
        guard parts.count == 3, parts[0] == "Volumes", !exists("/Volumes/\(parts[1])") else { return nil }
        return parts[1]
    }
}
