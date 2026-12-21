import AVFoundation
import Combine
import Foundation
import STTS

/// Speaks a `NavController`'s announcements (DESIGN N6) in the route's language with sTTS (`STtsSpeaker`, the Swift
/// package `STTS`, from sNav 0.2.20): the clearest voice the device has for the language (`STtsVoices`), a newer text
/// cutting off one still being spoken — except a line of Superroute's back office (`Announcement.queue`, DESIGN N77),
/// said after it. `muted` stops it and may change at any time. sNav's speaker is sTTS's speaker
/// plus the navigation events (sTTS DESIGN T5); `stts` is that speaker, for the voice settings an app offers (the
/// voices of a language, the user's own voice, a preview).
///
/// On iOS, with `audioSession` on (the default), the speaker's engine sets the app's audio session for each line
/// (sTTS's `navigation` purpose, exactly sNav 0.2.19's session): the playback category in the `.voicePrompt` mode
/// (speech goes on with the ring switch on silent, with the screen locked and with another app in front — the app
/// needs the `audio` background mode for the last two, N12), other audio lowered while a line is spoken, and the
/// session given back when the last line ended or was cut off, so music returns to its volume. With `audioSession` off
/// the session is left as the app set it (an app that plays audio of its own and manages its session). macOS has no
/// audio session.
@MainActor
public final class SNavSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    public let nav: NavController
    /// sTTS's speaker that says the lines: its engine (`stts.tts`, rate, pitch, volume), the voices of a language
    /// (`voicesFor`), the user's own voice (`preferVoice`), a preview (`preview`).
    public let stts: STtsSpeaker
    /// Nothing is spoken while muted. Muting also stops the line being spoken and drops what is queued.
    public var muted: Bool {
        get { stts.muted }
        set { stts.muted = newValue }
    }
    /// iOS: the speaker's engine sets the audio session for each line and gives it back after (see the class).
    public let audioSession: Bool
    /// Speech rate in `AVSpeechUtterance.rate`'s scale as up to sNav 0.2.19 (0.5 the system's default, 1 the fastest),
    /// the system's default when nil. Kept for the apps that set it; it sets `speechRate`, sTTS's scale, so a value
    /// gives the same speed as before: `speechRate` = `rate` / 0.5 (`AVSpeechUtteranceDefaultSpeechRate`) up to the
    /// default, then 1 + (`rate` − 0.5) / 0.5 up to the fastest — that is 2 × `rate` (0.5 → 1, 1 → 2); a rate below
    /// 0.25 is spoken at 0.25 (sTTS's slowest, 0.5). Reads back the clamped value.
    @available(*, deprecated, message: "use speechRate (sTTS's scale: 1 the normal speed, 0.5 … 2); speechRate = 2 × rate")
    public var rate: Float? {
        get { rateGiven ? Float(Self.appleRate(stts.tts.rate)) : nil }
        set {
            rateGiven = newValue != nil
            stts.tts.rate = newValue.map { Self.sttsRate(Double($0)) } ?? STtsRange.normalRate
        }
    }
    private var rateGiven = false
    /// The speed of the lines, sTTS's scale (DESIGN T6 of sTTS): 1 the system's normal speed, 0.5 … 2, clamped.
    public var speechRate: Double {
        get { stts.tts.rate }
        set {
            stts.tts.rate = newValue
            rateGiven = true
        }
    }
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
    /// Speak the vehicle's limits (DESIGN N87, N88): "Height limit 3.8 metres ahead. Your vehicle is higher." at 1 km
    /// and 300 m before a stretch the vehicle exceeds, and once "This route uses a road your vehicle is not allowed on."
    /// when a route newly holds one; after the text being spoken. Default true.
    public var restrictionVoice = true
    /// The system voice of the route's language, as chosen for its lines (nil until it is chosen, or when the device
    /// has none).
    public var voice: AVSpeechSynthesisVoice? {
        stts.voiceFor(language).flatMap { AVSpeechSynthesisVoice(identifier: $0.identifier) }
    }

    private var bag = Set<AnyCancellable>()
    /// The lines given to the voice, in order (tests).
    private(set) var said: [String] = []
    /// Lines recorded, never spoken (tests).
    var silent = false

    /// `audioSession` false: the audio session is the app's, sNav never sets, activates or gives it back. `tts`: the
    /// engine, by default a system engine of sNav's own (`STtsEngine()`; its settings never change an app's other
    /// engines', sTTS DESIGN T3).
    public init(nav: NavController, audioSession: Bool = true, tts: STts? = nil) {
        self.nav = nav
        self.audioSession = audioSession
        stts = STtsSpeaker(tts: tts, language: nav.route?.language ?? "en-US", purpose: .navigation,
                           audioSession: audioSession)
        super.init()
    }

    /// The route's language (the language of every line).
    private var language: String { nav.route?.language ?? "en-US" }

    public func attach() {
        // A second attach (the view's voice turned on again) never speaks twice.
        bag.removeAll()
        stts.attach()
        // A line of Superroute's back office (`queue`, N77) waits for the line being said; the route's own cut it.
        nav.onAnnouncement.sink { [weak self] a in self?.say(a.text, interrupt: !a.queue) }.store(in: &bag)
        nav.onRoute.sink { [weak self] r in self?.prepare(r.language) }.store(in: &bag)
        nav.onReturnToRoute.sink { [weak self] _ in
            guard let self, self.speakReturnToRoute else { return }
            self.say(SNavTexts(language: self.language).returnToRoute, interrupt: false)
        }.store(in: &bag)
        nav.onSpeedCameraAhead.sink { [weak self] c in
            guard let self, self.speedCameraVoice else { return }
            let t = SNavTexts(language: self.language)
            self.say(t.speedCameraLine(c, miles: self.nav.units == "miles"), interrupt: false)
        }.store(in: &bag)
        nav.onTrafficAhead.sink { [weak self] t in
            guard let self, self.trafficVoice, self.nav.trafficOnRoute else { return }
            self.say(SNavTexts(language: self.language).trafficLine(kind: t.kind), interrupt: false)
        }.store(in: &bag)
        nav.onRestrictionAhead.sink { [weak self] r in
            guard let self, self.restrictionVoice else { return }
            self.say(SNavTexts(language: self.language).restrictionLine(r.restriction, miles: self.nav.units == "miles"), interrupt: false)
        }.store(in: &bag)
        nav.onRouteRestricted.sink { [weak self] _ in
            guard let self, self.restrictionVoice else { return }
            self.say(SNavTexts(language: self.language).routeRestricted, interrupt: false)
        }.store(in: &bag)
        prepare(nav.route?.language ?? navLanguageForDevice())
    }

    /// Finds the clearest voice for `language` ahead of the first text (off the main thread: listing the system's
    /// voices can take long the first time).
    public func prepare(_ language: String) {
        let s = stts
        Task { await s.prepare(language) }
    }

    public func detach() {
        bag.removeAll()
        stts.detach()
    }

    /// Speaks `text` in the route's language: now, cutting off a text still being spoken, or with `interrupt` false
    /// after it (sNav's own lines in continuous mode never cut off a maneuver).
    public func say(_ text: String, interrupt: Bool = true) {
        guard !muted, !text.isEmpty else { lines[text] = nil; return }
        said.append(text)
        saidInterrupt.append(interrupt)
        if silent { return }
        let task = stts.say(text, language: language, interrupt: interrupt)
        lines[text] = task
    }

    /// Returns once the last line given with `text` has been said (true), or at once false when it was not given to
    /// the voice (muted, no voice, not said). The view's `end` banner leaves after it (DESIGN N78).
    public func whenSaid(_ text: String) async -> Bool {
        guard let task = lines[text], let u = await task.value else { return false }
        _ = await u.done()
        return true
    }

    /// The last line given for each text (`whenSaid`); a few at most.
    private var lines: [String: Task<STtsUtterance?, Never>] = [:] {
        didSet { if lines.count > 16 { lines.removeAll() } }
    }
    /// Whether each line of `said` cut off the line before it (tests).
    private(set) var saidInterrupt: [Bool] = []

    /// The voices that may speak `language`, clearest first (a settings screen's list).
    public func voicesFor(_ language: String) async -> [STtsVoice] { await stts.voicesFor(language) }

    /// Speaks `language` with `voice` (the user's choice; the app keeps it and passes it again at the next start); nil:
    /// the clearest again.
    public func preferVoice(_ language: String, _ voice: STtsVoice?) { stts.preferVoice(language, voice) }

    /// Lets the user hear `language`'s voice (the speaker's, or `voice`) say `text` (by default a sample sentence),
    /// even while muted; nil when the device has no voice for the language.
    @discardableResult
    public func preview(_ language: String, voice: STtsVoice? = nil, text: String? = nil) async -> STtsUtterance? {
        await stts.preview(language, voice: voice, text: text)
    }

    /// `AVSpeechUtterance.rate` (the system's scale) of an sTTS rate, as sTTS gives it to the system (DESIGN T6).
    static func appleRate(_ rate: Double) -> Double {
        Double(STtsRange.appleRate(rate, defaultRate: Double(AVSpeechUtteranceDefaultSpeechRate),
                                   maximumRate: Double(AVSpeechUtteranceMaximumSpeechRate)))
    }

    /// The sTTS rate of an `AVSpeechUtterance.rate` (sNav 0.2.19's `rate`): the inverse of `appleRate`, clamped to
    /// sTTS's range.
    static func sttsRate(_ apple: Double) -> Double {
        let d = Double(AVSpeechUtteranceDefaultSpeechRate), m = Double(AVSpeechUtteranceMaximumSpeechRate)
        guard !apple.isNaN else { return STtsRange.normalRate }
        let r = apple <= d ? apple / d : 1 + (apple - d) / (m - d) * (STtsRange.maxRate - 1)
        return STtsRange.clampRate(r)
    }

    /// Up to sNav 0.2.19 the speaker was its synthesizer's delegate; sTTS's engine is now. Does nothing.
    @available(*, deprecated, message: "sTTS's engine speaks the lines; STtsSpeaker.tts.onEvent gives their ends")
    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {}

    /// Up to sNav 0.2.19 the speaker was its synthesizer's delegate; sTTS's engine is now. Does nothing.
    @available(*, deprecated, message: "sTTS's engine speaks the lines; STtsSpeaker.tts.onEvent gives their ends")
    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {}
}
