import Combine
import CoreLocation
import SwiftUI
#if os(iOS)
import SMap
import UIKit
#elseif os(macOS)
import AppKit
import SMapMac
#endif

/// Keeps the guidance view's map binding, voice and subscriptions for as long as the view is shown.
@MainActor
final class SNavViewModel: ObservableObject {
    var binding: SNavMapBinding?
    var speaker: SNavSpeaker?
    var bag = Set<AnyCancellable>()
    /// The voice on or off (the view's `voice`, then the driver's taps on the voice button).
    @Published private(set) var voiceOn = true
    /// iOS: the view's speaker sets the audio session (`SNavSpeaker.audioSession`).
    var audioSession = true
    /// The run ended (the state `arrived`): once per run, until a new one loads.
    @Published private(set) var runEnd = SNavRunEnd(state: .idle)
    private weak var nav: NavController?
    /// The stop left unfinished the prompt asks about (N26), nil while there is none; one prompt for its place.
    @Published var leftPrompt: StopLeftUnfinished?
    /// Every stop of that place still awaiting the app when the prompt came (the prompt's choices act on each).
    @Published var leftPlace: [NavStop] = []
    /// Counts the places left unfinished: the panel folds at each (the driver is driving), prompt or not.
    @Published var leftTick = 0
    /// The labels spoken, in the route's language (the voice's), by language.
    private var spokenTexts: [String: SNavTexts] = [:]
    /// The stops whose arrival / left-unfinished line was spoken while they await: one line per place.
    private var arrivalSpoken = Set<String>()
    private var leftSpoken = Set<String>()
    /// sNav's own lines in the order they were given to the voice (tests).
    private(set) var spokenLines: [String] = []
    /// The room at the bottom the map keeps the vehicle above (points).
    private var inset: Double?
    /// The maneuver whose alert was spoken last: the lane strip shows from it (DESIGN N31).
    @Published var alerted: SNavManeuverRef?
    /// The offline corridor (N34) once a route is held and the map is ready (iOS).
    var corridor: SNavOfflineCorridor?
    #if os(iOS)
    weak var mapView: SMapView?
    #endif
    /// Whether the map follows the vehicle (DESIGN N53): the binding's, published for the button.
    @Published private(set) var following = true
    /// The view's `recenterAfter` (N54), for the binding made later; nil the default.
    var recenterAfterS: Double?
    /// The app's handler of `onFollowingChanged` and its own `SNavFollowing` (N53, N55).
    var followingChanged: ((Bool) -> Void)?
    weak var followingHandle: SNavFollowing?

    /// Whether `stop`'s line is the first of its place: no other stop awaiting with it has had its line spoken
    /// (several stops at one place arrive, and are left, together: one spoken line, DESIGN N27 notes).
    static func firstOfPlace(_ stop: String, awaiting: [NavStop], spoken: Set<String>) -> Bool {
        !awaiting.contains { $0.id != stop && spoken.contains($0.id) }
    }

    func appear(nav: NavController, voice: Bool, positions: AnyPublisher<NavFix, Never>?, onArrive: ((NavStop) -> Void)?,
                continuous: SNavContinuousOptions = SNavContinuousOptions(), onRunEnded: (() -> Void)? = nil) {
        guard bag.isEmpty else { return }
        self.nav = nav
        // A view built on a controller already arrived shows the end of the run without telling it again.
        runEnd = SNavRunEnd(state: nav.state)
        nav.onState.sink { [weak self] s in
            guard let self else { return }
            var r = self.runEnd
            let ends = r.turns(s)
            if r != self.runEnd { self.runEnd = r }
            if ends { onRunEnded?() }
        }.store(in: &bag)
        positions?.receive(on: DispatchQueue.main).sink { [weak nav] f in nav?.update(f) }.store(in: &bag)
        nav.onArrive.sink { onArrive?($0) }.store(in: &bag)
        nav.onAnnouncement.sink { [weak self] a in
            if a.kind == .alert { self?.alerted = SNavManeuverRef(leg: a.leg, maneuver: a.maneuver) }
        }.store(in: &bag)
        nav.onSpeeding.sink { [weak self] _ in if self?.chime == true { SNavChime.play() } }.store(in: &bag)
        watchTraffic(nav)
        setVoice(voice)
        guard nav.options.continuous else { return }
        // Continuous mode (N24–N27): the spoken lines and the left-unfinished prompt.
        nav.onApproach.sink { [weak self, weak nav] a in
            guard let self, let nav, continuous.speakApproach else { return }
            let t = self.spoken(nav)
            self.say(t.sayApproaching(t.stopName(a.stop), t.spokenDistance(a.distanceM, miles: nav.units == "miles")))
        }.store(in: &bag)
        nav.onArrive.sink { [weak self, weak nav] s in
            guard let self, let nav else { return }
            self.leftSpoken.remove(s.id)
            let first = Self.firstOfPlace(s.id, awaiting: nav.awaiting, spoken: self.arrivalSpoken)
            self.arrivalSpoken.insert(s.id)
            guard first, continuous.speakArrival else { return }
            let t = self.spoken(nav)
            self.say(t.sayArrived(t.stopName(s)))
        }.store(in: &bag)
        nav.onLeftUnfinished.sink { [weak self, weak nav] l in
            guard let self, let nav else { return }
            let first = Self.firstOfPlace(l.stop.id, awaiting: nav.awaiting, spoken: self.leftSpoken)
            self.leftSpoken.insert(l.stop.id)
            guard first else { return }
            // Reaching the place again is a new arrival, spoken again.
            self.arrivalSpoken.subtract(nav.awaiting.map(\.id))
            self.leftTick += 1
            if continuous.speakLeftUnfinished {
                let t = self.spoken(nav)
                self.say(t.leftUnfinished(t.stopName(l.stop)))
            }
            if continuous.promptLeftUnfinished {
                self.leftPlace = nav.awaiting.isEmpty ? [l.stop] : nav.awaiting
                self.leftPrompt = l
            }
        }.store(in: &bag)
        // The prompt goes once no stop of its place awaits the app (completed, skipped, reached again).
        nav.$awaiting.sink { [weak self] waiting in
            guard let self else { return }
            let ids = Set(waiting.map(\.id))
            self.arrivalSpoken.formIntersection(ids)
            self.leftSpoken.formIntersection(ids)
            guard self.leftPrompt != nil else { return }
            self.leftPlace = self.leftPlace.filter { ids.contains($0.id) }
            if self.leftPlace.isEmpty { self.closePrompt() }
        }.store(in: &bag)
        nav.onArrive.sink { [weak self] s in if self?.leftPlace.contains(where: { $0.id == s.id }) == true { self?.closePrompt() } }.store(in: &bag)
    }

    /// The voice on or off from now on: the speaker is made the first time it is on, muted (what it was saying cut
    /// off) while it is off.
    func setVoice(_ on: Bool) {
        if on != voiceOn { voiceOn = on }
        if on, speaker == nil, let nav {
            let s = SNavSpeaker(nav: nav, audioSession: audioSession)
            s.speedCameraVoice = cameraVoice
            s.attach()
            speaker = s
        }
        speaker?.muted = !on
    }

    /// The speeding chime (DESIGN N32), off by default.
    var chime = false
    /// Speed cameras spoken (DESIGN N58; the view's `speedCameraVoice`).
    var cameraVoice = true {
        didSet { speaker?.speedCameraVoice = cameraVoice }
    }

    func closePrompt() {
        leftPrompt = nil
        leftPlace = []
    }

    /// sNav's own line, queued after whatever is being spoken (a maneuver text is never cut off).
    private func say(_ text: String) {
        spokenLines.append(text)
        speaker?.say(text, interrupt: false)
    }

    private func spoken(_ nav: NavController) -> SNavTexts {
        let lang = nav.route?.language ?? "en-US"
        if let t = spokenTexts[lang] { return t }
        let t = SNavTexts(language: lang)
        spokenTexts[lang] = t
        return t
    }

    /// The traffic event whose card shows (DESIGN N62): the binding's `selectedTraffic`.
    @Published private(set) var trafficCard: NavTrafficEvent?
    /// The note under the banner after a reroute for traffic (DESIGN N64), shown `trafficNoteSeconds`.
    @Published private(set) var trafficNote = false
    static let trafficNoteSeconds = 8.0
    private var noteTask: Task<Void, Never>?

    /// Shows the N64 note for a reroute for traffic, or a faster route taken by itself; again from the start when one
    /// already shows. Nothing while live traffic is off.
    func watchTraffic(_ nav: NavController) {
        nav.onReroute.sink { [weak self, weak nav] r in
            if r == .traffic, nav?.trafficOnRoute == true { self?.showTrafficNote() }
        }.store(in: &bag)
        nav.onFasterRoute.sink { [weak self, weak nav] f in
            if f.taken, nav?.trafficOnRoute == true { self?.showTrafficNote() }
        }.store(in: &bag)
        nav.$trafficOnRoute.sink { [weak self] on in
            guard let self, !on else { return }
            self.closeTrafficNote()
            self.dismissTraffic()
        }.store(in: &bag)
    }

