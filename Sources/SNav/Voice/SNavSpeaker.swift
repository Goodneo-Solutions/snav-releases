import AVFoundation
import Combine
import Foundation

/// Speaks a `NavController`'s announcements (DESIGN N6) in the route's language with the system's text-to-speech and
/// the clearest voice for it (`SNavVoices`); a newer text cuts off one still being spoken. `muted` stops it. On iOS
/// other audio is lowered while a text is spoken (the app needs the `audio` background mode to speak with the screen
/// off, N12).
@MainActor
public final class SNavSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    public let nav: NavController
    public var muted = false {
        didSet { if muted { synthesizer.stopSpeaking(at: .immediate) } }
    }
    /// Speech rate (AVSpeechUtterance's), the system's default when nil.
    public var rate: Float?
    /// Speak "Return to the route" (sNav's own line, in the route's language, after the text being spoken) when the
    /// vehicle is off the route with no connection (DESIGN N34).
    public var speakReturnToRoute = true
    public private(set) var voice: AVSpeechSynthesisVoice?

    private let synthesizer = AVSpeechSynthesizer()
    /// The clearest voice of each language, found off the main thread (listing the system's voices can take long the
    /// first time).
    private var chosen: [String: AVSpeechSynthesisVoice] = [:]
    private var choosing: Set<String> = []
    private var bag = Set<AnyCancellable>()

    public init(nav: NavController) {
        self.nav = nav
        super.init()
        synthesizer.delegate = self
    }

    public func attach() {
        nav.onAnnouncement.sink { [weak self] a in self?.say(a.text) }.store(in: &bag)
        nav.onRoute.sink { [weak self] r in self?.prepare(r.language) }.store(in: &bag)
        nav.onReturnToRoute.sink { [weak self] _ in
            guard let self, self.speakReturnToRoute else { return }
            self.say(SNavTexts(language: self.nav.route?.language ?? "en-US").returnToRoute, interrupt: false)
        }.store(in: &bag)
        prepare(nav.route?.language ?? navLanguageForDevice())
    }

    /// Finds the clearest voice for `language` ahead of the first text.
    public func prepare(_ language: String) {
        guard chosen[language] == nil, !choosing.contains(language) else { return }
        choosing.insert(language)
        Task { [weak self] in
            let id = await Task.detached(priority: .utility) { SNavVoices.voice(for: language)?.identifier }.value
            guard let self else { return }
            self.choosing.remove(language)
            if let id, let v = AVSpeechSynthesisVoice(identifier: id) { self.chosen[language] = v }
        }
    }

    public func detach() {
        bag.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
        deactivateAudio()
    }

    /// Speaks `text` in the route's language: now, cutting off a text still being spoken, or with `interrupt` false
    /// after it (sNav's own lines in continuous mode never cut off a maneuver).
    public func say(_ text: String, interrupt: Bool = true) {
        guard !muted, !text.isEmpty else { return }
        let lang = nav.route?.language ?? "en-US"
        prepare(lang)
        // Until the clearest voice is found (listing the voices can hold the thread for long the first time): the
        // default voice when the route speaks the device's language, else the system's voice for the language.
        if let v = chosen[lang] {
            voice = v
        } else if SNavVoices.base(lang) == SNavVoices.base(Locale.preferredLanguages.first ?? "") {
            voice = nil
        } else {
            voice = AVSpeechSynthesisVoice(language: SNavVoices.systemLanguages(for: lang).first)
        }
        let u = AVSpeechUtterance(string: text)
        u.voice = voice
        if let rate { u.rate = rate }
        if interrupt, synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        activateAudio()
        synthesizer.speak(u)
    }

    private func activateAudio() {
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? s.setActive(true)
        #endif
    }

    private func deactivateAudio() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in if !self.synthesizer.isSpeaking { self.deactivateAudio() } }
    }
}
