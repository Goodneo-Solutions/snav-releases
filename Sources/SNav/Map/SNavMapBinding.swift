import Combine
import Foundation

/// Draws a `NavController`'s guidance on an sMap map (DESIGN N10), only through sMap's public calls:
/// - the run: the current leg (travelled grey as the mark moves, M137) and the legs after it, lighter; the stops;
/// - the snapped position pushed as an external source (M128, M129), the map following the course (M133);
/// - the next maneuver's arrow (M141); the camera closer before a turn (M138);
/// - while the progress is calm (N49, `NavOptions.power` saving) the place is pushed every second time only and the
///   map draws at most `calmFps` frames a second;
/// - following lost and taken back (N53, N54): sMap ends the tracking on a pan and tells it; the binding says so
///   (`following`, `onFollowingChange`), `recenter()` follows again, and `recenterAfterS` seconds after the person's
///   last camera move it does so by itself;
/// - live traffic (N62, while `NavController.trafficOnRoute`): the stretches of the route ahead coloured by congestion
///   over the route line, an icon per traffic event; a tap on one selects it (`selectedTraffic`) for the view's card.
///
/// Map calls are made one after another; while one is drawing, only the newest progress waits.
@MainActor
public final class SNavMapBinding {
    public let surface: SNavMapSurface
    public let nav: NavController

    /// The tracking camera on the way, and the zoom before a turn (`turnZoomWithinM` metres or closer).
    public var cruiseZoom = 16.5
    public var turnZoom = 18.0
    public var turnZoomWithinM = 200.0
    public var pitch = 45.0
    /// Room at the bottom for the app's card (points): the position sits in the middle of what is left. Set before
    /// `attach`; afterwards `setBottomInset`.
    public var bottomInset = 0.0

    public static let legLayer = "snav-leg"
    public static let legCasing = "snav-leg-casing"
    public static let laterLayer = "snav-later"
    public static let stopsLayer = "snav-stops"
    /// Continuous mode: every stop of the run as a numbered pin (N28), instead of the points of `stopsLayer`.
    public static let stopPinsLayer = "snav-stop-pins"
    /// The first leg's alternatives (N35), grey under the route.
    public static let alternativesLayer = "snav-alternatives"
    /// Live traffic (N62): one line layer per congestion level (`trafficLayer(_:)`) and the events' icons.
    public static func trafficLayer(_ level: NavCongestion) -> String { "snav-traffic-\(level.rawValue)" }
    public static let trafficEventsLayer = "snav-traffic-events"
    static let trafficLayers = NavCongestion.allCases.map(trafficLayer) + [trafficEventsLayer]
    static let layers = [legLayer, legCasing, laterLayer, stopsLayer, stopPinsLayer, alternativesLayer] + trafficLayers

    /// The labels of the alternatives ("+4 min"), in the device's language by default.
    public var texts = SNavTexts()

    private var bag = Set<AnyCancellable>()
    private var drawnRoute: NavRoute?
    private var drawnLeg = -1
    private var close: Bool?
    private var arrowFor: Int?
    private var queue: [Work] = []
    private var working = false
    /// The last error of a map call (drawing goes on).
    public private(set) var lastError: Error?

    private var drawnPins: JSONValue?

    private var attached = false

    private var drawnAlternatives: [AlternativeRoute] = []

    /// What the traffic layers show now (layer id → data), empty when none.
    private var drawnTraffic: [String: JSONValue] = [:]

    /// The traffic event tapped (N62), nil when no card shows.
    public private(set) var selectedTraffic: NavTrafficEvent?
    private let trafficSubject = PassthroughSubject<NavTrafficEvent?, Never>()
    /// Every change of `selectedTraffic`: an event tapped, or the card closed (nil).
    public var onTrafficSelected: AnyPublisher<NavTrafficEvent?, Never> { trafficSubject.eraseToAnyPublisher() }