    func showTrafficNote() {
        trafficNote = true
        noteTask?.cancel()
        noteTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.trafficNoteSeconds * 1_000_000_000))
            if !Task.isCancelled { self?.trafficNote = false }
        }
    }

    func closeTrafficNote() {
        noteTask?.cancel()
        noteTask = nil
        if trafficNote { trafficNote = false }
    }

    /// Closes the traffic card (its close control, a tap elsewhere).
    func dismissTraffic() {
        binding?.dismissTraffic()
        if trafficCard != nil { trafficCard = nil }
    }

    /// The map's height (points), for the junction view's zoom (N81).
    var viewHeight = 0.0 {
        didSet { binding?.viewHeight = viewHeight }
    }
    /// The junction view (DESIGN N81): the view's `junctionView`, now and for a binding made later.
    var junctionView = true {
        didSet { binding?.junctionView = junctionView }
    }
    /// The destination's building (DESIGN N102): the view's `destinationBuildings`.
    var destinationBuildings = true {
        didSet { binding?.destinationBuildings = destinationBuildings }
    }
    /// The junction view shows now (the binding's): the view shows its junction card meanwhile (N82).
    @Published private(set) var junctionShowing = false

    func bind(_ surface: SNavMapSurface, nav: NavController, bottomInset: Double, opensAtVehicle: Bool = true) {
        guard binding == nil else { return }
        let b = SNavMapBinding(surface: surface, nav: nav)
        b.opensAtVehicle = opensAtVehicle
        b.junctionView = junctionView
        b.destinationBuildings = destinationBuildings
        b.viewHeight = viewHeight
        b.onJunctionChange.receive(on: DispatchQueue.main).sink { [weak self] on in
            if self?.junctionShowing != on { self?.junctionShowing = on }
        }.store(in: &followingBag)
        b.topInset = topInset
        b.onOverviewChange.sink { [weak self] o in self?.overviewChanged(o) }.store(in: &followingBag)
        b.onTrafficSelected.sink { [weak self] e in self?.trafficCard = e }.store(in: &followingBag)
        b.bottomInset = inset ?? bottomInset
        b.recenterAfterS = SNavMapBinding.recenterSeconds(recenterAfterS)
        b.onFollowingChange.sink { [weak self] f in self?.followingChanged(f) }.store(in: &followingBag)
        binding = b
        Task { try? await b.attach() }
    }

    /// The room at the bottom the vehicle is kept above, now and for a binding made later.
    func setInset(_ points: Double) {
        inset = points
        binding?.setBottomInset(points)
    }

    /// The room at the top the overview keeps free (N67), now and for a binding made later.
    private var topInset = 0.0
    func setTopInset(_ points: Double) {
        topInset = points
        binding?.setTopInset(points)
    }

    /// Whether the map shows the overview (DESIGN N67): the binding's, published for the control.
    @Published private(set) var overviewing = false
    /// The app's handler of `onOverviewChanged`.
    var overviewChangedHandler: ((Bool) -> Void)?

    private func overviewChanged(_ o: Bool) {
        if o != overviewing { overviewing = o }
        followingHandle?.setOverviewing(o)
        overviewChangedHandler?(o)
    }

    /// The whole route left (N67), as the overview control does.
    func overview() { binding?.overview() }

    /// The overview control's tap: the overview, or back to following when it shows (N67).
    func toggleOverview() { if overviewing { recenter() } else { overview() } }

    // MARK: settings while driving (N70)

    /// The settings sheet shows.
    @Published var settingsOpen = false
    /// The driver's changes in the sheet for this run (nil: the app's value); a value the app passes later wins.
    @Published var settingsOverride = SNavSettingsOverride()
    /// The app's handler of `onSettingsChanged`.
    var settingsChanged: ((SNavSettings) -> Void)?

    /// Follows the binding's `following` (N53): the button, the app's handler and its handle.
    private func followingChanged(_ f: Bool) {
        if f != following { following = f }
        followingHandle?.set(f)
        followingChanged?(f)
    }

    private var followingBag = Set<AnyCancellable>()

    /// The map follows the vehicle again (N53), as the back-to-the-vehicle button does.
    func recenter() { binding?.recenter() }

    /// The seconds before the map follows again by itself from now on (N54; nil the default, 0 never).
    func setRecenterAfter(_ seconds: Double?) {
        recenterAfterS = seconds
        binding?.setRecenterAfter(seconds)
    }

    /// Connects the app's `SNavFollowing` (N55): its `recenter()` reaches this view's binding.
    func connect(_ handle: SNavFollowing?) {
        followingHandle = handle
        handle?.set(following)
        handle?.recenterCall = { [weak self] in self?.recenter() }
        handle?.setOverviewing(overviewing)
        handle?.overviewCall = { [weak self] in self?.overview() }
    }

    func disappear() {
        bag.removeAll()
        closeTrafficNote()
        trafficCard = nil
        followingBag.removeAll()
        if !following { followingChanged(true) }
        if overviewing { overviewChanged(false) }
        settingsOpen = false
        settingsOverride = SNavSettingsOverride()
        corridor?.detach()
        corridor = nil
        speaker?.detach()
        speaker = nil
        nav = nil
        if let b = binding { Task { await b.detach() } }
        binding = nil
    }
}

/// The guidance screen (DESIGN N10, N15): the map following the driver, the next maneuver with its distance on top,
/// the ETA, time and distance left and the stops at the bottom, the faster-route offer, and the voice. The app gives
/// it a started `NavController`, the positions (`positions`, from its own location service, background included,
/// N12 — or it calls `nav.update` itself) and the map options (key, style: `.navigation` / `.navigationNight`).
///
/// What arrival means is the app's: `onArrive` gets the stop (with its orders) and guidance goes on to the next.
///
/// The controls over the map, on the right above the bottom area: the voice button (mute / unmute, `voiceButton`), the
/// overview control (`overviewButton`, N67), the settings control (`settingsButton`, N70) and, with `onExit`, a close
/// control; once the driver moved the map, the re-center pill at the bottom left (or at the app's corner,
/// `recenterButton`) until it follows again — by a tap, or by itself `recenterAfter` seconds later (DESIGN N53–N55,
/// N66). The map opens at the vehicle (N65); the speedometer sits at the top right under the banner (N69). The end of the run: `onRunEnded` once the last stop is finished, and a panel at the
/// bottom in place of the card (`runEndedSlot`'s view; without one and with `onExit`, "End of the run" and "Close").
/// The map keeps the room of the bottom area and of the arrival panel free under the vehicle, measured as they are
/// laid out (`bottomInset` sets one figure instead).
///
/// In continuous mode (`NavOptions.continuous`, DESIGN N23–N27) the view also shows an approach card under the banner
/// and, at each stop, an arrival panel with the app's own content (`approachSlot`, `arrivalSlot`), asks what to do when
/// the driver leaves a stop unfinished, and speaks those moments (`continuous(_:)`); the map, the vehicle, the banner
/// and the voice keep running under them.
public struct SNavView: View {
    @ObservedObject public var nav: NavController
    public let mapOptions: SMapOptions
    public let texts: SNavTexts
    /// The voice on (the default) or off. It may change while the view is shown (`voice(_:)`, or the app's own state
    /// given to `init`): the view follows it, as it follows a tap on its voice button (`onVoiceChanged`).
    public private(set) var voice: Bool
    public let positions: AnyPublisher<NavFix, Never>?
    public let onArrive: ((NavStop) -> Void)?
    private let bottom: ((NavProgress?) -> AnyView)?
    private var continuousOptions = SNavContinuousOptions()
    private var approachContent: ((StopApproach) -> AnyView)?
    private var arrivalContent: ((NavStop) -> AnyView)?
    private var appBottomInset: CGFloat?
    private var fixedBottomInset: CGFloat?
    private var showsVoiceButton = true
    private var voiceChanged: ((Bool) -> Void)?
    private var setsAudioSession = true
    private var exit: (() -> Void)?
    private var runEnded: (() -> Void)?
    private var runEndedContent: ((SNavRunEnded) -> AnyView)?
    private var chime = false
    private var corridor = false
    private var corridorChanged: ((SNavCorridorState) -> Void)?
    private var recenterAfterSeconds: Double?
    private var recenterPlacement: SNavRecenterPlacement? = SNavView.recenterDefault
    private var speedometerPlacement: SNavPlacement? = SNavView.speedometerDefault
    private var showsOverviewButton = true
    private var overviewChanged: ((Bool) -> Void)?
    private var showsSettingsButton = true
    private var trafficAllowed = true
    private var settingsChanged: ((SNavSettings) -> Void)?
    private var camerasPlacement: SNavPlacement?
    private var cameraVoice = true
    private var trafficOn = true
    private var followingChanged: ((Bool) -> Void)?
    private var followingHandle: SNavFollowing?
    private var showsCommandBanner = true
    private var commandBannerContent: ((NavConnectCommand, @escaping () -> Void) -> AnyView)?
    private var leavesOnEnd = true
    private var junctionViewOn = true
    private var destinationBuildingsOn = true
    private var showsJunctionCard = true
    private var junctionCardContent: ((SNavJunction) -> AnyView)?
    @StateObject private var model = SNavViewModel()
    @StateObject private var commands = SNavCommandBannerModel()
    @State private var approachFolded = false
    @State private var detent: SNavPanelDetent = .half
    /// The bottom area's height as it was last laid out (the card, the app's own, the end-of-run panel); nil before
    /// the first layout.
    @State private var bottomHeight: CGFloat?
    /// The height of what stacks under the top edge (the banner and the cards under it), as last laid out.
    @State private var topHeight: CGFloat = 0

    /// Room kept for the bottom area until it is measured: the map keeps the position in the middle of what is left.
    static let cardInset = 140.0
    /// The bottom area's distance from the view's bottom edge (the padding around the guidance's column).
    static let bottomPadding = 8.0

    public init(nav: NavController, mapOptions: SMapOptions, texts: SNavTexts = SNavTexts(), voice: Bool = true,
                positions: AnyPublisher<NavFix, Never>? = nil, onArrive: ((NavStop) -> Void)? = nil) {
        self.nav = nav; self.mapOptions = mapOptions; self.texts = texts; self.voice = voice
        self.positions = positions; self.onArrive = onArrive; self.bottom = nil
    }

    /// With the app's own bottom area instead of the default card.
    public init<Bottom: View>(nav: NavController, mapOptions: SMapOptions, texts: SNavTexts = SNavTexts(), voice: Bool = true,
                              positions: AnyPublisher<NavFix, Never>? = nil, onArrive: ((NavStop) -> Void)? = nil,
                              @ViewBuilder bottom: @escaping (NavProgress?) -> Bottom) {
        self.nav = nav; self.mapOptions = mapOptions; self.texts = texts; self.voice = voice
        self.positions = positions; self.onArrive = onArrive; self.bottom = { AnyView(bottom($0)) }
    }

    private var miles: Bool { nav.units == "miles" }

    // MARK: continuous mode (N27)

    /// How continuous mode shows: the slots, the spoken lines, the left-unfinished prompt and its choices, the arrival
    /// panel's height and place.
    public func continuous(_ options: SNavContinuousOptions) -> SNavView {
        var v = self
        v.continuousOptions = options
        if case .adjustable(let d) = options.arrivalHeight { v._detent = State(initialValue: d) }
        return v
    }

    /// The app's content in the approach card, under the stop's name and distance.
    public func approachSlot<Content: View>(@ViewBuilder _ content: @escaping (StopApproach) -> Content) -> SNavView {
        var v = self
        v.approachContent = { AnyView(content($0)) }
        return v
    }

    /// The app's action for a stop reached (its delivery screen: signature, photo, scan), one per stop awaiting it; it
    /// calls `nav.completeStop` / `nav.skipStop` when done. Without it, sNav's own Done / Skip.
    public func arrivalSlot<Content: View>(@ViewBuilder _ content: @escaping (NavStop) -> Content) -> SNavView {
        var v = self
        v.arrivalContent = { AnyView(content($0)) }
        return v
    }

    /// Room at the bottom (points) for a sheet the app draws over the map itself (React Native's arrival sheet, an
    /// app's own panel): the map keeps the vehicle above the larger of it and the view's own card or arrival panel.
    /// nil: the view's own room only.
    public func mapBottomInset(_ points: CGFloat?) -> SNavView {
        var v = self
        v.appBottomInset = points
        return v
    }

    // MARK: the voice, leaving, the end of the run, the room at the bottom

    /// The voice on or off from now on (as `init`'s `voice`): for a view kept in a hosting controller
    /// (`controller.rootView = controller.rootView.voice(false)`).
    public func voice(_ on: Bool) -> SNavView {
        var v = self
        v.voice = on
        return v
    }

