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
/// - the opening view (N65): at `attach` the camera is put at once at the vehicle (`openingCamera`), so the map's
///   whole-world default is never seen;
/// - the overview (N67): `overview()` shows the whole route left north up and flat, until `recenter()`;
/// - live traffic (N62, while `NavController.trafficOnRoute`): the stretches of the route ahead coloured by congestion
///   over the route line, an icon per traffic event; a tap on one selects it (`selectedTraffic`) for the view's card.
///
/// Map calls are made one after another; while one is drawing, only the newest progress waits.
@MainActor
public final class SNavMapBinding {
    public let surface: SNavMapSurface
    public let nav: NavController

    /// The tracking camera on the way, and the zoom before a turn (`turnZoomWithinM` metres or closer).
    public var cruiseZoom = SNavMapBinding.defaultCruiseZoom
    public var turnZoom = 18.0
    public var turnZoomWithinM = 200.0
    public var pitch = SNavMapBinding.defaultPitch
    /// The defaults of `cruiseZoom` and `pitch` (the guidance view's opening camera before its binding is made, N65).
    public nonisolated static let defaultCruiseZoom = 16.5
    public nonisolated static let defaultPitch = 45.0
    /// Room at the bottom for the app's card (points): the position sits in the middle of what is left. Set before
    /// `attach`; afterwards `setBottomInset`.
    public var bottomInset = 0.0
    /// Room at the top (points) the overview keeps free for the banner and what stacks under it (N67). Set any time
    /// (`setTopInset` refits an overview showing).
    public var topInset = 0.0
    /// Whether `attach` puts the camera at the vehicle first (N65, default true); false for an app that opens the map
    /// at a camera of its own.
    public var opensAtVehicle = true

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
    /// The stretches the vehicle may not take (DESIGN N88), orange over the route line and its congestion colours.
    public static let restrictedLayer = "snav-restricted"
    public static let restrictedColor = "#F28C28"
    static let layers = [legLayer, legCasing, laterLayer, stopsLayer, stopPinsLayer, alternativesLayer] + trafficLayers + [restrictedLayer]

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
    /// What the restricted layer shows now (N88), nil when none.
    private var drawnRestricted: JSONValue?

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

    private enum Work { case redraw, progress(NavProgress), pins, inset, alternatives, clear, follow, traffic, overview, junctionEnd }

    // MARK: the opening view (N65)

    /// The guidance map's first camera (N65): centre the last fix if any, else the route's first shape point; `zoom`;
    /// `pitch`; bearing the fix's course when known, else the direction the route leaves its start (the first shape
    /// point at least `leavingM` from the first), else 0. The centre is moved back along the bearing so the vehicle sits
    /// in the middle of the room above `bottomInset` (points), as the follow camera's padding puts it. Nil with neither
    /// fix nor route.
    public nonisolated static func openingCamera(fix: NavFix?, route: NavRoute?, zoom: Double, pitch: Double, bottomInset: Double = 0) -> SNavCamera? {
        let shape = route?.legs.first?.shape ?? []
        guard let at = fix?.at ?? shape.first else { return nil }
        var bearing = 0.0
        if let c = fix?.course, c.isFinite, c >= 0 {
            bearing = c.truncatingRemainder(dividingBy: 360)
        } else if let b = leavingBearing(shape) {
            bearing = b
        }
        var center = at
        if bottomInset > 0 {
            // Metres per point at this zoom (512-point tiles), longer along the ground under the pitch.
            let mpp = 40_075_016.686 * cos(at.lat * .pi / 180) / (512 * pow(2, zoom))
            let tilt = cos(min(max(pitch, 0), 80) * .pi / 180)
            center = offset(at, metres: bottomInset / 2 * mpp / tilt, bearing: bearing + 180)
        }
        return SNavCamera(center: center, zoom: zoom, bearing: bearing, pitch: pitch)
    }

    /// The distance (metres) the leaving direction is read over (N65).
    public nonisolated static let leavingM = 3.0

    /// The direction (degrees from north) `shape` leaves its first point: towards the first point at least `leavingM`
    /// from it; nil when there is none.
    public nonisolated static func leavingBearing(_ shape: [LngLat]) -> Double? {
        guard let a = shape.first, let b = shape.dropFirst().first(where: { metres(a, $0) >= leavingM }) else { return nil }
        let p1 = a.lat * .pi / 180, p2 = b.lat * .pi / 180, dl = (b.lng - a.lng) * .pi / 180
        let y = sin(dl) * cos(p2), x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        let d = atan2(y, x) * 180 / .pi
        return (d + 360).truncatingRemainder(dividingBy: 360)
    }

