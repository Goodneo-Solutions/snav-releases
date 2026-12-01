import Combine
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
    @Published var muted = false {
        didSet { speaker?.muted = muted }
    }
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

    /// Whether `stop`'s line is the first of its place: no other stop awaiting with it has had its line spoken
    /// (several stops at one place arrive, and are left, together: one spoken line, DESIGN N27 notes).
    static func firstOfPlace(_ stop: String, awaiting: [NavStop], spoken: Set<String>) -> Bool {
        !awaiting.contains { $0.id != stop && spoken.contains($0.id) }
    }

    func appear(nav: NavController, voice: Bool, positions: AnyPublisher<NavFix, Never>?, onArrive: ((NavStop) -> Void)?,
                continuous: SNavContinuousOptions = SNavContinuousOptions()) {
        guard bag.isEmpty else { return }
        positions?.receive(on: DispatchQueue.main).sink { [weak nav] f in nav?.update(f) }.store(in: &bag)
        nav.onArrive.sink { onArrive?($0) }.store(in: &bag)
        if voice, speaker == nil {
            let s = SNavSpeaker(nav: nav)
            s.muted = muted
            s.attach()
            speaker = s
        }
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

    func bind(_ surface: SNavMapSurface, nav: NavController, bottomInset: Double) {
        guard binding == nil else { return }
        let b = SNavMapBinding(surface: surface, nav: nav)
        b.bottomInset = inset ?? bottomInset
        binding = b
        Task { try? await b.attach() }
    }

    /// The room at the bottom the vehicle is kept above, now and for a binding made later.
    func setInset(_ points: Double) {
        inset = points
        binding?.setBottomInset(points)
    }

    func disappear() {
        bag.removeAll()
        speaker?.detach()
        speaker = nil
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
/// In continuous mode (`NavOptions.continuous`, DESIGN N23–N27) the view also shows an approach card under the banner
/// and, at each stop, an arrival panel with the app's own content (`approachSlot`, `arrivalSlot`), asks what to do when
/// the driver leaves a stop unfinished, and speaks those moments (`continuous(_:)`); the map, the vehicle, the banner
/// and the voice keep running under them.
public struct SNavView: View {
    @ObservedObject public var nav: NavController
    public let mapOptions: SMapOptions
    public let texts: SNavTexts
    public let voice: Bool
    public let positions: AnyPublisher<NavFix, Never>?
    public let onArrive: ((NavStop) -> Void)?
    private let bottom: ((NavProgress?) -> AnyView)?
    private var continuousOptions = SNavContinuousOptions()
    private var approachContent: ((StopApproach) -> AnyView)?
    private var arrivalContent: ((NavStop) -> AnyView)?
    private var appBottomInset: CGFloat?
    @StateObject private var model = SNavViewModel()
    @State private var approachFolded = false
    @State private var detent: SNavPanelDetent = .half

    /// Room the bottom card takes: the map keeps the position in the middle of what is left.
    static let cardInset = 140.0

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

    #if os(iOS)
    /// `approachSlot` with a UIKit view (made once per approach).
    public func approachSlotUIView(_ uiView: @escaping (StopApproach) -> UIView) -> SNavView {
        approachSlot { a in SNavHostedView { uiView(a) } }
    }

    /// `arrivalSlot` with a UIKit view.
    public func arrivalSlotUIView(_ uiView: @escaping (NavStop) -> UIView) -> SNavView {
        arrivalSlot { s in SNavHostedView { uiView(s) } }
    }
    #elseif os(macOS)
    /// `approachSlot` with an AppKit view.
    public func approachSlotNSView(_ nsView: @escaping (StopApproach) -> NSView) -> SNavView {
        approachSlot { a in SNavHostedView { nsView(a) } }
    }

    /// `arrivalSlot` with an AppKit view.
    public func arrivalSlotNSView(_ nsView: @escaping (NavStop) -> NSView) -> SNavView {
        arrivalSlot { s in SNavHostedView { nsView(s) } }
    }
    #endif

    /// The app's room at the bottom (`mapBottomInset`).
    var appBottomInsetValue: CGFloat? { appBottomInset }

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

    private var next: NavManeuver? {
        guard let p = nav.progress, let r = nav.route else { return nil }
        return SNavMapPlan.nextManeuver(r, p)
    }

    /// The banner's text: the state while there is no guidance, else the next maneuver (sPath's text).
    var banner: String {
        switch nav.state {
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
            let inset = mapInset(size: geo.size, side: side)
            ZStack(alignment: .bottom) {
                map.ignoresSafeArea()
                    .onAppear { model.setInset(inset) }
                    .onChange(of: inset) { model.setInset($0) }
                VStack(spacing: 8) {
                    if !banner.isEmpty { bannerView }
                    if continuousOn, continuousOptions.showApproach, nav.awaiting.isEmpty, let a = nav.approaching {
                        SNavApproachCard(approach: a, distance: texts.distance(approachLeft(a), miles: miles), texts: texts,
                                         content: approachContent?(a), folded: $approachFolded)
                    }
                    if let l = model.leftPrompt {
                        SNavLeftPrompt(left: l, stops: model.leftPlace, distance: texts.distance(l.distanceM, miles: miles), texts: texts,
                                       choices: leftChoices) { model.closePrompt() }
                    }
                    if let f = nav.offeredFaster { fasterView(f) }
                    Spacer()
                    if !showsArrival || side {
                        if let bottom { bottom(nav.progress) } else { card }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .padding(.trailing, showsArrival && side ? min(420, max(300, geo.size.width * 0.36)) + 12 : 0)
                if showsArrival {
                    let panel = SNavArrivalPanel(stops: nav.awaiting, texts: texts, height: continuousOptions.arrivalHeight, side: side,
                                                 size: geo.size, content: arrivalContent,
                                                 complete: { [nav] in nav.completeStops($0.map(\.id)) },
                                                 skip: { [nav] in for s in $0 { nav.skipStop(s.id) } },
                                                 detent: $detent)
                    if side {
                        HStack { Spacer(); panel }.padding(12).frame(maxHeight: .infinity, alignment: .top)
                    } else {
                        panel.transition(.move(edge: .bottom))
                    }
                }
            }
        }
        .onAppear { model.appear(nav: nav, voice: voice, positions: positions, onArrive: onArrive, continuous: continuousOptions) }
        .onDisappear { model.disappear() }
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

    /// The room the map keeps the vehicle above: the bottom card's, the arrival panel's at rest while it shows at the
    /// bottom, or the app's (`mapBottomInset`), the largest; never more than leaves 120 points of map.
    func mapInset(size: CGSize, side: Bool) -> Double {
        var own = Self.cardInset
        if showsArrival && !side {
            own = Double(SNavPanelMath.restHeight(detent, height: continuousOptions.arrivalHeight, in: size.height))
        }
        let want = max(own, Double(appBottomInset ?? 0))
        return max(0, min(want, Double(size.height) - 120))
    }

    /// The distance left to the approached stop: the progress's when it is the next stop, else the approach's own.
    private func approachLeft(_ a: StopApproach) -> Double {
        if let p = nav.progress, p.leg == a.leg { return p.legLeftM }
        return a.distanceM
    }

    @ViewBuilder private var map: some View {
        #if os(iOS)
        SMapSwiftUIView(options: mapOptions) { m in model.bind(SNavSMapSurface(map: m), nav: nav, bottomInset: Self.cardInset) }
        #elseif os(macOS)
        SMapMacSwiftUIView(options: mapOptions) { m in model.bind(SNavSMapMacSurface(map: m), nav: nav, bottomInset: Self.cardInset) }
        #endif
    }

    private var bannerView: some View {
        HStack(alignment: .center, spacing: 12) {
            if let p = nav.progress, next != nil, nav.state == .guiding {
                Text(texts.distance(p.toNextManeuverM, miles: miles))
                    .font(.system(size: 22, weight: .bold))
            }
            Text(banner)
                .font(.system(size: 18, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundColor(.white)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(red: 0x1E / 255, green: 0x3A / 255, blue: 0x8A / 255)))
        .shadow(radius: 4)
        .accessibilityElement(children: .combine)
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
                if voice {
                    Button {
                        model.muted.toggle()
                    } label: {
                        Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 20))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.muted ? texts.unmute : texts.mute)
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

#if os(iOS)
/// The guidance screen for UIKit apps.
public final class SNavViewController: UIHostingController<SNavView> {
    public init(nav: NavController, mapOptions: SMapOptions, texts: SNavTexts = SNavTexts(), voice: Bool = true,
                positions: AnyPublisher<NavFix, Never>? = nil, onArrive: ((NavStop) -> Void)? = nil) {
        super.init(rootView: SNavView(nav: nav, mapOptions: mapOptions, texts: texts, voice: voice, positions: positions, onArrive: onArrive))
    }

    /// A guidance view already set up (continuous mode's slots and options: `continuous`, `approachSlot`,
    /// `arrivalSlot`).
    public init(view: SNavView) { super.init(rootView: view) }

    /// Room at the bottom (points) for a sheet the app draws over the map (`SNavView.mapBottomInset`).
    public var mapBottomInset: CGFloat? {
        get { rootView.appBottomInsetValue }
        set { rootView = rootView.mapBottomInset(newValue) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
#elseif os(macOS)
/// The guidance screen for AppKit apps (a view).
public final class SNavNSView: NSHostingView<SNavView> {
    public init(nav: NavController, mapOptions: SMapOptions, texts: SNavTexts = SNavTexts(), voice: Bool = true,
                positions: AnyPublisher<NavFix, Never>? = nil, onArrive: ((NavStop) -> Void)? = nil) {
        super.init(rootView: SNavView(nav: nav, mapOptions: mapOptions, texts: texts, voice: voice, positions: positions, onArrive: onArrive))
    }

    /// A guidance view already set up (continuous mode's slots and options).
    public init(view: SNavView) { super.init(rootView: view) }

    /// Room at the bottom (points) for a sheet the app draws over the map (`SNavView.mapBottomInset`).
    public var mapBottomInset: CGFloat? {
        get { rootView.appBottomInsetValue }
        set { rootView = rootView.mapBottomInset(newValue) }
    }

    @available(*, unavailable)
    required init(rootView: SNavView) { super.init(rootView: rootView) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// The guidance screen for AppKit apps (a view controller).
public final class SNavViewController: NSHostingController<SNavView> {
    public init(nav: NavController, mapOptions: SMapOptions, texts: SNavTexts = SNavTexts(), voice: Bool = true,
                positions: AnyPublisher<NavFix, Never>? = nil, onArrive: ((NavStop) -> Void)? = nil) {
        super.init(rootView: SNavView(nav: nav, mapOptions: mapOptions, texts: texts, voice: voice, positions: positions, onArrive: onArrive))
    }

    /// A guidance view already set up (continuous mode's slots and options).
    public init(view: SNavView) { super.init(rootView: view) }

    /// Room at the bottom (points) for a sheet the app draws over the map (`SNavView.mapBottomInset`).
    public var mapBottomInset: CGFloat? {
        get { rootView.appBottomInsetValue }
        set { rootView = rootView.mapBottomInset(newValue) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
#endif