    /// The mute / unmute button over the map, on the right above the bottom area; on by default. Off for an app with
    /// a voice control of its own (which passes `voice`).
    public func voiceButton(_ shown: Bool = true) -> SNavView {
        var v = self
        v.showsVoiceButton = shown
        return v
    }

    /// The driver turned the voice off or on with the view's button (the new `voice`): for the app to keep. Taps
    /// only, never a change of `voice` by the app.
    public func onVoiceChanged(_ handler: @escaping (_ voiceOn: Bool) -> Void) -> SNavView {
        var v = self
        v.voiceChanged = handler
        return v
    }

    /// iOS: the view's voice sets the app's audio session for spoken guidance (`SNavSpeaker.audioSession`, on by
    /// default); off for an app that manages its own. Read when the view appears.
    public func audioSession(_ on: Bool = true) -> SNavView {
        var v = self
        v.setsAudioSession = on
        return v
    }

    /// The room the map keeps free at the bottom as one fixed figure (points); nil (the default): the measured height
    /// of the bottom area and of the open arrival panel, at most 60 % of the view (`mapRoom`).
    public func bottomInset(_ points: CGFloat?) -> SNavView {
        var v = self
        v.fixedBottomInset = points
        return v
    }

    /// Given, the view shows a close control (a round button with a cross over the map, above the voice button, and
    /// "Close" on the default end-of-run panel): a tap calls it. Leaving is the app's (stop the controller, dismiss
    /// the screen).
    public func onExit(_ handler: (() -> Void)?) -> SNavView {
        var v = self
        v.exit = handler
        return v
    }

    // MARK: the commands of Superroute's back office (DESIGN N78)

    /// The built-in banner of a Connect command (`say`, `restart`, `end` with a text): the server's text at the top for
    /// 8 s, closed by the driver, replaced by a newer one. On by default; false for an app that shows its own (from
    /// `nav.onConnectCommand`). Read when the view appears.
    public func commandBanner(_ shown: Bool = true) -> SNavView {
        var v = self
        v.showsCommandBanner = shown
        return v
    }

    /// The app's own drawing of the command banner, in place of the built-in one (the timing is the view's): the
    /// command (its `text` is the server's, in the driver's language) and a call that closes it.
    public func commandBannerBuilder<Content: View>(@ViewBuilder _ content: @escaping (NavConnectCommand, _ dismiss: @escaping () -> Void) -> Content) -> SNavView {
        var v = self
        v.commandBannerContent = { AnyView(content($0, $1)) }
        return v
    }

    /// On a Connect `end`, the view calls `onExit` once its line has been said (at most 15 s; 5 s when nothing is
    /// said); default true. False: the app decides (`nav.onConnectCommand`, kind `end`). Read when the view appears.
    public func exitOnEnd(_ on: Bool = true) -> SNavView {
        var v = self
        v.leavesOnEnd = on
        return v
    }

    var commandBannerShown: Bool { showsCommandBanner }
    var exitOnEndValue: Bool { leavesOnEnd }

    // MARK: the junction ahead (DESIGN N81, N82)

    /// The junction view (N81): while the map follows the vehicle and the next maneuver is a ramp, an exit, a fork, a
    /// merge or a roundabout's entry near enough (`NavProgress.junction`), the camera zooms in on it and the next 200 m
    /// and pitches to 50°, then goes back to following. Default true; false: exactly 0.2.22's camera (and no card).
    public func junctionView(_ on: Bool = true) -> SNavView {
        var v = self
        v.junctionViewOn = on
        return v
    }

    /// The destination's building (DESIGN N102): within 400 m of the stop the map's 3D buildings come on by themselves and
    /// the stop's building is highlighted, until the next stop or the end. Default true; false: none.
    public func destinationBuildings(_ on: Bool = true) -> SNavView {
        var v = self
        v.destinationBuildingsOn = on
        return v
    }

    var destinationBuildingsValue: Bool { destinationBuildingsOn }

    /// The junction card under the banner while the junction view shows (N82): the lanes large, the exit plate and
    /// the toward names, or a roundabout's ring with its way out and "2nd exit". Default true.
    public func junctionCard(_ shown: Bool = true) -> SNavView {
        var v = self
        v.showsJunctionCard = shown
        return v
    }

    /// The app's own junction card in place of the built-in one (shown while the junction view shows, N82).
    public func junctionCardBuilder<Content: View>(@ViewBuilder _ content: @escaping (SNavJunction) -> Content) -> SNavView {
        var v = self
        v.junctionCardContent = { AnyView(content($0)) }
        return v
    }

    var junctionViewValue: Bool { junctionViewOn }
    var junctionCardShown: Bool { showsJunctionCard }

    /// The junction the card shows now (N82): only while the junction view shows; nil when there is nothing to draw.
    var junctionNow: SNavJunction? {
        guard junctionViewOn, showsJunctionCard, model.junctionShowing, let r = nav.route, let p = nav.progress,
              nav.state == .guiding else { return nil }
        return SNavJunction(route: r, progress: p, texts: texts)
    }

    /// The side chip with the banner (N80): while the next maneuver is the leg's arrival.
    var bannerSide: String? { nav.state == .guiding ? SNavArrivalSide.banner(route: nav.route, progress: nav.progress) : nil }

    /// Called once per run when it ended: the last stop finished and the state `arrived`. Not for a view shown on a
    /// controller already arrived; told again after a new run. Read when the view appears.
    public func onRunEnded(_ handler: (() -> Void)?) -> SNavView {
        var v = self
        v.runEnded = handler
        return v
    }

    /// The app's panel at the end of the run, at the bottom in place of the card, as the approach and arrival slots
    /// hold the app's views (N27). Without one the default panel ("End of the run" with "Close") shows only when
    /// `onExit` is given; with neither nothing shows.
    public func runEndedSlot<Content: View>(@ViewBuilder _ content: @escaping (SNavRunEnded) -> Content) -> SNavView {
        var v = self
        v.runEndedContent = { AnyView(content($0)) }
        return v
    }

    /// The room the map keeps free at the bottom for a bottom area `bottom` high and an arrival panel `sheet` high in
    /// a view `viewHeight` high: the larger of the two, at most 60 % of the view (a panel over the whole screen hides
    /// the map anyway; the vehicle stays where it shows again once the panel folds).
    public static func mapRoom(bottom: CGFloat, sheet: CGFloat, viewHeight: CGFloat) -> CGFloat {
        let most = viewHeight > 0 ? viewHeight * 0.6 : .infinity
        return min(max(bottom, sheet, 0), most)
    }

    #if os(iOS)
    /// `runEndedSlot` with a UIKit view.
    public func runEndedSlotUIView(_ uiView: @escaping (SNavRunEnded) -> UIView) -> SNavView {
        runEndedSlot { r in SNavHostedView { uiView(r) } }
    }

    /// `approachSlot` with a UIKit view (made once per approach).
    public func approachSlotUIView(_ uiView: @escaping (StopApproach) -> UIView) -> SNavView {
        approachSlot { a in SNavHostedView { uiView(a) } }
    }

    /// `arrivalSlot` with a UIKit view.
    public func arrivalSlotUIView(_ uiView: @escaping (NavStop) -> UIView) -> SNavView {
        arrivalSlot { s in SNavHostedView { uiView(s) } }
    }
    #elseif os(macOS)
    /// `runEndedSlot` with an AppKit view.
    public func runEndedSlotNSView(_ nsView: @escaping (SNavRunEnded) -> NSView) -> SNavView {
        runEndedSlot { r in SNavHostedView { nsView(r) } }
    }

    /// `approachSlot` with an AppKit view.
    public func approachSlotNSView(_ nsView: @escaping (StopApproach) -> NSView) -> SNavView {
        approachSlot { a in SNavHostedView { nsView(a) } }
    }

    /// `arrivalSlot` with an AppKit view.
    public func arrivalSlotNSView(_ nsView: @escaping (NavStop) -> NSView) -> SNavView {
        arrivalSlot { s in SNavHostedView { nsView(s) } }
    }
    #endif

    // MARK: back to the vehicle (N53–N55)

    /// Seconds after the driver's last move of the map before it follows the vehicle again by itself (DESIGN N54;
    /// default 10, 0 never: the button only; above 0 at least 3, at most 300, nil or negative the default). It may
    /// change while the view is shown: a count running starts again.
    public func recenterAfter(_ seconds: Double?) -> SNavView {
        var v = self
        v.recenterAfterSeconds = seconds
        return v
    }

    /// The re-center pill (DESIGN N53, N55, N66), shown while the map does not follow: its place (the default: bottom
    /// left, above the bottom area; `SNavRecenterPlacement(corner: .bottomRight)` the top of the controls column), or
    /// nil for none — an app with its own
    /// button reads `onFollowingChanged` / `following(_:)` and calls `SNavFollowing.recenter()`. It may change while
    /// the view is shown. sNav keeps no setting: the app keeps the driver's choice and passes it.
    public func recenterButton(_ placement: SNavRecenterPlacement?) -> SNavView {
        var v = self
        v.recenterPlacement = placement
        return v
    }

    /// The map stopped or started following the vehicle (DESIGN N53): the driver moved it, or it follows again. Read
    /// when the view appears.
    public func onFollowingChanged(_ handler: @escaping (_ following: Bool) -> Void) -> SNavView {
        var v = self
        v.followingChanged = handler
        return v
    }

    /// The app's own `SNavFollowing` (DESIGN N53, N55): `following` kept up to date, `recenter()` follows again.
    public func following(_ handle: SNavFollowing) -> SNavView {
        var v = self
        v.followingHandle = handle
        return v
    }

    // MARK: overview (N67)

    /// The overview control in the controls column, above the voice button (DESIGN N67; default true): a tap shows the
    /// whole route left north up, a second tap (or the re-center pill) follows again. False hides it; the app can still
    /// call `SNavFollowing.overview()`. Hidden in free drive.
    public func overviewButton(_ shown: Bool = true) -> SNavView {
        var v = self
        v.showsOverviewButton = shown
        return v
    }

    /// The overview started or ended (DESIGN N67). Read when the view appears.
    public func onOverviewChanged(_ handler: @escaping (_ overviewing: Bool) -> Void) -> SNavView {
        var v = self
        v.overviewChanged = handler
        return v
    }

    // MARK: settings while driving (N70)

    /// The settings control in the controls column, above the overview control (DESIGN N70; default true): a sheet of
    /// switches (voice guidance, speedometer, speed camera alerts, their voice, live traffic on the route) applied at
    /// once for the run. False hides it.
    public func settingsButton(_ shown: Bool = true) -> SNavView {
        var v = self
        v.showsSettingsButton = shown
        return v
    }

    /// Whether the settings sheet may offer live traffic on the route (DESIGN N70; default true): false for an app
    /// that turned it off for good. The switch shows only when the route lets the driver see traffic as well.
    public func trafficOnRouteAllowed(_ allowed: Bool) -> SNavView {
        var v = self
        v.trafficAllowed = allowed
        return v
    }