    nonisolated static func metres(_ a: LngLat, _ b: LngLat) -> Double {
        let r = 6_371_008.8, p1 = a.lat * .pi / 180, p2 = b.lat * .pi / 180
        let dp = p2 - p1, dl = (b.lng - a.lng) * .pi / 180
        let h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }

    nonisolated static func offset(_ a: LngLat, metres d: Double, bearing: Double) -> LngLat {
        let r = 6_371_008.8, t = bearing * .pi / 180, p1 = a.lat * .pi / 180, l1 = a.lng * .pi / 180, k = d / r
        let p2 = asin(sin(p1) * cos(k) + cos(p1) * sin(k) * cos(t))
        let l2 = l1 + atan2(sin(t) * sin(k) * cos(p1), cos(k) - sin(p1) * sin(p2))
        return LngLat(lng: l2 * 180 / .pi, lat: p2 * 180 / .pi)
    }

    /// The opening camera of this binding now (N65): the controller's last fix and route, `cruiseZoom`, `pitch`,
    /// `bottomInset`.
    public var openingCamera: SNavCamera? {
        Self.openingCamera(fix: nav.lastFix, route: nav.route, zoom: cruiseZoom, pitch: pitch, bottomInset: bottomInset)
    }

    // MARK: the overview (N67)

    /// The overview's ease (seconds) and the closest it zooms for a short route left.
    public nonisolated static let overviewSeconds = 0.6
    public nonisolated static let overviewMaxZoom = 17.0

    /// The route left as the overview shows it (N67): the vehicle (`at`, when known), every shape point still ahead on
    /// the current leg (after the snapped segment `seg`; nil the whole leg), and every point of the legs after it.
    public nonisolated static func routeLeft(_ route: NavRoute, leg: Int, seg: Int?, at: LngLat?) -> [LngLat] {
        guard !route.legs.isEmpty else { return [] }
        let l = max(0, min(leg, route.legs.count - 1))
        let shape = route.legs[l].shape
        var pts: [LngLat] = []
        if let at { pts.append(at) }
        let from = seg.map { min(max(0, $0 + 1), shape.count) } ?? 0
        pts += shape[from...]
        for later in route.legs.dropFirst(l + 1) { pts += later.shape }
        return pts
    }

    /// Whether the map shows the overview now (N67): from `overview()` until it follows again (`recenter()`, the
    /// tracking set back to `followCourse`) or `detach`.
    public private(set) var overviewing = false
    private let overviewSubject = PassthroughSubject<Bool, Never>()
    /// Every change of `overviewing` (N67).
    public var onOverviewChange: AnyPublisher<Bool, Never> { overviewSubject.eraseToAnyPublisher() }

    /// Shows the whole route left (N67): from the vehicle through the rest of the current leg and the legs after it,
    /// fitted between `topInset` and `bottomInset`, north up and flat, easing in 0.6 s; the map stops following (no
    /// return by itself while it shows: `recenter()` ends it). Called again, it fits again. Nothing before `attach` or
    /// without a route (free drive).
    public func overview() {
        guard attached, let r = nav.route, !r.legs.isEmpty, nav.state != .freeDrive else { return }
        setOverviewing(true)
        setFollowing(false)
        enqueue(.overview)
    }

    private func setOverviewing(_ on: Bool) {
        guard on != overviewing else { return }
        overviewing = on
        overviewSubject.send(on)
    }

    /// Changes the room at the top (points) the overview keeps free; an overview showing is fitted again.
    public func setTopInset(_ points: Double) {
        let v = max(0, points)
        guard v != topInset else { return }
        topInset = v
        if attached && overviewing { enqueue(.overview) }
    }

