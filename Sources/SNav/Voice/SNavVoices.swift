import AVFoundation
import Foundation

/// Chooses the clearest system voice for a navigation language (DESIGN N15; product owner rule: never the first one
/// listed). Voices of the language's own region first, then any region of the language; among them premium before
/// enhanced before default quality; novelty and personal voices never.
public enum SNavVoices {
    /// A voice as the choice sees it (`AVSpeechSynthesisVoice`'s fields), so the rule can be tested.
    public struct Candidate: Equatable {
        public enum Quality: Int, Comparable {
            case `default` = 1, enhanced = 2, premium = 3
            public static func < (a: Quality, b: Quality) -> Bool { a.rawValue < b.rawValue }
        }
        public var identifier: String
        public var name: String
        /// BCP 47, as the system names it (`en-US`, `zh-CN`, `sr-RS`…).
        public var language: String
        public var quality: Quality
        public var novelty: Bool
        public var personal: Bool
        public init(identifier: String, name: String, language: String, quality: Quality, novelty: Bool = false, personal: Bool = false) {
            self.identifier = identifier; self.name = name; self.language = language; self.quality = quality
            self.novelty = novelty; self.personal = personal
        }
    }

    /// Voices made for fun or effect: never chosen, whatever their quality.
    public static let noveltyNames: Set<String> = [
        "Eddy", "Flo", "Grandma", "Grandpa", "Reed", "Rocko", "Sandy", "Shelley", "Albert", "Bad News", "Bells", "Boing",
        "Bubbles", "Cellos", "Good News", "Jester", "Organ", "Superstar", "Trinoids", "Whisper", "Wobble", "Zarvox",
        "Junior", "Ralph", "Fred", "Kathy",
    ]

    /// The system languages a navigation language is spoken in, best first (sPath's tags are not always the
    /// system's: `sr-Latn` is Serbian, `zh-TW` Mandarin in Taiwan).
    public static func systemLanguages(for language: String) -> [String] {
        switch language {
        case "sr-Latn": return ["sr-RS", "sr"]
        case "zh-TW": return ["zh-TW", "zh-HK"]
        case "zh-CN": return ["zh-CN"]
        default: return [language]
        }
    }

    static func base(_ tag: String) -> String { String(tag.split(separator: "-").first ?? Substring(tag)).lowercased() }

    static func isNovelty(_ c: Candidate) -> Bool {
        if c.novelty || c.personal { return true }
        let first = c.name.components(separatedBy: " (").first ?? c.name
        return noveltyNames.contains(first) || noveltyNames.contains(c.name)
    }

    /// The clearest of `voices` for `language`, nil when none speaks it. Serbian in Latin script is read by a Croatian
    /// voice when there is no Serbian one (Apple's systems have Croatian and no Serbian).
    public static func best(for language: String, among voices: [Candidate]) -> Candidate? {
        if let c = bestSpeaking(language, among: voices) { return c }
        return language == "sr-Latn" ? bestSpeaking("hr-HR", among: voices) : nil
    }

    static func bestSpeaking(_ language: String, among voices: [Candidate]) -> Candidate? {
        let usable = voices.filter { !isNovelty($0) }
        let wanted = systemLanguages(for: language).map { $0.lowercased() }
        func rank(_ c: Candidate) -> Int? {
            let l = c.language.lowercased()
            if let i = wanted.firstIndex(of: l) { return i }
            // Same language, another region (pt-BR for pt-PT only when no pt-PT voice is there).
            if base(l) == base(language == "sr-Latn" ? "sr" : language) { return wanted.count }
            return nil
        }
        return usable
            .compactMap { c in rank(c).map { (c, $0) } }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 < b.1 }
                if a.0.quality != b.0.quality { return a.0.quality > b.0.quality }
                return a.0.name < b.0.name
            }
            .first?.0
    }

    /// The system's voices as candidates.
    public static func installed() -> [Candidate] {
        AVSpeechSynthesisVoice.speechVoices().map { v in
            var q: Candidate.Quality = v.quality == .enhanced ? .enhanced : .default
            if #available(iOS 16.0, macOS 13.0, *), v.quality == .premium { q = .premium }
            var novelty = false, personal = false
            if #available(iOS 17.0, macOS 14.0, *) {
                novelty = v.voiceTraits.contains(.isNoveltyVoice)
                personal = v.voiceTraits.contains(.isPersonalVoice)
            }
            return Candidate(identifier: v.identifier, name: v.name, language: v.language, quality: q, novelty: novelty, personal: personal)
        }
    }

    /// The clearest installed voice for `language`, else the system's voice for the language.
    public static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        if let c = best(for: language, among: installed()), let v = AVSpeechSynthesisVoice(identifier: c.identifier) { return v }
        return AVSpeechSynthesisVoice(language: systemLanguages(for: language).first)
    }
}