    /// The driver changed a setting in the settings sheet (DESIGN N70): all of them as they are now. sNav keeps none:
    /// the app stores them and passes them back as its options (`voice`, `speedometer`, `speedCameras`,
    /// `speedCameraVoice`, `trafficOnRoute`); a value it passes later wins over the driver's change.
    public func onSettingsChanged(_ handler: @escaping (SNavSettings) -> Void) -> SNavView {
        var v = self
        v.settingsChanged = handler
        return v
    }

    var overviewButtonShown: Bool { showsOverviewButton }
    var settingsButtonShown: Bool { showsSettingsButton }
    var trafficOnRouteAllowedValue: Bool { trafficAllowed }

    /// The defaults (DESIGN N66, N69): the re-center pill bottom left, the speedometer top right.
    public static let recenterDefault = SNavRecenterPlacement(corner: .bottomLeft)
    public static let speedometerDefault = SNavPlacement(corner: .topRight)
    /// The camera chip's place when the settings sheet turns cameras on and the app gave none (N70).
    public static let speedCamerasDefault = SNavPlacement(corner: .topRight)

    /// The speedometer's place now: the app's, or as the driver set it in the sheet (N70).
    var speedometerNow: SNavPlacement? {
        guard let on = model.settingsOverride.speedometer else { return speedometerPlacement }
        return on ? (speedometerPlacement ?? Self.speedometerDefault) : nil
    }

    /// The camera chip's place now (nil: cameras off): the app's, or as the driver set it in the sheet (N70).
    var camerasNow: SNavPlacement? {
        guard let on = model.settingsOverride.speedCameras else { return camerasPlacement }
        return on ? (camerasPlacement ?? Self.speedCamerasDefault) : nil
    }

    var cameraVoiceNow: Bool { model.settingsOverride.speedCameraVoice ?? cameraVoice }
    var trafficNow: Bool { model.settingsOverride.trafficOnRoute ?? trafficOn }

    /// The settings as the sheet shows them now (N70).
    var settingsNow: SNavSettings {
        SNavSettings(voice: model.voiceOn, speedometer: speedometerNow != nil, speedCameras: camerasNow != nil,
                     speedCameraVoice: cameraVoiceNow, trafficOnRoute: trafficNow)
    }

    /// The sheet offers live traffic: the route lets the driver see it and the app allows it.
    private var trafficRowShown: Bool { trafficAllowed && nav.route?.driverTraffic != false }

    /// A switch of the sheet turned (N70): applied at once, then told to the app with every setting.
    private func applySetting(_ row: SNavSettingsRow, _ on: Bool) {
        var after = settingsNow
        after[row] = on
        switch row {
        case .voice:
            model.setVoice(on)
            voiceChanged?(on)
        case .speedometer: model.settingsOverride.speedometer = on
        case .speedCameras: model.settingsOverride.speedCameras = on
        case .speedCameraVoice: model.settingsOverride.speedCameraVoice = on
        case .trafficOnRoute: model.settingsOverride.trafficOnRoute = on
        }
        settingsChanged?(after)
    }

    // MARK: speedometer and speed cameras (N56–N60)

    /// The speedometer and the speed-limit badge (DESIGN N56, N69): their place — the default top right under the
    /// banner, the badge first and the speed beside it; bottom left without `x` / `y` in the row above the bottom area —
    /// or nil for neither. It may change while the view is shown. sNav keeps
    /// no setting: the app keeps the driver's choice and passes it.
    public func speedometer(_ placement: SNavPlacement?) -> SNavView {
        var v = self
        v.speedometerPlacement = placement
        return v
    }

    /// Speed camera warnings (DESIGN N57–N59): nil (the default) for none — the view turns the controller's cameras
    /// off (`NavController.setSpeedCameras(false)`) — or the camera chip's place (`SNavPlacement(corner: .topRight)`
    /// under the banner), which turns them on. It may change while the view is shown. Never offer it where warning of
    /// cameras is unlawful (the server leaves those countries' cameras out).
    public func speedCameras(_ placement: SNavPlacement?) -> SNavView {
        var v = self
        v.camerasPlacement = placement
        return v
    }

    /// Speak the speed cameras (DESIGN N58: "Speed camera ahead", the average check's start and end); on by default,
    /// only while cameras are on.
    public func speedCameraVoice(_ on: Bool = true) -> SNavView {
        var v = self
        v.cameraVoice = on
        return v
    }

    /// Live traffic on the route (DESIGN N61–N64): on (the default) the route ahead coloured by congestion with an
    /// icon per traffic event (a tap shows its card), the traffic lines spoken, and a note under the banner after a
    /// reroute for traffic; off, none of it — the view turns the controller's live traffic off
    /// (`NavController.setTrafficOnRoute(false)`, no request made). It may change while the view is shown; on while
    /// guiding asks for a new route. Only when the server gives drivers live traffic (`NavRoute.driverTraffic`).
    public func trafficOnRoute(_ on: Bool) -> SNavView {
        var v = self
        v.trafficOn = on
        return v
    }

    var trafficOnRouteValue: Bool { trafficOn }
    var speedometerValue: SNavPlacement? { speedometerPlacement }
    var speedCamerasValue: SNavPlacement? { camerasPlacement }
    var speedCameraVoiceValue: Bool { cameraVoice }

    /// The speedometer and badge sit in the bottom row (N56): bottom left without a distance of the app's.
    private var speedInRow: Bool { speedometerNow.map { $0.corner == .bottomLeft && $0.x == nil && $0.y == nil } ?? false }

    var recenterAfterValue: Double? { recenterAfterSeconds }
    var recenterPlacementValue: SNavRecenterPlacement? { recenterPlacement }
    var followingHandleValue: SNavFollowing? { followingHandle }

    /// The back-to-the-vehicle button shows now (N53): the map does not follow and the app did not hide it.
    private var showsRecenter: Bool { recenterPlacement != nil && !model.following }

    /// The button sits at the top of the controls (N55): bottom right without a distance of the app's.
    private var recenterInControls: Bool { recenterPlacement?.isDefault == true }

    /// A short chime when the driver goes over the speed limit (DESIGN N32); off by default.
    public func speedingChime(_ on: Bool = true) -> SNavView {
        var v = self
        v.chime = on
        return v
    }

    /// Keeps the map along the run on the device (DESIGN N34; iOS, macOS has no offline regions). Off by default. On,
    /// an `SNavOfflineCorridor` over the map is made at the first route: every box of the run's corridor estimated,
    /// then downloaded in the background as one sMap region per box, kept or rebuilt on reroutes, moved on along long
    /// runs, and shown while the connection is lost (the box the vehicle is in). Needs a map token or a key that may
    /// download offline regions; each download is billed as its tiles.
    public func offlineCorridor(_ on: Bool = true) -> SNavView {
        var v = self
        v.corridor = on
        return v
    }

    /// Every change of the offline corridor's state (estimating, downloading with its fraction, ready, refused, failed).
    public func onOfflineCorridor(_ handler: @escaping (SNavCorridorState) -> Void) -> SNavView {
        var v = self
        v.corridorChanged = handler
        return v
    }

    /// The commercial round's state now (lanes, exit, limit badge, offline, the way back, alternatives, free drive).
    var guidance: SNavGuidanceState {
        SNavGuidanceState(state: nav.state, progress: nav.progress, online: nav.online, speeding: nav.speeding,
                          alternatives: nav.alternatives, miles: miles, alerted: model.alerted, speedMps: nav.lastSpeed,
                          cameras: camerasNow != nil)
    }

    /// The app's room at the bottom (`mapBottomInset`).
    var appBottomInsetValue: CGFloat? { appBottomInset }

    /// The fixed room at the bottom (`bottomInset`), the switches and the callbacks, as they were set.
    var fixedBottomInsetValue: CGFloat? { fixedBottomInset }
    var voiceButtonShown: Bool { showsVoiceButton }
    var exitHandler: (() -> Void)? { exit }

    /// The end-of-run panel shows: the run ended, and the app gave its panel or a way to leave.
    var showsRunEnded: Bool { model.runEnd.ended && nav.state == .arrived && (runEndedContent != nil || exit != nil) }

    private var continuousOn: Bool { nav.options.continuous }

    private var showsArrival: Bool { continuousOn && continuousOptions.showArrival && !nav.awaiting.isEmpty }

    private var leftChoices: [SNavChoice] {
        continuousOptions.leftUnfinishedChoices.isEmpty ? defaultLeftChoices : continuousOptions.leftUnfinishedChoices
    }

    var defaultLeftChoices: [SNavChoice] {
        let nav = self.nav
        // Default (N26): the stop stays the target ("Go back"), or the driver skips it; each choice is called for every
        // stop of the place left unfinished.
        return [SNavChoice(texts.goBack) { _ in }, SNavChoice(texts.skip) { nav.skipStop($0.id) }]
    }

    /// The truck's profile (DESIGN N86): from the progress's vehicle, else the route's; nil unless a truck with figures.
    var truckProfile: String? {
        texts.truckProfile(nav.progress?.vehicle ?? nav.route?.vehicle, costing: nav.progress.flatMap { $0.costing.isEmpty ? nil : $0.costing }, miles: miles)
    }

    private var next: NavManeuver? {
        guard let p = nav.progress, let r = nav.route else { return nil }
        return SNavMapPlan.nextManeuver(r, p)
    }

    /// The banner's text: the state while there is no guidance, else the next maneuver (sPath's text).
    var banner: String {
        switch nav.state {
        case .freeDrive: return ""
        case .loading: return texts.loading
        case .rerouting: return texts.rerouting
        case .failed: return texts.failed
        default:
            if let n = next { return n.instruction }
            return nav.progress == nil ? "" : texts.arriving
        }
    }