    /// Selects the traffic event `id` of the route held (as a tap on its icon does); nil, or an id the route does not
    /// have, closes the card.
    public func selectTraffic(_ id: String?) {
        let e = id.flatMap { id in nav.route?.legs.lazy.flatMap(\.trafficEvents).first { $0.id == id } }
        guard e != selectedTraffic else { return }
        selectedTraffic = e
        trafficSubject.send(e)
    }

    /// Closes the traffic card.
    public func dismissTraffic() { selectTraffic(nil) }

    private var calmSeen = 0
    private var calmApplied = false

    /// Whether the place of a progress is pushed to the map, given how many calm ones came before it in a row (N49):
    /// every one normally, every second one while calm (the first calm one is pushed).
    public nonisolated static func pushesPlace(calm: Bool, calmBefore: Int) -> Bool { !calm || calmBefore % 2 == 0 }

    /// The map's frame rate while the progress is calm (N49), frames a second.
    public static let calmFps = 10

    /// The map's own part of calm (N49): `calmFps` frames a second while `calm`, no cap otherwise (sMap 1.6.20
    /// `setMaxFps`); called each time calm changes and with false at `detach`.
    private func applyCalm(_ calm: Bool) async {
        await surface.setMaxFps(calm ? Self.calmFps : nil)
    }

    private enum Work { case redraw, progress(NavProgress), pins, inset, alternatives, clear, follow, traffic }

    // MARK: following (N53, N54)

    /// The default of `recenterAfterS` (N54).
    public nonisolated static let recenterAfterDefault = 10.0

    /// The seconds of `recenterAfterS` as N54 takes them: 0 never; above 0 at least 3, at most 300; anything else
    /// (nil, negative, not a number) the default 10.
    public nonisolated static func recenterSeconds(_ s: Double?) -> Double {
        guard let s, s.isFinite, s >= 0 else { return recenterAfterDefault }
        if s == 0 { return 0 }
        return min(300, max(3, s))
    }

    /// Whether the map follows the vehicle now (N53): false once the person moved it away (any tracking mode other
    /// than `followCourse` while attached), true again after `recenter`.
    public private(set) var following = true
    private let followingSubject = PassthroughSubject<Bool, Never>()
    /// Every change of `following` (N53).
    public var onFollowingChange: AnyPublisher<Bool, Never> { followingSubject.eraseToAnyPublisher() }

    /// The seconds after the person's last camera move, while the map does not follow, before it follows again by
    /// itself (N54; default 10, 0 never). Set before `attach`; afterwards `setRecenterAfter`.
    public var recenterAfterS: Double {
        get { recenterAfter }
        set { recenterAfter = Self.recenterSeconds(newValue) }
    }
    private var recenterAfter = SNavMapBinding.recenterAfterDefault