    private func fitOverview() async throws {
        guard overviewing, let r = nav.route, !r.legs.isEmpty else { return }
        let p = nav.progress
        let leg = max(0, min(p?.leg ?? 0, r.legs.count - 1))
        let snapped = p.flatMap { $0.leg == leg ? $0.snapped : nil }
        let at = snapped?.point ?? nav.lastFix?.at ?? r.legs[leg].shape.first
        let pts = Self.routeLeft(r, leg: leg, seg: snapped?.seg, at: at)
        let pad = 40.0
        try await surface.showOverview(pts, padding: SNavInsets(top: topInset + pad, bottom: bottomInset + pad, left: pad, right: pad),
                                       seconds: Self.overviewSeconds)
    }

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
        setOverviewing(false)
        setFollowing(true)
        enqueue(.follow)
    }

    private func setFollowing(_ now: Bool) {
        // Following again ends the overview (N67); while it shows, no return by itself.
        if now { setOverviewing(false) }
        // The driver moved the map, or the overview: no junction view (N81); `recenter` sets the camera again.
        if !now { endHouses(restore: false) }
        if !now && junctionZoom != nil { endJunction(restore: false) }
        if now || overviewing { disarmRecenter() } else { armRecenter() }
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
            guard let self, self.attached, !self.following, !self.overviewing else { return }
            self.armRecenter()
        })
    }

    public init(surface: SNavMapSurface, nav: NavController) {
        self.surface = surface
        self.nav = nav
    }

    // MARK: junction view (N81)

    /// The junction view (DESIGN N81; default true): while the camera follows the vehicle and the core marks the next
    /// maneuver as a junction (`NavProgress.junction`), the tracking camera zooms so that the maneuver's point and the
    /// next 200 m of the route are in view, pitched `junctionPitch`; back to the camera of before when it ends. False:
    /// exactly 0.2.22's camera.
    public var junctionView = true {
        didSet { if !junctionView && junctionZoom != nil { endJunction(restore: following) } }
    }
    /// The junction view's pitch (degrees; the guidance map is in 3D).
    public var junctionPitch = 50.0
    /// The height of the map view (points), for the junction view's fit; 0 unknown (a phone's is assumed).
    public var viewHeight = 0.0

    /// The destination's building (DESIGN N102; default true, false on CarPlay): within 400 m of the stop the map's 3D
    /// buildings come on by themselves and the stop's building is highlighted; at the next stop or the end the map is as
    /// it was. Buildings the person had on stay on.
    public var destinationBuildings = true { didSet { if !destinationBuildings { buildings.end() } } }
    /// Whether the 3D buildings on the map now were turned on by sNav (N102), not by the person.
    public var destinationBuildingsShowing: Bool { buildings.showing }
    private lazy var buildings = SNavDestinationBuildings(surface)

    /// Loaded street labels on the final approach. Supported on the iOS map, including CarPlay.
    public var houseNumbers = false { didSet { if !houseNumbers { endHouses() } } }
    public var houseNumberFor: ((NavStop) -> String?)?
    private var houseZoom: Double?
    private var houseTarget: (String, LngLat, String?)?

    private func endHouses(restore: Bool = true) {
        guard houseZoom != nil else { return }
        houseZoom = nil
        houseTarget = nil
        #if os(iOS)
        (surface as? SNavSMapSurface)?.clearHouses()
        #endif
        if restore && attached && following && !overviewing { enqueue(.junctionEnd) }
    }
    /// Whether the junction view shows now (N81).
    public private(set) var junctionShowing = false
    private let junctionSubject = PassthroughSubject<Bool, Never>()
    /// Every change of `junctionShowing` (N81): the guidance view shows its junction card while it is true (N82).
    public var onJunctionChange: AnyPublisher<Bool, Never> { junctionSubject.eraseToAnyPublisher() }
    private var junctionZoom: Double?

    private func setJunctionShowing(_ on: Bool) {
        guard on != junctionShowing else { return }
        junctionShowing = on
        junctionSubject.send(on)
    }

    /// The junction view ends: the tracking camera back to the zoom and pitch of before (`restore`: while following).
    private func endJunction(restore: Bool) {
        junctionZoom = nil
        setJunctionShowing(false)
        if restore && attached { enqueue(.junctionEnd) }
    }

    /// Starts drawing; call once the map is ready.
    public func attach() async throws {
        if opensAtVehicle, let c = openingCamera { await surface.jumpTo(c) }
        try await surface.startFollowing(zoom: cruiseZoom, pitch: pitch, bottomInset: bottomInset)
        attached = true
        following = true
        await watchTracking()
        nav.onRoute.sink { [weak self] _ in
            guard let self else { return }
            self.endHouses()
            self.enqueue(.redraw)
            // A new route (a reroute) while in overview: fitted again (N67).
            if self.overviewing { self.enqueue(.overview) }
        }.store(in: &bag)
        nav.onArrive.sink { [weak self] _ in self?.endHouses(); self?.enqueue(.redraw) }.store(in: &bag)
        nav.onProgress.sink { [weak self] p in self?.enqueue(.progress(p)) }.store(in: &bag)
        nav.onAlternatives.sink { [weak self] _ in self?.enqueue(.alternatives) }.store(in: &bag)
        nav.onState.sink { [weak self] s in
            if s != .guiding { self?.endHouses() }
            if s == .freeDrive || s == .idle { self?.buildings.end() }
            guard s == .freeDrive, let self else { return }
            self.enqueue(.clear)
            // No route to show: back to following.
            if self.overviewing { self.recenter() }
        }.store(in: &bag)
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
        endHouses(restore: false)
        buildings.end()
        bag.removeAll()
        queue.removeAll()
        disarmRecenter()
        await surface.watchTracking(nil, onMove: nil)
        setOverviewing(false)
        setFollowing(true)
        junctionZoom = nil
        setJunctionShowing(false)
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
        if attached && overviewing { enqueue(.overview) }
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
        if case .overview = w { queue.removeAll { if case .overview = $0 { return true }; return false } }
        if case .junctionEnd = w { queue.removeAll { if case .junctionEnd = $0 { return true }; return false } }
        // Following again: an overview still waiting is not shown.
        if case .follow = w { queue.removeAll { if case .overview = $0 { return true }; return false } }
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
                    case .overview: try await self.fitOverview()
                    case .inset:
                        // While the map does not follow (N53) the room waits for `recenter`, which takes it.
                        guard self.following else { break }
                        try await self.surface.startFollowing(zoom: self.houseZoom ?? self.junctionZoom ?? (self.close == true ? self.turnZoom : self.cruiseZoom),
                                                              pitch: self.houseZoom != nil ? 0 : (self.junctionZoom != nil ? self.junctionPitch : self.pitch),
                                                              bottomInset: self.bottomInset)
                    case .junctionEnd:
                        guard self.following, self.junctionZoom == nil, self.houseZoom == nil else { break }
                        await self.surface.setTrackingCamera(zoom: self.close == true ? self.turnZoom : self.cruiseZoom, pitch: self.pitch,
                                                             seconds: 0.8)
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
            drawnRestricted = nil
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
        try await drawRestricted()
    }

    /// The stretches of the route the vehicle may not take (DESIGN N88) from the current leg on, orange over the
    /// congestion colours; drawn again only when they changed.
    private func drawRestricted() async throws {
        var want: JSONValue?
        if let r = nav.route, !r.legs.isEmpty {
            let leg = max(0, min(nav.progress?.leg ?? 0, r.legs.count - 1))
            let lines = SNavMapPlan.restricted(r, from: leg)
            if lines["features"]?.arrayValue?.isEmpty == false { want = lines }
        }
        if want == drawnRestricted { return }
        if let want {
            if drawnRestricted != nil {
                try await surface.setData(Self.restrictedLayer, want)
            } else {
                try await surface.addLines(Self.restrictedLayer, want, color: Self.restrictedColor, width: 7, opacity: 1, zIndex: 4)
            }
        } else {
            await surface.removeLayer(Self.restrictedLayer)
        }
        drawnRestricted = want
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
        drawnRestricted = nil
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
        // A stop reached is off the stops left before the progress turns to the next leg: the distance is then the old leg's.
        if destinationBuildings, attached, r.legs.count - p.leg == nav.stopsLeft.count {
            buildings.update(nav.stopsLeft.first, leftM: p.legLeftM, estimated: p.estimated)
        }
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
        // The junction view (N81): only while following, not in the overview.
        if junctionView, following, !overviewing,
           let z = SNavMapPlan.junctionZoom(r, p, viewHeight: viewHeight, topInset: topInset, bottomInset: bottomInset,
                                            pitch: junctionPitch, maxZoom: turnZoom) {
            close = isClose
            endHouses(restore: false)
            setJunctionShowing(true)
            if junctionZoom.map({ abs($0 - z) >= 0.25 }) ?? true {
                junctionZoom = z
                await surface.setTrackingCamera(zoom: z, pitch: junctionPitch, seconds: 0.8)
            }
            return
        }
        if junctionZoom != nil {
            junctionZoom = nil
            setJunctionShowing(false)
            close = isClose
            await surface.setTrackingCamera(zoom: isClose ? turnZoom : cruiseZoom, pitch: pitch, seconds: 0.8)
            return
        }
        #if os(iOS)
        if houseNumbers, attached, following, !overviewing, nav.state == .guiding, next?.isDestination == true,
           p.legLeftM <= 150, !p.estimated, p.returnToRoute == nil, let map = surface as? SNavSMapSurface,
           let stop = nav.stopsLeft.first, !stop.isEnd {
            close = isClose
            let height = viewHeight > 0 ? viewHeight : Double(map.map.bounds.height)
            let room = height > 0 ? max(80, (height - bottomInset) * 0.36) : 260
            let z = SNavHouseNumbers.zoom(p.legLeftM, lat: s.point.lat, room: room)
            let target = (stop.id, stop.at, SNavHouseNumbers.number(stop, resolve: houseNumberFor))
            if houseTarget.map({ $0 != target }) ?? true {
                if houseTarget != nil { map.clearHouses() }
                houseTarget = target
                map.showHouses(stop, number: target.2)
            }
            if houseZoom != z {
                houseZoom = z
                await surface.setTrackingCamera(zoom: z, pitch: 0, seconds: 0.7)
            }
            return
        }
        if houseZoom != nil { close = isClose; endHouses(); return }
        #endif
        if isClose != close {
            close = isClose
            await surface.setTrackingZoom(isClose ? turnZoom : cruiseZoom, seconds: 0.8)
        }
    }
}