    public var body: some View {
        GeometryReader { geo in
            let side = SNavPanelMath.side(continuousOptions.arrivalPlacement, size: geo.size)
            let inset = mapInset(size: geo.size, side: side, bottom: bottomHeight, safeBottom: geo.safeAreaInsets.bottom)
            let g = guidance
            let rowSpeed = speedInRow && (g.speedLimit != nil || g.speedometer != nil)
            let showsOverview = showsOverviewButton && !g.freeDrive && nav.route != nil
            ZStack(alignment: .bottom) {
                map.ignoresSafeArea()
                    .onAppear { model.setInset(inset); model.setTopInset(Double(topHeight)); model.viewHeight = Double(geo.size.height) }
                    .onChange(of: geo.size.height) { model.viewHeight = Double($0) }
                    .onChange(of: inset) { model.setInset($0) }
                    .onChange(of: topHeight) { model.setTopInset(Double($0)) }
                // A tap anywhere else closes the traffic card (N62).
                if model.trafficCard != nil {
                    Color.black.opacity(0.001).ignoresSafeArea().onTapGesture { model.dismissTraffic() }
                }
                VStack(spacing: 8) {
                    VStack(spacing: 8) {
                        if let c = commands.shown, let text = c.text {
                            if let commandBannerContent {
                                commandBannerContent(c) { [commands] in commands.dismiss() }
                            } else {
                                SNavCommandBannerView(text: text, texts: texts) { [commands] in commands.dismiss() }
                            }
                        }
                        if g.freeDrive { freeDriveBanner(g) } else if !banner.isEmpty { bannerView(g) }
                        if let j = junctionNow {
                            if let junctionCardContent { junctionCardContent(j) } else { SNavJunctionCard(junction: j, texts: texts) }
                        }
                        if model.trafficNote && !g.freeDrive { SNavTrafficNoteView(text: texts.trafficReroute) }
                        // The truck's profile in the overview (DESIGN N86).
                        if model.overviewing, let truck = truckProfile { HStack { SNavTruckChipView(text: truck); Spacer() } }
                        // The limit ahead from 1 km (DESIGN N87).
                        if !g.freeDrive, let p = nav.progress, let chip = SNavRestrictionChip(progress: p, miles: miles, texts: texts) {
                            HStack { SNavRestrictionChipView(chip: chip, distance: texts.distance(chip.distanceM, miles: miles)); Spacer() }
                        } else if !g.freeDrive, let p = nav.progress, let chip = SNavHovLaneChip(progress: p, texts: texts) {
                            // The lane for full cars the route is on (DESIGN N101).
                            HStack { SNavHovLaneChipView(chip: chip); Spacer() }
                        }
                        if let e = model.trafficCard {
                            SNavTrafficCardView(card: SNavTrafficCard(e, texts: texts), texts: texts) { model.dismissTraffic() }
                        }
                        if let lanes = g.lanes, junctionNow?.lanes == nil || junctionCardContent != nil {
                            HStack { SNavLaneStrip(lanes: lanes); Spacer() }
                        }
                        if let deg = g.returnArrowDeg, let d = g.returnDistanceM {
                            SNavReturnCard(arrowDeg: deg, distance: texts.distance(d, miles: miles), texts: texts)
                        }
                        if !g.alternatives.isEmpty {
                            SNavAlternativeChips(alternatives: g.alternatives, texts: texts) { [nav] in nav.chooseAlternative($0) }
                        }
                        if continuousOn, continuousOptions.showApproach, nav.awaiting.isEmpty, let a = nav.approaching {
                            SNavApproachCard(approach: a, distance: texts.distance(approachLeft(a), miles: miles), texts: texts,
                                             content: approachContent?(a), folded: $approachFolded)
                        }
                        if let l = model.leftPrompt {
                            SNavLeftPrompt(left: l, stops: model.leftPlace, distance: texts.distance(l.distanceM, miles: miles), texts: texts,
                                           choices: leftChoices) { model.closePrompt() }
                        }
                        if let f = nav.offeredFaster { fasterView(f) }
                    }
                    .background(GeometryReader { t in Color.clear.preference(key: SNavTopHeightKey.self, value: t.size.height) })
                    Spacer()
                    // The limit badge and the controls, above the bottom area whatever its height (under the arrival
                    // panel when it is open over them).
                    if rowSpeed || showsVoiceButton || exit != nil || (showsRecenter && recenterInControls) || showsOverview || showsSettingsButton {
                        HStack(alignment: .bottom) {
                            if rowSpeed { SNavSpeedCluster(limit: g.speedLimit, speed: g.speedometer, texts: texts) }
                            Spacer()
                            controls(overview: showsOverview)
                        }
                    }
                    // The bottom area, measured as it is laid out: the map keeps its room free under the vehicle.
                    VStack(spacing: 0) {
                        if (!showsArrival || side) && !g.freeDrive {
                            if showsRunEnded { runEndedPanel } else if let bottom { bottom(nav.progress) } else { card }
                        }
                    }
                    .background(GeometryReader { b in Color.clear.preference(key: SNavBottomHeightKey.self, value: b.size.height) })
                }
                .onPreferenceChange(SNavBottomHeightKey.self) { bottomHeight = $0 }
                .onPreferenceChange(SNavTopHeightKey.self) { topHeight = $0 }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .padding(.trailing, showsArrival && side ? min(420, max(300, geo.size.width * 0.36)) + 12 : 0)
                if showsArrival {
                    let panel = SNavArrivalPanel(stops: nav.awaiting, texts: texts, height: continuousOptions.arrivalHeight, side: side,
                                                 size: geo.size, content: arrivalContent,
                                                 arrivalSide: SNavArrivalSide.arrival(route: nav.route, progress: nav.progress),
                                                 complete: { [nav] in nav.completeStops($0.map(\.id)) },
                                                 skip: { [nav] in for s in $0 { nav.skipStop(s.id) } },
                                                 detent: $detent)
                    if side {
                        HStack { Spacer(); panel }.padding(12).frame(maxHeight: .infinity, alignment: .top)
                    } else {
                        panel.transition(.move(edge: .bottom))
                    }
                }
                // Back to the vehicle at the app's corner (N55), over the panels, inside the room they leave.
                if showsRecenter, let p = recenterPlacement, !p.isDefault {
                    let room = Self.recenterRoom(bottom: showsArrival && !side ? 0 : (g.freeDrive ? 0 : bottomHeight ?? CGFloat(Self.cardInset)),
                                                 sheet: showsArrival && !side ? SNavPanelMath.restHeight(detent, height: continuousOptions.arrivalHeight, in: geo.size.height) : 0,
                                                 top: topHeight,
                                                 side: showsArrival && side ? min(420, max(300, geo.size.width * 0.36)) + 12 : 0,
                                                 limit: rowSpeed)
                    SNavRecenterButton(texts: texts) { model.recenter() }
                        .padding(Self.recenterPadding(p, room: room))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: p.corner.alignment)
                }
                // The speedometer at the app's corner (N56), and the camera chip (N59), inside the room the panels leave.
                let room = Self.recenterRoom(bottom: showsArrival && !side ? 0 : (g.freeDrive ? 0 : bottomHeight ?? CGFloat(Self.cardInset)),
                                             sheet: showsArrival && !side ? SNavPanelMath.restHeight(detent, height: continuousOptions.arrivalHeight, in: geo.size.height) : 0,
                                             top: topHeight,
                                             side: showsArrival && side ? min(420, max(300, geo.size.width * 0.36)) + 12 : 0,
                                             limit: false)
                let clusterShown = g.speedLimit != nil || g.speedometer != nil
                if !speedInRow, let p = speedometerNow, clusterShown {
                    SNavSpeedCluster(limit: g.speedLimit, speed: g.speedometer, texts: texts)
                        .padding(Self.recenterPadding(p, room: room))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: p.corner.alignment)
                }
                if let p = camerasNow, let chip = g.camera {
                    // Under the speedometer when both are at their default top-right place (N69).
                    let under = clusterShown && p == Self.speedCamerasDefault && speedometerNow == Self.speedometerDefault
                        ? Self.clusterHeight(g) + Self.stackGap : 0
                    let cameraRoom = SNavRecenterRoom(bottom: room.bottom, top: room.top + under, trailing: room.trailing, limit: rowSpeed)
                    SNavCameraChipView(chip: chip, distance: chip.distanceM.map { texts.distance($0, miles: miles) }, texts: texts)
                        .padding(Self.recenterPadding(p, room: cameraRoom))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: p.corner.alignment)
                }
                // Settings while driving (N70), over everything.
                if model.settingsOpen {
                    SNavSettingsSheet(settings: settingsNow, traffic: trafficRowShown, truck: truckProfile, texts: texts,
                                      onChange: { applySetting($0, $1) }, close: { model.settingsOpen = false })
                        .transition(.move(edge: .bottom))
                }
            }
        }
        .onAppear {
            model.recenterAfterS = recenterAfterSeconds
            model.junctionView = junctionViewOn
            model.destinationBuildings = destinationBuildingsOn
            model.overviewChangedHandler = overviewChanged
            model.settingsChanged = settingsChanged
            model.followingChanged = followingChanged
            model.connect(followingHandle)
            model.chime = chime
            model.cameraVoice = cameraVoiceNow
            nav.setSpeedCameras(camerasNow != nil)
            nav.setTrafficOnRoute(trafficNow)
            model.audioSession = setsAudioSession
            model.appear(nav: nav, voice: voice, positions: positions, onArrive: onArrive, continuous: continuousOptions, onRunEnded: runEnded)
            commands.enabled = showsCommandBanner
            commands.routeRestrictedText = texts.routeRestricted
            commands.exitOnEnd = leavesOnEnd
            commands.exit = exit
            commands.waitSaid = { [weak model] text in
                guard let model, model.voiceOn, let speaker = model.speaker else { return false }
                return await speaker.whenSaid(text)
            }
            commands.attach(nav)
            keepCorridor()
        }
        .onChange(of: recenterAfterSeconds) { model.setRecenterAfter($0) }
        .onChange(of: junctionViewOn) { model.junctionView = $0 }
        .onChange(of: destinationBuildingsOn) { model.destinationBuildings = $0 }
        .onChange(of: camerasNow != nil) { [nav] on in nav.setSpeedCameras(on) }
        .onChange(of: cameraVoiceNow) { model.cameraVoice = $0 }
        .onChange(of: trafficNow) { [nav] on in nav.setTrafficOnRoute(on) }
        // A value the app passes later wins over the driver's change in the sheet (N70).
        .onChange(of: speedometerPlacement) { _ in model.settingsOverride.speedometer = nil }
        .onChange(of: camerasPlacement) { _ in model.settingsOverride.speedCameras = nil }
        .onChange(of: cameraVoice) { _ in model.settingsOverride.speedCameraVoice = nil }
        .onChange(of: trafficOn) { _ in model.settingsOverride.trafficOnRoute = nil }
        .onChange(of: followingHandle.map(ObjectIdentifier.init)) { _ in model.connect(followingHandle) }
        .onChange(of: voice) { on in
            // The app's own switch: followed unless the view is there already (a tap the app kept and gave back).
            if on != model.voiceOn { model.setVoice(on) }
        }
        .onReceive(nav.$route) { _ in keepCorridor() }
        .onDisappear { model.disappear(); commands.detach() }
        .onChange(of: model.leftTick) { _ in
            // The driver drove away from the place: the panel folds so the map and the prompt show (every platform).
            if !nav.awaiting.isEmpty { detent = .folded }
        }
        .onChange(of: nav.awaiting.isEmpty) { empty in
            // Each new arrival opens the panel at its starting height, the approach card unfolded for the next stop.
            guard !empty else { approachFolded = false; return }
            switch continuousOptions.arrivalHeight {
            case .adjustable(let d): detent = d == .folded ? .half : d
            case .full: detent = .full
            case .fixed: detent = .half
            }
        }
    }

    /// The room the map keeps the vehicle above. With `bottomInset`: that figure. Else the larger of the view's own —
    /// the bottom area as it was measured (`bottom`, nil before the first layout: the card's usual room; with the
    /// padding and the safe area under it), or the arrival panel's height at rest while it shows at the bottom; at
    /// most 60 % of the view (`mapRoom`), none in free drive — and the app's (`mapBottomInset`). Never more than
    /// leaves 120 points of map.
    func mapInset(size: CGSize, side: Bool, bottom: CGFloat? = nil, safeBottom: CGFloat = 0) -> Double {
        let most = Double(size.height) - 120
        if let fixed = fixedBottomInset { return max(0, min(Double(fixed), most)) }
        var area = Self.cardInset
        if let bottom { area = bottom > 0 ? Double(bottom) + Self.bottomPadding + Double(safeBottom) : 0 }
        var sheet = 0.0
        if showsArrival && !side {
            // The panel shows in place of the bottom area.
            area = 0
            sheet = Double(SNavPanelMath.restHeight(detent, height: continuousOptions.arrivalHeight, in: size.height))
        }
        if nav.state == .freeDrive { area = 0 }
        let own = Double(Self.mapRoom(bottom: CGFloat(area), sheet: CGFloat(sheet), viewHeight: size.height))
        let want = max(own, Double(appBottomInset ?? 0))
        return max(0, min(want, most))
    }

    /// The controls over the map, on the right above the bottom area: the re-center pill while the map does not follow
    /// when the app put it there (`{corner: bottomRight}`, N55, N66), the close control (with `onExit`), the settings
    /// control (N70), the overview control (N67) and the voice button.
    @ViewBuilder private func controls(overview: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 10) {
            if showsRecenter && recenterInControls { SNavRecenterButton(texts: texts) { model.recenter() } }
            if let exit { SNavExitButton(texts: texts, action: exit) }
            if showsSettingsButton { SNavSettingsButton(texts: texts) { model.settingsOpen = true } }
            if overview { SNavOverviewButton(active: model.overviewing, texts: texts) { model.toggleOverview() } }
            if showsVoiceButton {
                SNavVoiceButton(muted: !model.voiceOn, texts: texts) { muted in
                    model.setVoice(!muted)
                    voiceChanged?(!muted)
                }
            }
        }
    }

    /// The end of the run: the app's panel, or "End of the run" with "Close".
    private var runEndedPanel: some View {
        Group {
            if let runEndedContent {
                runEndedContent(SNavRunEnded(nav: nav, stops: nav.stopStatuses, exit: exit))
            } else {
                HStack(spacing: 12) {
                    Text(texts.end).font(.system(size: 16, weight: .bold)).frame(maxWidth: .infinity, alignment: .leading)
                    if let exit {
                        Button(texts.exit, action: exit)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0x25 / 255, green: 0x63 / 255, blue: 0xEB / 255)))
                            .foregroundColor(.white)
                            .buttonStyle(.plain)
                    }
                }
            }
        }
        .foregroundColor(.black)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
        .shadow(radius: 8)
    }

    /// The distance left to the approached stop: the progress's when it is the next stop, else the approach's own.
    private func approachLeft(_ a: StopApproach) -> Double {
        if let p = nav.progress, p.leg == a.leg { return p.legLeftM }
        return a.distanceM
    }

    /// The offline corridor once a route is held and the map is ready (iOS); it follows the run on its own after.
    private func keepCorridor() {
        #if os(iOS)
        guard corridor, nav.route != nil, model.corridor == nil, let m = model.mapView else { return }
        let c = SNavOfflineCorridor(nav: nav, regions: SNavSMapOffline(map: m, language: { [weak nav, weak m] in nav?.route?.language ?? m?.language }))
        c.onChange = corridorChanged
        model.corridor = c
        c.attach()
        #endif
    }

    /// The map's options with the opening camera (DESIGN N65): at the vehicle (`SNavMapBinding.openingCamera`) when the
    /// app gave no centre of its own, so sMap's whole-world default is never drawn.
    static func openingOptions(_ options: SMapOptions, nav: NavController, bottomInset: Double) -> SMapOptions {
        guard options.center == nil,
              let c = SNavMapBinding.openingCamera(fix: nav.lastFix, route: nav.route, zoom: SNavMapBinding.defaultCruiseZoom,
                                                   pitch: SNavMapBinding.defaultPitch, bottomInset: bottomInset) else { return options }
        var o = options
        o.center = CLLocationCoordinate2D(latitude: c.center.lat, longitude: c.center.lng)
        o.zoom = c.zoom
        o.bearing = c.bearing
        o.pitch = c.pitch
        return o
    }

    @ViewBuilder private var map: some View {
        // The app's own camera is kept (N65); else the binding puts the camera at the vehicle at once as well.
        let own = mapOptions.center != nil
        let options = Self.openingOptions(mapOptions, nav: nav, bottomInset: Self.cardInset)
        #if os(iOS)
        SMapSwiftUIView(options: options) { m in
            model.mapView = m
            model.bind(SNavSMapSurface(map: m), nav: nav, bottomInset: Self.cardInset, opensAtVehicle: !own)
            keepCorridor()
        }
        #elseif os(macOS)
        SMapMacSwiftUIView(options: options) { m in
            model.bind(SNavSMapMacSurface(map: m), nav: nav, bottomInset: Self.cardInset, opensAtVehicle: !own)
        }
        #endif
    }

    private func bannerView(_ g: SNavGuidanceState) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if let p = nav.progress, next != nil, nav.state == .guiding {
                Text(texts.distance(p.toNextManeuverM, miles: miles))
                    .font(.system(size: 22, weight: .bold))
            }
            VStack(alignment: .leading, spacing: 4) {
                if g.exitNumber != nil || g.toward != nil {
                    HStack(spacing: 6) {
                        if let exit = g.exitNumber {
                            Text(exit)
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 4).fill(Color.white))
                        }
                        if let toward = g.toward {
                            Text(toward).font(.system(size: 15, weight: .medium)).lineLimit(1)
                        }
                    }
                }
                Text(banner)
                    .font(.system(size: 18, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let side = bannerSide { SNavSideChip(side: side, texts: texts) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if g.offline { offlineTag }
        }
        .foregroundColor(.white)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(red: 0x1E / 255, green: 0x3A / 255, blue: 0x8A / 255)))
        .shadow(radius: 4)
        .accessibilityElement(children: .combine)
    }

    private var offlineTag: some View {
        Text(texts.offline)
            .font(.system(size: 12, weight: .bold))
            .foregroundColor(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color(red: 0xFD / 255, green: 0x7E / 255, blue: 0x14 / 255)))
    }

    /// Free drive (DESIGN N41): the road's name, no maneuver.
    private func freeDriveBanner(_ g: SNavGuidanceState) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "car.fill").font(.system(size: 18))
            Text(g.roadName ?? texts.freeDrive)
                .font(.system(size: 18, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if g.offline { offlineTag }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(red: 0x1E / 255, green: 0x3A / 255, blue: 0x8A / 255)))
        .shadow(radius: 4)
    }

    private func fasterView(_ f: FasterRoute) -> some View {
        HStack(spacing: 8) {
            Text(texts.fasterRoute(texts.duration(f.savesS)))
                .frame(maxWidth: .infinity, alignment: .leading)
            // Confirm left, cancel right.
            Button(texts.take) { nav.acceptFaster() }
            Button(texts.keep) { nav.dismissFaster() }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
        .foregroundColor(.black)
        .shadow(radius: 4)
    }

    @ViewBuilder private var card: some View {
        if let p = nav.progress {
            let stops = nav.stopsLeft
            let nextStop = stops.first
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(texts.clock(Date().addingTimeInterval(p.stopEtasS.first ?? p.legLeftS)))
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(Color(red: 0x15 / 255, green: 0x80 / 255, blue: 0x3D / 255))
                    Text("\(texts.duration(p.legLeftS)) · \(texts.distance(p.legLeftM, miles: miles))")
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if let s = nextStop {
                        Text(s.isEnd ? texts.end : texts.stopNumber(s.stopNumber.map(String.init) ?? s.id)).fontWeight(.semibold)
                    }
                    Text(texts.stopsLeft(stops.filter { !$0.isEnd }.count))
                }
            }
            .foregroundColor(.black)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
            .shadow(radius: 8)
        }
    }
}

