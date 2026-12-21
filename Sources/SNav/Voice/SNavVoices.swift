import AVFoundation
import Foundation
import STTS

/// Chooses the clearest system voice for a navigation language (DESIGN N15; product owner rule: never the first one
/// listed). Since sNav 0.2.20 the choice is sTTS's (`STtsVoices`, the same rules on every platform: the language's own
/// region first, then quality; novelty voices never); this type keeps sNav 0.2.19's calls over it. Personal voices are
/// still never chosen here, as in 0.2.19.
@available(*, deprecated, message: "use STtsVoices (sTTS), or SNavSpeaker.voicesFor / preferVoice")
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

        /// The candidate as sTTS's voice.
        var stts: STtsVoice {
            let q: STtsVoiceQuality
            switch quality {
            case .default: q = .normal
            case .enhanced: q = .high
            case .premium: q = .veryHigh
            }
            var f: Set<String> = []
            if novelty { f.insert("novelty") }
            if personal { f.insert("personal") }
            return STtsVoice(identifier: identifier, name: name, locale: language, quality: q, features: f)
        }
    }

    /// Voices made for fun or effect: never chosen, whatever their quality (sTTS's list holds these and more).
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

    /// The clearest of `voices` for `language` (`STtsVoices.choose`), nil when none speaks it. Serbian in Latin script
    /// is read by a Croatian voice when there is no Serbian one.
    public static func best(for language: String, among voices: [Candidate]) -> Candidate? {
        let usable = voices.filter { !$0.personal && !noveltyNames.contains($0.name) }
        guard let v = STtsVoices.choose(usable.map(\.stts), for: language) else { return nil }
        return usable.first { $0.identifier == v.identifier }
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
