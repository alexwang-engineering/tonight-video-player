import Foundation

extension Subtitles {
    /// Subtitles for the deaf and hard of hearing describe sounds: "[DOOR CREAKS]", "(sighs)".
    /// The text without them, for when you only need the words; "" when nothing else was said.
    static func withoutSounds(_ text: String) -> String {
        text.replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)|（[^）]*）|【[^】]*】"#, with: " ", options: .regularExpression)
            .components(separatedBy: "\n")
            .map { $0.split(separator: " ").joined(separator: " ") }
            .filter { $0.contains { $0.isLetter || $0.isNumber || $0.isPunctuation && !"-–—:♪".contains($0) } }
            .joined(separator: "\n")
    }
}