/// The end of a run for the app's panel (`SNavView.runEndedSlot`): the controller, every stop with its state and the
/// view's `onExit` (nil when the app gave none).
public struct SNavRunEnded {
    public let nav: NavController
    public let stops: [StopStatus]
    public let exit: (() -> Void)?
}

/// Whether the run ended, followed over the controller's states: once per run when the state turns `arrived`, again
/// after a new run; a view built on a controller already arrived is ended without being told.
struct SNavRunEnd: Equatable {
    private(set) var ended: Bool

    init(state: NavState) { ended = state == .arrived }

    /// The state turned `state`: true when this ends the run (`onRunEnded` is called).
    mutating func turns(_ state: NavState) -> Bool {
        let ends = state == .arrived && !ended
        if state == .arrived { ended = true } else if state != .failed { ended = false }
        return ends
    }
}

/// Where the re-center pill sits (DESIGN N55, N66): a corner of the view and the distance from its edges (points),
/// counted inside the room the view's own panels leave — the bottom corners above the bottom area and the open arrival
/// panel, the top corners under the banner and what stacks under it. Bottom right without `x` / `y` is the top of the
/// controls column; bottom left without `y` (the view's default, `SNavView.recenterDefault`) stacks 8 points above
/// the speedometer when that is at the bottom left too.
public struct SNavRecenterPlacement: Equatable {
    public enum Corner: String, CaseIterable {
        case bottomRight, bottomLeft, topRight, topLeft

        var alignment: Alignment {
            switch self {
            case .bottomRight: return .bottomTrailing
            case .bottomLeft: return .bottomLeading
            case .topRight: return .topTrailing
            case .topLeft: return .topLeading
            }
        }

        var left: Bool { self == .bottomLeft || self == .topLeft }
        var top: Bool { self == .topLeft || self == .topRight }
    }

    public var corner: Corner
    /// Points from the corner's side edge; nil 12.
    public var x: CGFloat?
    /// Points from the corner's top or bottom edge (the room's); nil 12.
    public var y: CGFloat?

    public init(corner: Corner = .bottomRight, x: CGFloat? = nil, y: CGFloat? = nil) {
        self.corner = corner; self.x = x; self.y = y
    }

    /// Bottom right without `x` / `y`: the top of the controls column (the default before N66).
    public var isDefault: Bool { corner == .bottomRight && x == nil && y == nil }
}

/// A place over the guidance view (DESIGN N55, N56, N59): a corner and the distance from its edges — the
/// back-to-the-vehicle button's, the speedometer's, the speed camera chip's. The same type as `SNavRecenterPlacement`.
public typealias SNavPlacement = SNavRecenterPlacement

/// The room the view's own panels take at each edge, for the button's place (N55).
struct SNavRecenterRoom: Equatable {
    /// From the bottom edge: the bottom area (with its padding) or the open arrival panel, whichever is taller.
    var bottom: CGFloat
    /// From the top edge: the banner and what stacks under it (with the padding).
    var top: CGFloat
    /// From the right edge: the arrival panel at the side.
    var trailing: CGFloat
    /// The speed-limit badge shows (bottom left keeps clear of it).
    var limit: Bool
}