    /// Runs `work` after `seconds`; answers the call that cancels it (tests give their own clock).
    typealias Scheduler = (_ seconds: Double, _ work: @escaping @MainActor () -> Void) -> () -> Void
    var schedule: Scheduler = { seconds, work in
        let task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { work() }
        }
        return { task.cancel() }
    }
    private var cancelRecenter: (() -> Void)?

    /// The seconds before the map follows again by itself from now on (N54; 0 never; normalised as
    /// `recenterSeconds`); a count running starts again.
    public func setRecenterAfter(_ seconds: Double?) {
        recenterAfter = Self.recenterSeconds(seconds)
        if !following { armRecenter() }
    }

    /// The map follows the vehicle again (N53): `followCourse` with the camera of the moment (`turnZoom` within
    /// `turnZoomWithinM` of a turn, else `cruiseZoom`; the pitch; the bottom inset of now), easing in as sMap does.
    /// Nothing before `attach`.
    public func recenter() {
        guard attached else { return }
        setFollowing(true)
        enqueue(.follow)
    }

    private func setFollowing(_ now: Bool) {
        if now { disarmRecenter() } else { armRecenter() }
        guard now != following else { return }
        following = now
        followingSubject.send(now)
    }

    /// The count to following again (N54) from now; none with 0.
    private func armRecenter() {
        disarmRecenter()
        guard recenterAfter > 0, attached else { return }
        cancelRecenter = schedule(recenterAfter) { [weak self] in
            guard let self else { return }
            self.cancelRecenter = nil
            if !self.following { self.recenter() }
        }
    }

    private func disarmRecenter() {
        cancelRecenter?()
        cancelRecenter = nil
    }

    /// sMap's tracking changes and the camera's moves (N53, N54).
    private func watchTracking() async {
        await surface.watchTracking({ [weak self] mode in
            guard let self, self.attached else { return }
            self.setFollowing(mode == "followCourse")
        }, onMove: { [weak self] in
            // Every move of the person's while not following starts the count again (following, the moves are sMap's).
            guard let self, self.attached, !self.following else { return }
            self.armRecenter()
        })
    }

    public init(surface: SNavMapSurface, nav: NavController) {
        self.surface = surface
        self.nav = nav
    }

    /// Starts drawing; call once the map is ready.
    public func attach() async throws {
        try await surface.startFollowing(zoom: cruiseZoom, pitch: pitch, bottomInset: bottomInset)
        attached = true
        following = true
        await watchTracking()
        nav.onRoute.sink { [weak self] _ in self?.enqueue(.redraw) }.store(in: &bag)
        nav.onArrive.sink { [weak self] _ in self?.enqueue(.redraw) }.store(in: &bag)
        nav.onProgress.sink { [weak self] p in self?.enqueue(.progress(p)) }.store(in: &bag)
        nav.onAlternatives.sink { [weak self] _ in self?.enqueue(.alternatives) }.store(in: &bag)
        nav.onState.sink { [weak self] s in if s == .freeDrive { self?.enqueue(.clear) } }.store(in: &bag)
        nav.$trafficOnRoute.dropFirst().sink { [weak self] _ in self?.enqueue(.traffic) }.store(in: &bag)
        if nav.options.continuous {
            nav.$stopStatuses.combineLatest(nav.$runStops).sink { [weak self] _ in self?.enqueue(.pins) }.store(in: &bag)
        }
        if nav.route != nil { enqueue(.redraw) }
        if !nav.alternatives.isEmpty { enqueue(.alternatives) }
    }

    /// Stops drawing and takes the layers away.
    public func detach() async {
        attached = false
        bag.removeAll()
        queue.removeAll()
        disarmRecenter()
        await surface.watchTracking(nil, onMove: nil)
        setFollowing(true)
        if calmApplied {
            calmApplied = false
            await applyCalm(false)
        }
        calmSeen = 0
        for id in Self.layers { await surface.removeLayer(id) }
        drawnRoute = nil
        drawnLeg = -1
        drawnPins = nil
        drawnAlternatives = []
        drawnTraffic = [:]
        dismissTraffic()
        await surface.stopFollowing()
    }

    /// Changes the room at the bottom (points) the vehicle is kept above — for a sheet the app draws over the map
    /// (React Native's arrival sheet, an app's own panel): the follow camera's bottom padding is set again at once.
    public func setBottomInset(_ points: Double) {
        let v = max(0, points)
        guard v != bottomInset else { return }
        bottomInset = v
        if attached { enqueue(.inset) }
    }

    /// Waits until the map calls asked for so far are made (tests).
    public func drawn() async {
        while working || !queue.isEmpty { await Task.yield() }
    }

    private func enqueue(_ w: Work) {
        if case .progress = w { queue.removeAll { if case .progress = $0 { return true }; return false } }
        if case .pins = w { queue.removeAll { if case .pins = $0 { return true }; return false } }
        if case .inset = w { queue.removeAll { if case .inset = $0 { return true }; return false } }
        if case .alternatives = w { queue.removeAll { if case .alternatives = $0 { return true }; return false } }
        if case .follow = w { queue.removeAll { if case .follow = $0 { return true }; return false } }
        if case .traffic = w { queue.removeAll { if case .traffic = $0 { return true }; return false } }
        queue.append(w)
        guard !working else { return }
        working = true
        Task { [weak self] in
            while let self, !self.queue.isEmpty {
                let next = self.queue.removeFirst()
                do {
                    switch next {
                    case .redraw: try await self.redraw()
                    case .progress(let p): try await self.onProgress(p)
                    case .pins: try await self.drawPins()
                    case .alternatives: try await self.drawAlternatives()
                    case .clear: await self.clear()
                    case .traffic: try await self.drawTraffic()
                    case .inset:
                        // While the map does not follow (N53) the room waits for `recenter`, which takes it.
                        guard self.following else { break }
                        try await self.surface.startFollowing(zoom: self.close == true ? self.turnZoom : self.cruiseZoom, pitch: self.pitch,
                                                              bottomInset: self.bottomInset)
                    case .follow:
                        try await self.surface.follow(zoom: self.close == true ? self.turnZoom : self.cruiseZoom, pitch: self.pitch,
                                                      bottomInset: self.bottomInset)
                    }
                } catch {
                    self.lastError = error
                }
            }
            self?.working = false
        }
    }

    private func redraw() async throws {
        guard let r = nav.route, !r.legs.isEmpty else { return }
        let leg = max(0, min(nav.progress?.leg ?? 0, r.legs.count - 1))
        // The same route again (live traffic turned on: its traffic back): only the traffic may differ.
        if r == drawnRoute && leg == drawnLeg { try await drawTraffic(); return }
        let fresh = r != drawnRoute || drawnLeg < 0
        drawnRoute = r
        drawnLeg = leg
        arrowFor = nil
        let plan = SNavMapPlan(route: r, leg: leg, stopsLeft: nav.stopsLeft)
        if fresh {
            for id in Self.layers where id != Self.alternativesLayer { await surface.removeLayer(id) }
            drawnTraffic = [:]
            try await surface.addLines(Self.laterLayer, plan.later, color: "#93c5fd", width: 5, opacity: 0.9, zIndex: 1)
            try await surface.addLines(Self.legCasing, plan.current, color: "#1e3a8a", width: 11, opacity: 0.95, zIndex: 2)
            try await surface.addLines(Self.legLayer, plan.current, color: "#2563eb", width: 7, opacity: 1, zIndex: 3)
            if nav.options.continuous {
                drawnPins = nil
                try await drawPins()
            } else {
                try await surface.addPoints(Self.stopsLayer, plan.stops, radius: 8, zIndex: 4)
            }
        } else {
            try await surface.setData(Self.laterLayer, plan.later)
            try await surface.setData(Self.legCasing, plan.current)
            try await surface.setData(Self.legLayer, plan.current)
            if nav.options.continuous { try await drawPins() } else { try await surface.setData(Self.stopsLayer, plan.stops) }
        }
        try await surface.setLineProgressFollowingLocation(Self.legLayer)
        try await drawTraffic()
    }

    /// Live traffic (N62) on the route from the current leg on: the congestion's coloured stretches over the route
    /// line and the events' icons, drawn again only when they changed; none while `trafficOnRoute` is off.
    private func drawTraffic() async throws {
        var want: [String: JSONValue] = [:]
        if nav.trafficOnRoute, let r = nav.route, !r.legs.isEmpty {
            let leg = max(0, min(nav.progress?.leg ?? 0, r.legs.count - 1))
            for (level, lines) in SNavMapPlan.congestion(r, from: leg) { want[Self.trafficLayer(level)] = lines }
            let events = SNavMapPlan.trafficEvents(r, from: leg)
            if events["features"]?.arrayValue?.isEmpty == false { want[Self.trafficEventsLayer] = events }
        }
        if !nav.trafficOnRoute { dismissTraffic() }
        if want == drawnTraffic { return }
        for id in drawnTraffic.keys where want[id] == nil { await surface.removeLayer(id) }
        for level in NavCongestion.allCases {
            let id = Self.trafficLayer(level)
            guard let data = want[id], data != drawnTraffic[id] else { continue }
            if drawnTraffic[id] != nil {
                try await surface.setData(id, data)
            } else {
                try await surface.addLines(id, data, color: level.color, width: 7, opacity: 1, zIndex: 3)
            }
        }
        if let events = want[Self.trafficEventsLayer], events != drawnTraffic[Self.trafficEventsLayer] {
            try await surface.setTrafficEvents(Self.trafficEventsLayer, events, zIndex: 5) { [weak self] id in
                Task { @MainActor in self?.selectTraffic(id) }
            }
        }
        drawnTraffic = want
        // A card whose event left the route closes.
        if let s = selectedTraffic, !(nav.route?.legs.contains { $0.trafficEvents.contains(s) } ?? false) { dismissTraffic() }
    }

    /// The alternatives while they can be chosen (N35); a tap drives one.
    private func drawAlternatives() async throws {
        let alts = nav.alternatives
        if alts == drawnAlternatives { return }
        drawnAlternatives = alts
        let nav = self.nav
        try await surface.setAlternatives(Self.alternativesLayer, SNavMapPlan.alternatives(alts, texts: texts), zIndex: 0) { i in
            Task { @MainActor in nav.chooseAlternative(i) }
        }
    }

    /// Free drive or the end: no route on the map, the vehicle still followed.
    private func clear() async {
        guard drawnRoute != nil || !drawnAlternatives.isEmpty || drawnPins != nil else { return }
        for id in Self.layers { await surface.removeLayer(id) }
        drawnRoute = nil
        drawnLeg = -1
        drawnPins = nil
        drawnAlternatives = []
        drawnTraffic = [:]
        dismissTraffic()
        arrowFor = nil
    }

    /// Every stop of the run as a numbered pin (N28), drawn again only when a pin changed.
    private func drawPins() async throws {
        guard nav.route != nil else { return }
        let pins = SNavMapPlan.stopMarkers(runStops: nav.runStops, statuses: nav.stopStatuses, target: nav.stopsLeft.first?.id)
        if pins == drawnPins { return }
        drawnPins = pins
        try await surface.setStopMarkers(Self.stopPinsLayer, pins, zIndex: 4)
    }

    private func onProgress(_ p: NavProgress) async throws {
        if p.leg != drawnLeg { try await redraw() }
        if p.calm != calmApplied {
            calmApplied = p.calm
            await applyCalm(p.calm)
        }
        let s = p.snapped
        let push = Self.pushesPlace(calm: p.calm, calmBefore: calmSeen)
        calmSeen = p.calm ? calmSeen + 1 : 0
        if push {
            try await surface.pushLocation(lat: s.point.lat, lng: s.point.lng, course: s.bearing, timeMs: Int64(Date().timeIntervalSince1970 * 1000))
        }
        guard let r = nav.route else { return }
        let next = SNavMapPlan.nextManeuver(r, p)
        if let a = SNavMapPlan.arrow(r, p) {
            if arrowFor != p.maneuver + 1 {
                arrowFor = p.maneuver + 1
                try await surface.setLineArrow(Self.legLayer, from: a.from, to: a.to)
            }
        } else if arrowFor != nil {
            arrowFor = nil
            try await surface.setLineArrow(Self.legLayer, from: nil, to: nil)
        }
        let isClose = next != nil && p.toNextManeuverM <= turnZoomWithinM
        if isClose != close {
            close = isClose
            await surface.setTrackingZoom(isClose ? turnZoom : cruiseZoom, seconds: 0.8)
        }
    }
}
