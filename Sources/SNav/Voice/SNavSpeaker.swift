import AVFoundation
import Combine
import Foundation

/// Speaks a `NavController`'s announcements (DESIGN N6) in the route's language with the system's text-to-speech and
/// the clearest voice for it (`SNavVoices`); a newer text cuts off one still being spoken. `muted` stops it and may
/// change at any time.
///
/// On iOS, with `audioSession` on (the default), the speaker sets the app's audio session for each line
/// (`SNavAudioSessionRule`): the playback category (speech goes on with the ring switch on silent, with the screen
/// locked and with another app in front — the app needs the `audio` background mode for the last two, N12), other
/// audio lowered while a line is spoken, and the session given back when the last line ended or was cut off, so music
/// returns to its volume. With `audioSession` off the session is left as the app set it (an app that plays audio of
/// its own and manages its session). macOS has no audio session.
@MainActor
public final class SNavSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    public let nav: NavController
    /// Nothing is spoken while muted. Muting also stops the line being spoken and drops what is queued.
    public var muted = false {
        didSet { if muted, !oldValue { synthesizer.stopSpeaking(at: .immediate) } }
    }
    /// iOS: sNav sets the audio session for each line and gives it back after (see the class).
    public let audioSession: Bool
    private var session: SNavAudioSessionRule
    /// Speech rate (AVSpeechUtterance's), the system's default when nil.
    public var rate: Float?
    /// Speak "Return to the route" (sNav's own line, in the route's language, after the text being spoken) when the
    /// vehicle is off the route with no connection (DESIGN N34).
    public var speakReturnToRoute = true
    /// Speak speed cameras (DESIGN N58): "Speed camera ahead" (with the limit when known), "Average speed check",
    /// "End of average speed check", once per camera, after the text being spoken. Only when the controller gives
    /// camera events, that is with speed cameras on (`NavController.setSpeedCameras(true)`); default true.
    public var speedCameraVoice = true
    /// Speak traffic events ahead on the route (DESIGN N63): "Road closed ahead", "Accident ahead", "Road works ahead",
    /// "Slow traffic ahead" by the event's kind, at 2 km and again at 500 m, after the text being spoken. Only while
    /// live traffic is on (`NavController.trafficOnRoute`); default true.
    public var trafficVoice = true
    public private(set) var voice: AVSpeechSynthesisVoice?

    private let synthesizer = AVSpeechSynthesizer()
    /// The clearest voice of each language, found off the main thread (listing the system's voices can take long the
    /// first time).
    private var chosen: [String: AVSpeechSynthesisVoice] = [:]
    private var choosing: Set<String> = []
    private var bag = Set<AnyCancellable>()
    /// The lines given to the voice, in order (tests).
    private(set) var said: [String] = []
    /// Lines recorded, never spoken (tests).
    var silent = false

    /// `audioSession` false: the audio session is the app's, sNav never sets, activates or gives it back.
    public init(nav: NavController, audioSession: Bool = true) {
        self.nav = nav
        self.audioSession = audioSession
        session = SNavAudioSessionRule(enabled: audioSession)
        super.init()
        synthesizer.delegate = self
    }

    public func attach() {
        // A second attach (the view's voice turned on again) never speaks twice.
        bag.removeAll()
        nav.onAnnouncement.sink { [weak self] a in self?.say(a.text) }.store(in: &bag)
        nav.onRoute.sink { [weak self] r in self?.prepare(r.language) }.store(in: &bag)
        nav.onReturnToRoute.sink { [weak self] _ in
            guard let self, self.speakReturnToRoute else { return }
            self.say(SNavTexts(language: self.nav.route?.language ?? "en-US").returnToRoute, interrupt: false)
        }.store(in: &bag)
        nav.onSpeedCameraAhead.sink { [weak self] c in
            guard let self, self.speedCameraVoice else { return }
            let t = SNavTexts(language: self.nav.route?.language ?? "en-US")
            self.say(t.speedCameraLine(c, miles: self.nav.units == "miles"), interrupt: false)
        }.store(in: &bag)
        nav.onTrafficAhead.sink { [weak self] t in
            guard let self, self.trafficVoice, self.nav.trafficOnRoute else { return }
            self.say(SNavTexts(language: self.nav.route?.language ?? "en-US").trafficLine(kind: t.kind), interrupt: false)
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
        lineEnded(stillSpeaking: false)
    }

    /// Speaks `text` in the route's language: now, cutting off a text still being spoken, or with `interrupt` false
    /// after it (sNav's own lines in continuous mode never cut off a maneuver).
    public func say(_ text: String, interrupt: Bool = true) {
        guard !muted, !text.isEmpty else { return }
        said.append(text)
        if silent { return }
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
        if session.lineStarts() { SNavAudioSessionRule.activate() }
        synthesizer.speak(u)
    }

    /// A line ended or was cut off: the session is given back once nothing more is being spoken or queued.
    private func lineEnded(stillSpeaking: Bool) {
        if session.lineEnded(stillSpeaking: stillSpeaking) { SNavAudioSessionRule.deactivate() }
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.lineEnded(stillSpeaking: self.synthesizer.isSpeaking) }
    }

    /// A line cut off (muted, a newer instruction, `detach`): as one that ended — up to 0.2.6 a line cut off by
    /// `muted` left the other audio lowered until the next line ended.
    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.lineEnded(stillSpeaking: self.synthesizer.isSpeaking) }
    }
}

/// What the speaker does with the app's audio session (iOS), decided without the session so it can be checked: which
/// session it asks for, when it activates it and when it gives it back.
struct SNavAudioSessionRule: Equatable {
    /// False (`SNavSpeaker(audioSession: false)`): the session is the app's; nothing is ever set, activated or given
    /// back.
    let enabled: Bool
    /// The session is held for a line being spoken.
    private(set) var active = false

    init(enabled: Bool) { self.enabled = enabled }

    /// A line is about to be spoken: true when the session is to be set and activated (each line; setting it again
    /// is cheap and takes it back after another part of the app changed it).
    mutating func lineStarts() -> Bool {
        guard enabled else { return false }
        active = true
        return true
    }

    /// A line ended or was cut off; `stillSpeaking`: another one is being spoken or queued. True when the session is
    /// to be given back: only one sNav activated, and only after the last line.
    mutating func lineEnded(stillSpeaking: Bool) -> Bool {
        guard enabled, active, !stillSpeaking else { return false }
        active = false
        return true
    }

    /// The session asked for: playback (heard with the ring switch on silent and, with the app's `audio` background
    /// mode, with the screen locked), the mode of spoken prompts, other audio lowered while a line is spoken and
    /// spoken audio of other apps (a podcast, an audio book) paused instead of talked over.
    static func activate() {
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? s.setActive(true)
        #endif
    }

    /// Given back with the others told, so they return to their volume or resume.
    static func deactivate() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}