extension SNavView {
    /// The speed-limit badge's height (the US sign, the taller) and the gap kept above it (N55).
    static let limitBadgeHeight: CGFloat = 64
    static let recenterGap: CGFloat = 12
    /// The gap between stacked overlays (N66, N69).
    static let stackGap: CGFloat = 8

    /// The speedometer and limit badge's height (N69): the US sign's when it shows, else the round badge's and the
    /// speedometer's.
    static func clusterHeight(_ g: SNavGuidanceState) -> CGFloat { g.speedLimit?.miles == true ? limitBadgeHeight : 56 }

    /// The room the panels leave (N55): `bottom` the bottom area's measured height (0 none), `sheet` the arrival
    /// panel's height at rest when it shows at the bottom, `top` what stacks under the top edge, `side` the arrival
    /// panel's width at the side.
    static func recenterRoom(bottom: CGFloat, sheet: CGFloat, top: CGFloat, side: CGFloat, limit: Bool) -> SNavRecenterRoom {
        let area = bottom > 0 ? bottom + CGFloat(bottomPadding) : 0
        return SNavRecenterRoom(bottom: max(area, sheet), top: top > 0 ? top + 8 : 0, trailing: side, limit: limit)
    }

    /// The button's padding from the view's edges at its corner (N55).
    static func recenterPadding(_ p: SNavRecenterPlacement, room: SNavRecenterRoom) -> EdgeInsets {
        let x = max(0, p.x ?? recenterGap), y = max(0, p.y ?? recenterGap)
        var e = EdgeInsets()
        if p.corner.left { e.leading = x } else { e.trailing = room.trailing + x }
        if p.corner.top {
            e.top = room.top + y
        } else {
            e.bottom = room.bottom + y
            // Bottom left without a distance of the app's: 8 points above the speedometer and limit badge when they show
            // there (N66), which sit 8 points above the room.
            if p.corner.left && p.y == nil && room.limit { e.bottom = room.bottom + stackGap + limitBadgeHeight + stackGap }
        }
        return e
    }
}

/// The height of what stacks under the top edge as it is laid out.
struct SNavTopHeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The map's following for an app that draws its own back-to-the-vehicle button (DESIGN N53, N55): given to the view
/// with `SNavView.following(_:)` (the hosting controllers make one of their own), `following` follows the map and
/// `recenter()` follows the vehicle again.
@MainActor
public final class SNavFollowing: ObservableObject {
    /// Whether the map follows the vehicle now (true before the view shows).
    @Published public private(set) var following = true
    var recenterCall: (() -> Void)?

    public init() {}

    /// The map follows the vehicle again (nothing before the view's map is ready).
    public func recenter() { recenterCall?() }

    func set(_ f: Bool) { if f != following { following = f } }

    /// Whether the map shows the overview (DESIGN N67).
    @Published public private(set) var overviewing = false
    var overviewCall: (() -> Void)?

    /// The whole route left, north up (DESIGN N67; nothing before the view's map is ready or without a route);
    /// `recenter()` ends it.
    public func overview() { overviewCall?() }

    func setOverviewing(_ o: Bool) { if o != overviewing { overviewing = o } }
}

/// The driver's changes in the settings sheet for the run (DESIGN N70): nil keeps the app's value.
struct SNavSettingsOverride: Equatable {
    var speedometer: Bool?
    var speedCameras: Bool?
    var speedCameraVoice: Bool?
    var trafficOnRoute: Bool?
}

/// The bottom area's height as it is laid out.
struct SNavBottomHeightKey: PreferenceKey {
    static var defaultValue: CGFloat? { nil }
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

#if os(iOS)
/// The guidance screen for UIKit apps.
public final class SNavViewController: UIHostingController<SNavView> {
    public init(nav: NavController, mapOptions: SMapOptions, texts: SNavTexts = SNavTexts(), voice: Bool = true,
                positions: AnyPublisher<NavFix, Never>? = nil, onArrive: ((NavStop) -> Void)? = nil) {
        super.init(rootView: SNavView(nav: nav, mapOptions: mapOptions, texts: texts, voice: voice, positions: positions, onArrive: onArrive)
            .following(SNavFollowing()))
    }

    /// A guidance view already set up (continuous mode's slots and options: `continuous`, `approachSlot`,
    /// `arrivalSlot`).
    public init(view: SNavView) { super.init(rootView: view.followingHandleValue == nil ? view.following(SNavFollowing()) : view) }

    /// Room at the bottom (points) for a sheet the app draws over the map (`SNavView.mapBottomInset`).
    public var mapBottomInset: CGFloat? {
        get { rootView.appBottomInsetValue }
        set { rootView = rootView.mapBottomInset(newValue) }
    }

    /// The voice on or off (`SNavView.voice`); it may change while the view is shown.
    public var voice: Bool {
        get { rootView.voice }
        set { rootView = rootView.voice(newValue) }
    }

    /// The room the map keeps free at the bottom as one fixed figure (`SNavView.bottomInset`); nil: measured.
    public var bottomInset: CGFloat? {
        get { rootView.fixedBottomInsetValue }
        set { rootView = rootView.bottomInset(newValue) }
    }

    /// Seconds after the driver's last move of the map before it follows again by itself (`SNavView.recenterAfter`,
    /// DESIGN N54); it may change while the view is shown.
    public var recenterAfterS: Double? {
        get { rootView.recenterAfterValue }
        set { rootView = rootView.recenterAfter(newValue) }
    }

    /// The back-to-the-vehicle button's place, nil for none (`SNavView.recenterButton`, DESIGN N55); it may change
    /// while the view is shown.
    public var recenterButton: SNavRecenterPlacement? {
        get { rootView.recenterPlacementValue }
        set { rootView = rootView.recenterButton(newValue) }
    }

    /// The speedometer and speed-limit badge's place, nil for neither (`SNavView.speedometer`, DESIGN N56); it may
    /// change while guiding.
    public var speedometer: SNavPlacement? {
        get { rootView.speedometerValue }
        set { rootView = rootView.speedometer(newValue) }
    }

    /// The speed camera chip's place, nil for no camera warnings (the default; `SNavView.speedCameras`, DESIGN
    /// N57–N59); it may change while guiding.
    public var speedCameras: SNavPlacement? {
        get { rootView.speedCamerasValue }
        set { rootView = rootView.speedCameras(newValue) }
    }

    /// Speak the speed cameras (`SNavView.speedCameraVoice`, DESIGN N58); default true.
    public var speedCameraVoice: Bool {
        get { rootView.speedCameraVoiceValue }
        set { rootView = rootView.speedCameraVoice(newValue) }
    }

    /// Live traffic on the route (`SNavView.trafficOnRoute`, DESIGN N61–N64); default true.
    public var trafficOnRoute: Bool {
        get { rootView.trafficOnRouteValue }
        set { rootView = rootView.trafficOnRoute(newValue) }
    }

    /// The overview control (`SNavView.overviewButton`, DESIGN N67); default true.
    public var overviewButton: Bool {
        get { rootView.overviewButtonShown }
        set { rootView = rootView.overviewButton(newValue) }
    }

    /// The settings control (`SNavView.settingsButton`, DESIGN N70); default true.
    public var settingsButton: Bool {
        get { rootView.settingsButtonShown }
        set { rootView = rootView.settingsButton(newValue) }
    }

    /// The built-in banner of a Connect command (`SNavView.commandBanner`, DESIGN N78); default true.
    public var commandBanner: Bool {
        get { rootView.commandBannerShown }
        set { rootView = rootView.commandBanner(newValue) }
    }

    /// Leave through `onExit` after a Connect `end` (`SNavView.exitOnEnd`, DESIGN N78); default true.
    public var exitOnEnd: Bool {
        get { rootView.exitOnEndValue }
        set { rootView = rootView.exitOnEnd(newValue) }
    }

    /// The junction view (`SNavView.junctionView`, DESIGN N81); default true, false: 0.2.22's camera.
    public var junctionView: Bool {
        get { rootView.junctionViewValue }
        set { rootView = rootView.junctionView(newValue) }
    }

    /// The destination's building in 3D near the stop (`SNavView.destinationBuildings`, DESIGN N102); default true.
    public var destinationBuildings: Bool {
        get { rootView.destinationBuildingsValue }
        set { rootView = rootView.destinationBuildings(newValue) }
    }

    /// The junction card under the banner (`SNavView.junctionCard`, DESIGN N82); default true.
    public var junctionCard: Bool {
        get { rootView.junctionCardShown }
        set { rootView = rootView.junctionCard(newValue) }
    }

    /// The app's own junction card (`SNavView.junctionCardBuilder`, DESIGN N82), drawn by a UIKit / AppKit view.
    public func setJunctionCard<V: View>(@ViewBuilder _ content: @escaping (SNavJunction) -> V) {
        rootView = rootView.junctionCardBuilder(content)
    }

    /// Whether the settings sheet may offer live traffic (`SNavView.trafficOnRouteAllowed`, DESIGN N70); default true.
    public var trafficOnRouteAllowed: Bool {
        get { rootView.trafficOnRouteAllowedValue }
        set { rootView = rootView.trafficOnRouteAllowed(newValue) }
    }

    /// The map's following (DESIGN N53): `following.following`, `following.recenter()` (the view's own handle, or the
    /// one the app gave with `SNavView.following(_:)`).
    public var following: SNavFollowing { rootView.followingHandleValue ?? SNavFollowing() }

    /// The map follows the vehicle again (DESIGN N53), as the back-to-the-vehicle button does.
    public func recenter() { following.recenter() }

    /// The whole route left, north up (DESIGN N67), as the overview control does.
    public func overview() { following.overview() }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
#elseif os(macOS)
/// The guidance screen for AppKit apps (a view).
public final class SNavNSView: NSHostingView<SNavView> {
    public init(nav: NavController, mapOptions: SMapOptions, texts: SNavTexts = SNavTexts(), voice: Bool = true,
                positions: AnyPublisher<NavFix, Never>? = nil, onArrive: ((NavStop) -> Void)? = nil) {
        super.init(rootView: SNavView(nav: nav, mapOptions: mapOptions, texts: texts, voice: voice, positions: positions, onArrive: onArrive)
            .following(SNavFollowing()))
    }

    /// A guidance view already set up (continuous mode's slots and options).
    public init(view: SNavView) { super.init(rootView: view.followingHandleValue == nil ? view.following(SNavFollowing()) : view) }

    /// Room at the bottom (points) for a sheet the app draws over the map (`SNavView.mapBottomInset`).
    public var mapBottomInset: CGFloat? {
        get { rootView.appBottomInsetValue }
        set { rootView = rootView.mapBottomInset(newValue) }
    }

    /// The voice on or off (`SNavView.voice`); it may change while the view is shown.
    public var voice: Bool {
        get { rootView.voice }
        set { rootView = rootView.voice(newValue) }
    }

