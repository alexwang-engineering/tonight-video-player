import Foundation

/// The name to show for a video. "01.mp4" or "Episode 3.mp4" says nothing by itself, so its folder
/// goes in front ("Planet Earth · 01"), and the show too when the folder is only a season.
func displayName(_ url: URL) -> String {
    func saysNothing(_ name: String) -> Bool {
        let words = name.lowercased().split { !$0.isLetter }.map(String.init)
        let plain: Set<String> = ["episode", "ep", "e", "s", "season", "series", "part", "disc", "cd", "video", "第", "集", "话", "話", "季", "期"]
        return words.allSatisfy { word in
            plain.contains(word) || word.allSatisfy { "第集话話季期一二三四五六七八九十零两".contains($0) }
        }
    }
    let name = withoutReleaseTags(url.deletingPathExtension().lastPathComponent)
    guard saysNothing(name) else { return name }
    let folder = url.deletingLastPathComponent(), show = folder.deletingLastPathComponent().lastPathComponent
    let parts = saysNothing(folder.lastPathComponent) ? [show, folder.lastPathComponent, name] : [folder.lastPathComponent, name]
    return parts.filter { !$0.isEmpty && $0 != "/" }.joined(separator: " · ")
}

/// "The.Show.S01E02.1080p.WEB-DL.x264-GRP" is "The Show S01E02": what comes from the first technical
/// word on says how the file was made, not what it is. Other names stay exactly as they are.
func withoutReleaseTags(_ name: String) -> String {
    let tag = #"(?i)[ ._\-\[(]+(480p|576p|720p|1080[pi]|2160p|4320p|uhd|web-?dl|web-?rip|blu-?ray|bdrip|brrip|dvdrip|hdtv|hdrip|remux|[xh]\.?26[45]|hevc|xvid)(?![a-z0-9])"#
    guard let cut = name.range(of: tag, options: .regularExpression), cut.lowerBound > name.startIndex else { return name }
    let title = String(name[..<cut.lowerBound])
    return title.contains(" ") ? title : title.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
}
