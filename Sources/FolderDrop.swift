import Foundation

/// A folder dropped on the window.
extension Series {
    /// The episode to carry on with there, or else its first video. A show's folder that only holds
    /// season folders counts too: the season you are in, or else the first. `started`: keys of unfinished videos.
    static func video(in folder: URL, started: Set<String>) -> URL? {
        if let here = directVideo(in: folder, started: started) { return here }
        let found = subfolders(of: folder).compactMap { directVideo(in: $0, started: started) }
        return found.first { started.contains(ResumeStore.key($0)) } ?? found.first
    }

    /// Only whether there is one: cheap enough to ask while a drag hovers.
    static func holdsVideo(_ folder: URL) -> Bool {
        ([folder] + subfolders(of: folder)).contains { names(in: $0).contains(where: VideoKind.isVideoName) }
    }

    private static func directVideo(in folder: URL, started: Set<String>) -> URL? {
        let names = names(in: folder)
        let going = Set(names.filter { started.contains(ResumeStore.key(folder.appendingPathComponent($0))) })
        return startingPoint(in: names, started: going).map { folder.appendingPathComponent($0) }
    }

    private static func names(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    private static func subfolders(of folder: URL) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        return inOrder(all.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true })
    }
}