    /// The room the map keeps free at the bottom as one fixed figure (`SNavView.bottomInset`); nil: measured.
    public var bottomInset: CGFloat? {
        get { rootView.fixedBottomInsetValue }
        set { rootView = rootView.bottomInset(newValue) }
    }

    @available(*, unavailable)
    required init(rootView: SNavView) { super.init(rootView: rootView) }

    /// Seconds after the driver's last move of the map before it follows again by itself (`SNavView.recenterAfter`,
    /// DESIGN N54); it may change while the view is shown.
    public var recenterAfterS: Double? {
        get { rootView.recenterAfterValue }
        set { rootView = rootView.recenterAfter(newValue) }
    }

    /// The back-to-the-vehicle button's place, nil for none (`SNavView.recenterButton`, DESIGN N55); it may change
    /// while the view is shown.
    public var recenterButton: SNavRecenterPlacement? {
        get { rootView.recenterPlacementValue }
        set { rootView = rootView.recenterButton(newValue) }
    }

    /// The speedometer and speed-limit badge's place, nil for neither (`SNavView.speedometer`, DESIGN N56); it may
    /// change while guiding.
    public var speedometer: SNavPlacement? {
        get { rootView.speedometerValue }
        set { rootView = rootView.speedometer(newValue) }
    }

    /// The speed camera chip's place, nil for no camera warnings (the default; `SNavView.speedCameras`, DESIGN
    /// N57–N59); it may change while guiding.
    public var speedCameras: SNavPlacement? {
        get { rootView.speedCamerasValue }
        set { rootView = rootView.speedCameras(newValue) }
    }

    /// Speak the speed cameras (`SNavView.speedCameraVoice`, DESIGN N58); default true.
    public var speedCameraVoice: Bool {
        get { rootView.speedCameraVoiceValue }
        set { rootView = rootView.speedCameraVoice(newValue) }
    }

    /// Live traffic on the route (`SNavView.trafficOnRoute`, DESIGN N61–N64); default true.
    public var trafficOnRoute: Bool {
        get { rootView.trafficOnRouteValue }
        set { rootView = rootView.trafficOnRoute(newValue) }
    }

    /// The overview control (`SNavView.overviewButton`, DESIGN N67); default true.
    public var overviewButton: Bool {
        get { rootView.overviewButtonShown }
        set { rootView = rootView.overviewButton(newValue) }
    }

    /// The settings control (`SNavView.settingsButton`, DESIGN N70); default true.
    public var settingsButton: Bool {
        get { rootView.settingsButtonShown }
        set { rootView = rootView.settingsButton(newValue) }
    }

    /// The built-in banner of a Connect command (`SNavView.commandBanner`, DESIGN N78); default true.
    public var commandBanner: Bool {
        get { rootView.commandBannerShown }
        set { rootView = rootView.commandBanner(newValue) }
    }

    /// Leave through `onExit` after a Connect `end` (`SNavView.exitOnEnd`, DESIGN N78); default true.
    public var exitOnEnd: Bool {
        get { rootView.exitOnEndValue }
        set { rootView = rootView.exitOnEnd(newValue) }
    }

    /// The junction view (`SNavView.junctionView`, DESIGN N81); default true, false: 0.2.22's camera.
    public var junctionView: Bool {
        get { rootView.junctionViewValue }
        set { rootView = rootView.junctionView(newValue) }
    }

    /// The destination's building in 3D near the stop (`SNavView.destinationBuildings`, DESIGN N102); default true.
    public var destinationBuildings: Bool {
        get { rootView.destinationBuildingsValue }
        set { rootView = rootView.destinationBuildings(newValue) }
    }

    /// The junction card under the banner (`SNavView.junctionCard`, DESIGN N82); default true.
    public var junctionCard: Bool {
        get { rootView.junctionCardShown }
        set { rootView = rootView.junctionCard(newValue) }
    }

    /// The app's own junction card (`SNavView.junctionCardBuilder`, DESIGN N82), drawn by a UIKit / AppKit view.
    public func setJunctionCard<V: View>(@ViewBuilder _ content: @escaping (SNavJunction) -> V) {
        rootView = rootView.junctionCardBuilder(content)
    }

    /// Whether the settings sheet may offer live traffic (`SNavView.trafficOnRouteAllowed`, DESIGN N70); default true.
    public var trafficOnRouteAllowed: Bool {
        get { rootView.trafficOnRouteAllowedValue }
        set { rootView = rootView.trafficOnRouteAllowed(newValue) }
    }

    /// The map's following (DESIGN N53): `following.following`, `following.recenter()` (the view's own handle, or the
    /// one the app gave with `SNavView.following(_:)`).
    public var following: SNavFollowing { rootView.followingHandleValue ?? SNavFollowing() }

    /// The map follows the vehicle again (DESIGN N53), as the back-to-the-vehicle button does.
    public func recenter() { following.recenter() }

    /// The whole route left, north up (DESIGN N67), as the overview control does.
    public func overview() { following.overview() }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// The guidance screen for AppKit apps (a view controller).
public final class SNavViewController: NSHostingController<SNavView> {
    public init(nav: NavController, mapOptions: SMapOptions, texts: SNavTexts = SNavTexts(), voice: Bool = true,
                positions: AnyPublisher<NavFix, Never>? = nil, onArrive: ((NavStop) -> Void)? = nil) {
        super.init(rootView: SNavView(nav: nav, mapOptions: mapOptions, texts: texts, voice: voice, positions: positions, onArrive: onArrive)
            .following(SNavFollowing()))
    }

    /// A guidance view already set up (continuous mode's slots and options).
    public init(view: SNavView) { super.init(rootView: view.followingHandleValue == nil ? view.following(SNavFollowing()) : view) }

    /// Room at the bottom (points) for a sheet the app draws over the map (`SNavView.mapBottomInset`).
    public var mapBottomInset: CGFloat? {
        get { rootView.appBottomInsetValue }
        set { rootView = rootView.mapBottomInset(newValue) }
    }

    /// The voice on or off (`SNavView.voice`); it may change while the view is shown.
    public var voice: Bool {
        get { rootView.voice }
        set { rootView = rootView.voice(newValue) }
    }

    /// The room the map keeps free at the bottom as one fixed figure (`SNavView.bottomInset`); nil: measured.
    public var bottomInset: CGFloat? {
        get { rootView.fixedBottomInsetValue }
        set { rootView = rootView.bottomInset(newValue) }
    }

    /// Seconds after the driver's last move of the map before it follows again by itself (`SNavView.recenterAfter`,
    /// DESIGN N54); it may change while the view is shown.
    public var recenterAfterS: Double? {
        get { rootView.recenterAfterValue }
        set { rootView = rootView.recenterAfter(newValue) }
    }

    /// The back-to-the-vehicle button's place, nil for none (`SNavView.recenterButton`, DESIGN N55); it may change
    /// while the view is shown.
    public var recenterButton: SNavRecenterPlacement? {
        get { rootView.recenterPlacementValue }
        set { rootView = rootView.recenterButton(newValue) }
    }

    /// The speedometer and speed-limit badge's place, nil for neither (`SNavView.speedometer`, DESIGN N56); it may
    /// change while guiding.
    public var speedometer: SNavPlacement? {
        get { rootView.speedometerValue }
        set { rootView = rootView.speedometer(newValue) }
    }

    /// The speed camera chip's place, nil for no camera warnings (the default; `SNavView.speedCameras`, DESIGN
    /// N57–N59); it may change while guiding.
    public var speedCameras: SNavPlacement? {
        get { rootView.speedCamerasValue }
        set { rootView = rootView.speedCameras(newValue) }
    }

    /// Speak the speed cameras (`SNavView.speedCameraVoice`, DESIGN N58); default true.
    public var speedCameraVoice: Bool {
        get { rootView.speedCameraVoiceValue }
        set { rootView = rootView.speedCameraVoice(newValue) }
    }

    /// Live traffic on the route (`SNavView.trafficOnRoute`, DESIGN N61–N64); default true.
    public var trafficOnRoute: Bool {
        get { rootView.trafficOnRouteValue }
        set { rootView = rootView.trafficOnRoute(newValue) }
    }

    /// The overview control (`SNavView.overviewButton`, DESIGN N67); default true.
    public var overviewButton: Bool {
        get { rootView.overviewButtonShown }
        set { rootView = rootView.overviewButton(newValue) }
    }

    /// The settings control (`SNavView.settingsButton`, DESIGN N70); default true.
    public var settingsButton: Bool {
        get { rootView.settingsButtonShown }
        set { rootView = rootView.settingsButton(newValue) }
    }

    /// The built-in banner of a Connect command (`SNavView.commandBanner`, DESIGN N78); default true.
    public var commandBanner: Bool {
        get { rootView.commandBannerShown }
        set { rootView = rootView.commandBanner(newValue) }
    }

    /// Leave through `onExit` after a Connect `end` (`SNavView.exitOnEnd`, DESIGN N78); default true.
    public var exitOnEnd: Bool {
        get { rootView.exitOnEndValue }
        set { rootView = rootView.exitOnEnd(newValue) }
    }

    /// The junction view (`SNavView.junctionView`, DESIGN N81); default true, false: 0.2.22's camera.
    public var junctionView: Bool {
        get { rootView.junctionViewValue }
        set { rootView = rootView.junctionView(newValue) }
    }

    /// The destination's building in 3D near the stop (`SNavView.destinationBuildings`, DESIGN N102); default true.
    public var destinationBuildings: Bool {
        get { rootView.destinationBuildingsValue }
        set { rootView = rootView.destinationBuildings(newValue) }
    }

    /// The junction card under the banner (`SNavView.junctionCard`, DESIGN N82); default true.
    public var junctionCard: Bool {
        get { rootView.junctionCardShown }
        set { rootView = rootView.junctionCard(newValue) }
    }

    /// The app's own junction card (`SNavView.junctionCardBuilder`, DESIGN N82), drawn by a UIKit / AppKit view.
    public func setJunctionCard<V: View>(@ViewBuilder _ content: @escaping (SNavJunction) -> V) {
        rootView = rootView.junctionCardBuilder(content)
    }

    /// Whether the settings sheet may offer live traffic (`SNavView.trafficOnRouteAllowed`, DESIGN N70); default true.
    public var trafficOnRouteAllowed: Bool {
        get { rootView.trafficOnRouteAllowedValue }
        set { rootView = rootView.trafficOnRouteAllowed(newValue) }
    }

    /// The map's following (DESIGN N53): `following.following`, `following.recenter()` (the view's own handle, or the
    /// one the app gave with `SNavView.following(_:)`).
    public var following: SNavFollowing { rootView.followingHandleValue ?? SNavFollowing() }

    /// The map follows the vehicle again (DESIGN N53), as the back-to-the-vehicle button does.
    public func recenter() { following.recenter() }

    /// The whole route left, north up (DESIGN N67), as the overview control does.
    public func overview() { following.overview() }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
#endif
