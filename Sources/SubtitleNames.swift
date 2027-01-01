import Foundation

extension Subtitles {
    /// What follows the video's name in a subtitle's name, when the file belongs to that video:
    /// "" for "Film.srt", ".en" for "Film.en.srt", "_zh" for "Film_zh.srt", " (English)" for "Film (English).srt".
    /// nil for "Film 2.srt" or "Episode 10.srt" beside "Episode 1.mp4": those are another video's.
    static func suffix(of name: String, after base: String) -> String? {
        let stem = (name as NSString).deletingPathExtension.lowercased(), wanted = base.lowercased()
        guard stem.hasPrefix(wanted) else { return nil }
        let rest = String(stem.dropFirst(wanted.count))
        if rest.isEmpty || rest.hasPrefix(".") { return rest }
        guard let first = rest.first, "_-([（【 ".contains(first) else { return nil }
        let words = rest.split { "_-.,&()[]（）【】 ".contains($0) }.map(String.init)
        return !words.isEmpty && words.allSatisfy(everyLanguage.contains) ? rest : nil
    }

    /// Every language by its codes and its English name, and the names Chinese and Japanese subtitles use.
    private static let everyLanguage: Set<String> = Locale.LanguageCode.isoLanguageCodes.reduce(into: ["sdh", "cc", "forced"]) {
        $0.formUnion(languageNames($1.identifier, anyScript: true))
    }
}
