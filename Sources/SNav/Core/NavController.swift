import Combine
import Foundation

/// The navigation of one run (DESIGN N2–N9), every rule in the Rust core (§6): this class feeds it fixes, fetches the
/// routes it asks for through `router`, and hands its events over typed — as Combine publishers, as `AsyncStream`s
/// (`events()`), and as published properties for SwiftUI. No map and no platform here; `SNavMapBinding` draws it,
/// `SNavSpeaker` speaks it, `SNavView` shows it.
@MainActor
public final class NavController: ObservableObject {
    public let router: NavRouter
    public let options: NavOptions
    private let core: SNavNative
    private var disposed = false

    @Published public private(set) var state: NavState = .idle
    /// The route held (the first and each new one): what the map draws.
    @Published public private(set) var route: NavRoute?
    @Published public private(set) var progress: NavProgress?
    /// The faster route offered and not yet taken or dismissed (N9).
    @Published public private(set) var offeredFaster: FasterRoute?
    /// Why the last route request failed (the first route, a reroute, a traffic check): the HTTP status, the server's
    /// message when it gave one (`NavRouteError.serverMessage`), whether no answer came (`NavRouteError.connection`);
    /// the router's own error for a router of the app's. Nil before any request and after a route request that was
    /// answered. Set before the state it leads to (`failed` for the first route), so a subscriber of `onState` reads
    /// it there; `start` throws an error that carries it.
    @Published public private(set) var lastRouteError: NavRouteError?
    /// The units of the run (`kilometers` or `miles`, as `start` was given).
    @Published public private(set) var units = "kilometers"
    /// Every stop of the run known so far (given to `start`, named by a route, added by `setStopsLeft`), in the order
    /// first seen; done and skipped ones stay (DESIGN N28 draws them all).
    @Published public private(set) var runStops: [NavStop] = []
    /// Every stop's state, as the core keeps it (DESIGN N25): `pending`, `approaching`, `awaiting`, `done`, `skipped`.
    @Published public private(set) var stopStatuses: [StopStatus] = []
    /// The stops awaiting the app (continuous mode, N25): reached, not yet completed or skipped. Several when stops
    /// share one place.
    @Published public private(set) var awaiting: [NavStop] = []
    /// The last approach (N24) while its stop is still `approaching`; nil once it is reached, finished or passed by.
    @Published public private(set) var approaching: StopApproach?
    /// Over the speed limit now (DESIGN N32), nil once back under it.
    @Published public private(set) var speeding: Speeding?
    /// False after a request failed until the next answer (N34): the view shows "Offline".
    @Published public private(set) var online = true
    /// The first leg's alternatives while they can be chosen (N35); empty otherwise.
    @Published public private(set) var alternatives: [AlternativeRoute] = []
    /// The roads avoided (N36), as given to `start` or `setAvoid`.
    @Published public private(set) var avoid: [NavAvoid] = []
    /// The lanes for full cars the driver may use (N100), as given to `setLanes`; kept from run to run.
    @Published public private(set) var lanes = NavLanes()
    /// A long straight stretch (N49; only with `NavOptions.power` saving): the map draws less often, and the app may
    /// slow its own work — its location updates are its own, sNav never changes them. `onCalm` on a change.
    @Published public private(set) var calm = false
    /// Speed cameras on (DESIGN N57, N58): `NavOptions.speedCameras` at first, then as `setSpeedCameras` sets it.
    @Published public private(set) var speedCameras = false
    /// Live traffic on the route (DESIGN N61): `NavOptions.trafficOnRoute` at first, then as `setTrafficOnRoute` sets it.
    /// Off, the map draws no congestion or traffic icons and no traffic line is spoken.
    @Published public private(set) var trafficOnRoute = true
    /// The lock screen's next stop (DESIGN N93; `NavOptions.lockScreen`): the last state while guiding, nil once the
    /// run ended.
    @Published public private(set) var lockScreenState: NavLockScreenState?

    /// The core's clock (N33, N34): while guiding or in free drive the controller calls `tick` once a second on the
    /// fixes' clock (the last fix's time plus the time since it came). Off: the app calls `tick` itself.
    public var autoTick = true {
        didSet { updateClock() }
    }
    /// Reads the device's motion sensors while guiding or in free drive (N42, iOS: CoreMotion `deviceMotion`) when
    /// `NavOptions.motion` is on. macOS has none.
    public var readsMotion = true {
        didSet { updateClock() }
    }
    /// False once a probe answer said `probes: false` (N43): no more batches are sent in this session.
    public private(set) var probesAccepted = true
    private var lastFixTime: Int64?
    /// The last fix's speed, metres a second, or nil when it had none (DESIGN N44: the car screen's list of stops and
    /// its Call button only while parked or slow).
    public private(set) var lastSpeed: Double?
    /// The last fix given to `update` (the guidance map opens at it, DESIGN N65), nil before the first.
    public private(set) var lastFix: NavFix?
    private var lastFixWall: TimeInterval = 0
    private var clock: Timer?
    private var motionReader: SNavMotionReader?

    private let calmSubject = PassthroughSubject<Bool, Never>()
    private let routeErrorSubject = PassthroughSubject<NavRouteError, Never>()
    // Counts the starts, so a late "takes none" answer of an earlier run never stops the reports of this one.
    private var run = 0
    private var reporting: [UUID: Task<Void, Never>] = [:]
    private var tracking: [UUID: Task<Void, Never>] = [:]
    private var language = "en-US"
    private var lockTexts: SNavTexts?
    private var liveActivity: AnyObject?
    /// The warnings logged (tests); never the track's headers.
    private(set) var warnings: [String] = []
    private var journalWriter: SNavJournalWriter?
    private var journalTimer: Task<Void, Never>?
    private var endedJournalError: Error?

    private let subject = PassthroughSubject<NavEvent, Never>()
    private var streams: [UUID: AsyncStream<NavEvent>.Continuation] = [:]
    private var inflight: [UInt64: Task<Void, Never>] = [:]
    private var starting: CheckedContinuation<Void, Error>?

    /// A controller over `router` (`SuperrouteDriverRouter`, `OpenPlatformRouter` or the app's own). Throws when the
    /// core cannot read the options.
    public init(router: NavRouter, options: NavOptions = NavOptions()) throws {
        self.router = router
        self.options = options
        // sNav Connect (N71): the reports carry `connect`, `language` and `acks` only when the router reads the answers.
        let json = try options.coreJSON(connect: router is NavConnectSink)
        guard let core = SNavNative(options: json) else {
            throw NavRouteError("sNav: the options cannot be read")
        }
        self.core = core
        self.speedCameras = options.speedCameras
        self.trafficOnRoute = options.trafficOnRoute
        if options.trackUpload.enabled, options.trackUpload.target == nil, !(navUnwrappedRouter(router) is SuperrouteDriverRouter) {
            warn("trackUpload without url uploads only on a Superroute driver route; nothing will be sent")
        }
    }

    private func warn(_ text: String) {
        warnings.append(text)
        SNavLog.logger.warning("sNav: \(text, privacy: .public)")
    }

    // MARK: events

    /// Every event of the core, in order.
    public var onEvent: AnyPublisher<NavEvent, Never> { subject.eraseToAnyPublisher() }
    public var onState: AnyPublisher<NavState, Never> { pick { if case .state(let s) = $0 { return s }; return nil } }
    public var onProgress: AnyPublisher<NavProgress, Never> { pick { if case .progress(let p) = $0 { return p }; return nil } }
    public var onAnnouncement: AnyPublisher<Announcement, Never> { pick { if case .announcement(let a) = $0 { return a }; return nil } }
    /// A stop reached (N7): what arrival means is the app's; guidance goes on to the next stop.
    public var onArrive: AnyPublisher<NavStop, Never> { pick { if case .arrive(_, let s?) = $0 { return s }; return nil } }
    public var onReroute: AnyPublisher<RerouteReason, Never> { pick { if case .reroute(let r) = $0 { return r }; return nil } }
    /// Every new route (the first and each reroute).
    public var onRoute: AnyPublisher<NavRoute, Never> { pick { if case .route(let r) = $0 { return r }; return nil } }
    public var onFasterRoute: AnyPublisher<FasterRoute, Never> { pick { if case .fasterRoute(let f) = $0 { return f }; return nil } }
    /// A stop coming near (N24): in both modes, once per stop and route version.
    public var onApproach: AnyPublisher<StopApproach, Never> {
        pick { if case .approach(let l, let s, let d) = $0 { return StopApproach(leg: l, stop: s, distanceM: d) }; return nil }
    }
    /// Continuous mode (N26): driven away from a stop still awaiting the app; it stays the target unless the app
    /// completes, skips it.
    public var onLeftUnfinished: AnyPublisher<StopLeftUnfinished, Never> {
        pick { if case .leftUnfinished(let s, let d) = $0 { return StopLeftUnfinished(stop: s, distanceM: d) }; return nil }
    }
    /// Over the speed limit (N32): once until `onSpeedingEnded`.
    public var onSpeeding: AnyPublisher<Speeding, Never> {
        pick { if case .speeding(let l, let v) = $0 { return Speeding(limitKph: l, speedKph: v) }; return nil }
    }
    public var onSpeedingEnded: AnyPublisher<Void, Never> { pick { if case .speedingEnded = $0 { return () }; return nil } }
    /// A request failed (`false`) or the first answer after (`true`) (N34).
    public var onConnection: AnyPublisher<Bool, Never> { pick { if case .connection(let o) = $0 { return o }; return nil } }
    /// Off the route with no connection (N34), once per time off the route.
    public var onReturnToRoute: AnyPublisher<ReturnToRoute, Never> { pick { if case .returnToRoute(let r) = $0 { return r }; return nil } }
    /// The first leg's alternatives (N35); empty once they can no longer be chosen.
    public var onAlternatives: AnyPublisher<[AlternativeRoute], Never> { pick { if case .alternatives(let a) = $0 { return a }; return nil } }
    /// Free-drive matches the core asked for (N41; the router answers them).
    public var onNeedMatch: AnyPublisher<NeedMatch, Never> { pick { if case .needMatch(let n) = $0 { return n }; return nil } }
    /// Speed probe batches (N43; the router sends them).
    public var onProbe: AnyPublisher<[ProbeSample], Never> { pick { if case .probe(let p) = $0 { return p }; return nil } }
    /// A progress report for Superroute (N47): its body, as the router posts it (`NavRouter.sendProgress`). Only while
    /// guiding a route of Superroute's driver endpoint.
    public var onReport: AnyPublisher<JSONValue, Never> { pick { if case .report(let b) = $0 { return b }; return nil } }
    /// sNav Connect (DESIGN N71–N75): each command of Superroute's back office as it is applied, once per id — with a
    /// router that is a `NavConnectSink` (`SuperrouteDriverRouter`). The SDK applies it itself (`restart`: the run
    /// left asked again; `say`: spoken; `interval`: faster reports; `end`: the guidance ends, state `idle`); the app
    /// may show a banner, and on `end` leave the navigation screen.
    public var onConnectCommand: AnyPublisher<NavConnectCommand, Never> { pick { if case .connect(let c) = $0 { return c }; return nil } }
    /// A speed camera within `NavOptions.cameraWarnM` (N57): once per camera, only with speed cameras on.
    public var onSpeedCameraAhead: AnyPublisher<NavCamera, Never> { pick { if case .speedCameraAhead(let c) = $0 { return c }; return nil } }
    /// The camera last shown is passed or no longer ahead (N57).
    public var onSpeedCameraPassed: AnyPublisher<NavCameraKind, Never> { pick { if case .speedCameraPassed(let k) = $0 { return k }; return nil } }
    /// A traffic event on the route within 2000 m, then 500 m (DESIGN N63): only with live traffic on.
    public var onTrafficAhead: AnyPublisher<NavTrafficAlert, Never> { pick { if case .trafficAhead(let t) = $0 { return t }; return nil } }
    /// A stretch the vehicle exceeds within 1000 m, then 300 m (DESIGN N87): once each.
    public var onRestrictionAhead: AnyPublisher<NavRestrictionAlert, Never> { pick { if case .restrictionAhead(let r) = $0 { return r }; return nil } }
    /// The route taken uses a road the vehicle may not take (DESIGN N88): the number of such stretches.
    public var onRouteRestricted: AnyPublisher<Int, Never> { pick { if case .routeRestricted(let n) = $0 { return n }; return nil } }
    /// `calm` each time it changes (N49).
    public var onCalm: AnyPublisher<Bool, Never> { calmSubject.eraseToAnyPublisher() }
    /// Every route request that failed (the first route, a reroute, a traffic check), with its cause: `lastRouteError`
    /// as it is set. Before the state it leads to (`failed` for the first route) and before `onConnection`.
    public var onRouteError: AnyPublisher<NavRouteError, Never> { routeErrorSubject.eraseToAnyPublisher() }
    /// The lock screen's next stop (DESIGN N93; only with `NavOptions.lockScreen` on): its state while guiding — at
    /// most every `everyMs` unless the stop, the maneuver or the stops left changed — and nil once the run ended.
    public var onLockScreen: AnyPublisher<NavLockScreenState?, Never> { pick { if case .lockScreen(let s) = $0 { return .some(s) }; return nil } }
    /// The route requests the core asked for (the router answers them; for logs and tests).
    public var onNeedRoute: AnyPublisher<NeedRoute, Never> { pick { if case .needRoute(let n) = $0 { return n }; return nil } }

    private func pick<T>(_ f: @escaping (NavEvent) -> T?) -> AnyPublisher<T, Never> {
        subject.compactMap(f).eraseToAnyPublisher()
    }

    /// The events from now on as an async sequence; it ends with `dispose()`.
    public func events() -> AsyncStream<NavEvent> {
        let id = UUID()
        return AsyncStream { c in
            if disposed { c.finish(); return }
            streams[id] = c
            c.onTermination = { [weak self] _ in Task { @MainActor in self?.streams[id] = nil } }
        }
    }

    // MARK: calls

    /// The stops not yet reached, in order (the core's).
    public var stopsLeft: [NavStop] {
        guard !disposed else { return [] }
        return (try? JSONDecoder().decode([NavStop].self, from: core.stopsLeft())) ?? []
    }

    /// Loads the whole run from `from` (DESIGN N2); without `stops`, the run as Superroute's route set it. Returns
    /// once the first route is taken; throws `NavRouteError` when it could not be loaded: its message is the failed
    /// request's (the server's when it gave one), else "the route could not be loaded"; its `status`, `serverMessage`
    /// and `connection` are those of the request that failed (`lastRouteError`, also its `cause`).
    ///
    /// `alternatives` (0–2, DESIGN N35): the first leg's alternatives to offer (`onAlternatives`, `chooseAlternative`);
    /// `avoid` (N36): roads to avoid, changed later with `setAvoid`. `vehicle` (DESIGN N84): the vehicle the Open
    /// Platform routes for (`open_body.vehicle`, its costing the request's); Superroute's driver route needs none.
    public func start(from: LngLat, stops: [NavStop] = [], heading: Double? = nil, costing: String = "auto",
                      language: String = "en-US", units: String = "kilometers", extra: [String: JSONValue] = [:],
                      alternatives: Int = 0, avoid: [NavAvoid] = [], vehicle: NavVehicle? = nil) async throws {
        guard !disposed else { throw NavRouteError("sNav: the controller was disposed") }
        let params = StartParams(from: from, heading: heading, stops: stops, costing: costing, language: language, units: units, extra: extra,
                                 alternatives: max(0, min(2, alternatives)), avoid: avoid.map(\.rawValue), vehicle: vehicle,
                                 lanes: lanes.isEmpty ? nil : lanes)
        let body = try JSONEncoder().encode(params)
        self.units = units
        self.avoid = avoid
        if language != self.language { lockTexts = nil }
        self.language = language
        probesAccepted = true
        run += 1
        runStops = []
        remember(stops)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            starting?.resume(throwing: NavRouteError("sNav: a new start replaced this one"))
            starting = c
            handle(core.start(body))
        }
    }

    /// A fix from the device or a replay. Returns the progress, or nil while there is nothing to guide.
    @discardableResult
    public func update(_ fix: NavFix) -> NavProgress? {
        guard !disposed else { return nil }
        lastFixTime = fix.time
        lastFix = fix
        lastSpeed = fix.speed.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        lastFixWall = ProcessInfo.processInfo.systemUptime
        return handle(core.update(lng: fix.at.lng, lat: fix.at.lat, speed: fix.speed, course: fix.course, accuracy: fix.accuracy, time: fix.time))
    }

    /// Free drive (DESIGN N41): no destination; the road ahead is matched from the fixes (the router's `fetchMatch`) and
    /// followed with its name and speed limit. `start` ends it.
    public func startFreeDrive(costing: String = "auto", language: String = "en-US", units: String = "kilometers",
                               extra: [String: JSONValue] = [:]) {
        guard !disposed, let body = try? JSONEncoder().encode(FreeDriveParams(costing: costing, language: language, units: units, extra: extra)) else { return }
        self.units = units
        if language != self.language { lockTexts = nil }
        self.language = language
        probesAccepted = true
        finishStart(NavRouteError("sNav: free drive replaced the start"))
        route = nil
        alternatives = []
        handle(core.startFreeDrive(body))
    }

    /// The clock (N33, N34), on the fixes' clock (ms). Called once a second by the controller itself while `autoTick`
    /// is on.
    public func tick(_ timeMs: Int64) {
        guard !disposed else { return }
        handle(core.tick(timeMs))
    }

    /// A progress report now (DESIGN N76) — at the next tick — instead of at the end of the minute, so a command of
    /// Superroute's back office (sNav Connect, N71) arrives with its answer at once. Call it when the app receives a
    /// push about the route being guided: Superroute's route pushes (`route_updated` …) carry `"nav_report_now": "1"`
    /// in their data. One report in flight is enough (the core never posts two at once); nothing when the run gives no
    /// reports (not Superroute's route, turned off) or no run is going.
    public func reportNow() {
        guard !disposed else { return }
        handle(core.reportNow())
    }

    /// One motion sample (N42). Called by the controller itself on iOS while `readsMotion` is on.
    public func motion(_ sample: MotionSample) {
        guard !disposed else { return }
        _ = core.motion(sample.timeMs, yawRateDps: sample.yawRateDps, accelX: sample.accelX, accelY: sample.accelY)
    }

    /// Drives alternative `index` (an `AlternativeRoute.index`) instead of the first leg (N35), while it can be chosen.
    public func chooseAlternative(_ index: Int) {
        guard !disposed, index >= 0 else { return }
        handle(core.chooseAlternative(UInt32(index)))
    }

    /// The roads to avoid from now on (N36): while guiding, a new route.
    public func setAvoid(_ avoid: [NavAvoid]) {
        guard !disposed, let body = try? JSONEncoder().encode(avoid.map(\.rawValue)) else { return }
        self.avoid = avoid
        handle(core.setAvoid(body))
    }

    /// The lanes for full cars the driver may use from now on (N100): before `start` they go with it; while guiding, a
    /// new route (nothing when unchanged).
    public func setLanes(_ lanes: NavLanes) {
        guard !disposed, let body = try? JSONEncoder().encode(lanes) else { return }
        self.lanes = lanes
        handle(core.setLanes(body))
    }

    /// Speed cameras on or off (DESIGN N57, N58), also while guiding: on, the progress carries `camera` /
    /// `averageZone` and `onSpeedCameraAhead` / `onSpeedCameraPassed` come; off (the default), nothing about cameras.
    public func setSpeedCameras(_ on: Bool) {
        guard !disposed, on != speedCameras else { return }
        speedCameras = on
        handle(core.setSpeedCameras(on))
    }

    /// Live traffic on the route on or off (DESIGN N61), also while guiding: on (the default), a new route is asked for
    /// with live traffic (its congestion and events then come with the route); off, the route held loses its traffic
    /// at once (`trafficOnRoute` false: the map takes its colours and icons away) and no request is made.
    public func setTrafficOnRoute(_ on: Bool) {
        guard !disposed, on != trafficOnRoute else { return }
        trafficOnRoute = on
        handle(core.setTrafficOnRoute(on))
        if !on {
            // The core clears its own copy and says nothing: the route and progress held here lose theirs too.
            if var r = route {
                for i in r.legs.indices { r.legs[i].congestion = []; r.legs[i].trafficEvents = [] }
                route = r
            }
            if var p = progress, p.trafficAhead != nil {
                p.trafficAhead = nil
                progress = p
            }
        }
    }

    /// The fixes' clock now: the last fix's time plus the time since it came; nil before the first fix.
    public var clockNow: Int64? {
        guard let t = lastFixTime else { return nil }
        return t + Int64((ProcessInfo.processInfo.systemUptime - lastFixWall) * 1000)
    }

    /// Takes the faster route last offered (N9).
    public func acceptFaster() {
        guard !disposed else { return }
        offeredFaster = nil
        handle(core.acceptFaster())
    }

    /// Keeps the route held; the offer is forgotten.
    public func dismissFaster() { offeredFaster = nil }

    /// Changes the stops left (N8): a new route from where the driver is.
    public func setStopsLeft(_ stops: [NavStop]) {
        guard !disposed, let body = try? JSONEncoder().encode(stops) else { return }
        remember(stops)
        handleStops(core.setStops(body))
    }

    /// Skips stop `id` (N8: a new route without it). In continuous mode a stop awaiting the app is finished as
    /// `completeStop` finishes it, with the state `skipped` (N25).
    public func skipStop(_ id: String) {
        guard !disposed else { return }
        if options.continuous {
            handleStops(core.skipStop(id))
        } else {
            setStopsLeft(stopsLeft.filter { $0.id != id })
        }
    }

    /// The app's action at stop `id` is done (continuous mode, N25). Once every stop of its place is done or skipped
    /// the next stop is the target and guidance goes on; after the last, `arrived`. A stop not reached yet is marked
    /// done and dropped (a new route).
    public func completeStop(_ id: String) {
        guard !disposed else { return }
        handleStops(core.completeStop(id))
    }

    /// `completeStop` for several stops at once (the stops of one place).
    public func completeStops(_ ids: [String]) {
        guard !disposed, let body = try? JSONEncoder().encode(ids) else { return }
        handleStops(core.completeStops(body))
    }

    /// Stop `id`, done or skipped, is the target again (N25): awaiting the app at once when the vehicle is within
    /// `leftM` of it in continuous mode, else pending with a new route to it.
    public func reopenStop(_ id: String) {
        guard !disposed else { return }
        handleStops(core.reopenStop(id))
    }

    /// Every stop of the run with its state, from the core now: the stops no longer held first, then those held, in
    /// order.
    public func stopStates() -> [StopStatus] {
        guard !disposed else { return [] }
        return (try? JSONDecoder().decode([StopStatus].self, from: core.stopStates())) ?? []
    }

    /// The state of stop `id`, nil for a stop the run does not have.
    public func state(ofStop id: String) -> StopState? { stopStatuses.first { $0.id == id }?.state }

    /// Ends guidance; a request in flight is forgotten.
    public func stop() {
        guard !disposed else { return }
        handle(core.stop())
    }

    /// Waits until no route request is in flight and no progress report is being posted (replays and tests).
    public func settle() async {
        while let t = inflight.values.first ?? reporting.values.first ?? tracking.values.first { await t.value }
    }

    /// The label of the lock screen's stop: `NavLockScreen.stopLabel`'s, else "Stop 4" / the run's end in the run's
    /// language.
    public func lockScreenLabel(_ state: NavLockScreenState) -> String {
        if let f = options.lockScreen.stopLabel, let s = f(state.stopId, state) { return s }
        let texts = lockTexts ?? SNavTexts(language: language)
        lockTexts = texts
        return state.defaultLabel(texts)
    }

    // MARK: the journal (DESIGN N45)

    /// The file of the journal being written, nil when none is.
    public private(set) var journalFile: URL?

    /// The last error writing the journal's file, nil when every write went through. Never thrown into the guidance.
    public var journalError: Error? { journalWriter?.error ?? endedJournalError }

    /// Starts a journal (DESIGN N45): every input of the run from now on — the start, fixes, ticks, motion samples,
    /// route answers, the app's calls — as JSON lines appended to `file` every `every` seconds (5) and at
    /// `stopJournal`, after a header line with the core's version and options. Call it before `start` for a journal
    /// that replays the whole run (docs/FIELD-TESTS.md). The file is the app's: sNav sends it nowhere. A journal holds
    /// the drive (places, times, the route): the driver's personal data. A journal already being written is stopped
    /// first; a second journal on the same file adds a recording. The lines are written off the main thread, in
    /// order; a write that fails is kept in `journalError`. Nothing on a disposed controller.
    public func startJournal(_ file: URL, every: TimeInterval = 5) {
        stopJournal()
        guard !disposed else { return }
        endedJournalError = nil
        journalFile = file
        journalWriter = SNavJournalWriter(file)
        core.journal(true)
        let nanos = UInt64(max(0.001, every) * 1_000_000_000)
        journalTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: nanos)
                guard let self, !Task.isCancelled else { return }
                self.writeJournal()
            }
        }
    }

    /// Stops the journal and writes what is left of it; returns when the file holds every line (a short file write
    /// on the caller's time). Also done by `dispose()`. Nothing when no journal is being written.
    public func stopJournal() {
        guard let writer = journalWriter else { return }
        journalTimer?.cancel()
        journalTimer = nil
        if !disposed { core.journal(false) }
        writeJournal()
        writer.finish()
        endedJournalError = writer.error
        journalWriter = nil
        journalFile = nil
    }

    /// Appends the lines the core kept since the last time; the writes follow each other in order.
    private func writeJournal() {
        guard let writer = journalWriter, !disposed else { return }
        let text = core.journalTake()
        if !text.isEmpty { writer.append(text) }
    }

    /// Ends guidance and releases the core; a journal being written is finished first (`stopJournal`, with the stop
    /// as its last line); the streams end.
    public func dispose() {
        guard !disposed else { return }
        handle(core.stop())
        stopJournal()
        disposed = true
        for t in reporting.values { t.cancel() }
        reporting.removeAll()
        for t in tracking.values { t.cancel() }
        tracking.removeAll()
        showLiveActivity(nil)
        calmSubject.send(completion: .finished)
        routeErrorSubject.send(completion: .finished)
        updateClock()
        for t in inflight.values { t.cancel() }
        inflight.removeAll()
        starting?.resume(throwing: NavRouteError("sNav: the controller was disposed"))
        starting = nil
        for c in streams.values { c.finish() }
        streams.removeAll()
        subject.send(completion: .finished)
    }

    // MARK: the core's events

    /// The events of a call that changed the stops: their states read first, so the events go out with them.
    private func handleStops(_ data: Data) {
        refreshStops()
        handle(data)
    }

    /// The core's events, in order; the progress among them returned.
    @discardableResult
    private func handle(_ data: Data) -> NavProgress? {
        let events: [NavEvent]
        do { events = try NavEvent.decodeAll(data) } catch {
            assertionFailure("sNav: the core's events cannot be read: \(error)")
            return nil
        }
        var got: NavProgress?
        var stopsMoved = false
        for e in events {
            switch e {
            case .state(let s):
                state = s
                if s != .guiding { setCalm(false) }
                if s != .guiding && s != .rerouting { if !alternatives.isEmpty { alternatives = [] } }
                if s == .idle || s == .arrived || s == .failed { speeding = nil; online = true }
                updateClock()
                if s == .failed {
                    let why = lastRouteError
                    finishStart(NavRouteError(why?.message ?? "the route could not be loaded", status: why?.status, serverMessage: why?.serverMessage,
                                              connection: why?.connection ?? false, cause: why))
                }
                if s == .idle { finishStart(NavRouteError("sNav: stopped")) ; offeredFaster = nil }
                stopsMoved = true
            case .route(let r):
                route = r
                lastRouteError = nil
                offeredFaster = nil
                remember(r.stops)
                stopsMoved = true
            case .progress(let p):
                if p.stopStates != progress?.stopStates { stopsMoved = true }
                progress = p
                got = p
                setCalm(p.calm)
            case .approach(let l, let s, let d):
                approaching = StopApproach(leg: l, stop: s, distanceM: d)
                stopsMoved = true
            case .fasterRoute(let f):
                offeredFaster = f.taken ? nil : f
            case .needRoute(let n):
                fetch(n)
            case .arrive, .leftUnfinished, .reroute:
                stopsMoved = true
            case .speeding(let l, let v):
                speeding = Speeding(limitKph: l, speedKph: v)
            case .speedingEnded:
                speeding = nil
            case .connection(let o):
                online = o
            case .alternatives(let a):
                alternatives = a
            case .needMatch(let n):
                fetchMatch(n)
            case .probe(let samples):
                send(samples)
            case .report(let body):
                sendReport(body)
            case .trackUpload(let url, let body):
                postTrack(url, body)
            case .lockScreen(let s):
                lockScreenState = s
                showLiveActivity(s)
            case .announcement, .connect, .returnToRoute, .speedCameraAhead, .speedCameraPassed, .trafficAhead, .restrictionAhead,
                 .routeRestricted, .unknown:
                break
            }
            // The stops' states before the event goes out, so a subscriber reads them as the event left them.
            if stopsMoved, !disposed { refreshStops(); stopsMoved = false }
            subject.send(e)
            for c in streams.values { c.yield(e) }
            if case .route = e { finishStart(nil) }
        }
        return got
    }

    private func setCalm(_ now: Bool) {
        guard now != calm else { return }
        calm = now
        calmSubject.send(now)
    }

    /// Fire and forget (N47): a failure is ignored and the next report still sent; once Superroute says it takes none
    /// (404, `progress: false`) the core gives no more until the next start.
    private func sendReport(_ body: JSONValue) {
        let router = self.router
        let of = run
        let key = UUID()
        // sNav Connect (N71): the answer whole to the core — the acks it confirms, the commands it carries, 404 and
        // `progress: false` as before; an answer of an earlier run is dropped.
        if let sink = router as? NavConnectSink {
            reporting[key] = Task { [weak self] in
                let answer = await sink.postProgress(body)
                guard let self else { return }
                self.reporting[key] = nil
                if !self.disposed, of == self.run { self.handle(self.core.reportAnswer(answer.status, answer.body)) }
            }
            return
        }
        reporting[key] = Task { [weak self] in
            let wanted = try? await router.sendProgress(body)
            guard let self else { return }
            self.reporting[key] = nil
            if wanted == .some(false), !self.disposed, of == self.run { self.handle(self.core.reportsOff()) }
        }
    }

    /// The navigation track to the app's URL (N90), off the main thread; its status back to the core (0: no answer).
    /// The core gives one at a time.
    private func postTrack(_ url: String, _ body: JSONValue) {
        let upload = options.trackUpload
        let payload = NavTrackPost.withRouteId(body, router: router)
        let key = UUID()
        tracking[key] = Task { [weak self] in
            let status = await Task.detached { await NavTrackPost.post(url, body: payload, upload: upload) }.value
            guard let self else { return }
            self.tracking[key] = nil
            if !self.disposed, !Task.isCancelled { self.handle(self.core.trackAnswer(status)) }
        }
    }

    /// The Live Activity (N93, iOS 16.2+) while `NavLockScreen.liveActivity` is on.
    private func showLiveActivity(_ state: NavLockScreenState?) {
        #if canImport(ActivityKit) && os(iOS)
        guard options.lockScreen.enabled, options.lockScreen.liveActivity, #available(iOS 16.2, *) else { return }
        let manager: SNavLiveActivityManager
        if let m = liveActivity as? SNavLiveActivityManager {
            manager = m
        } else {
            guard state != nil else { return }
            manager = SNavLiveActivityManager()
            liveActivity = manager
        }
        manager.show(state.map { $0.liveActivityContent(label: lockScreenLabel($0), miles: units == "miles").localized(language) })
        #endif
    }

    /// Adds stops not yet known to `runStops`, in order.
    private func remember(_ stops: [NavStop]) {
        var known = Set(runStops.map(\.id))
        var all = runStops
        for s in stops where !known.contains(s.id) {
            known.insert(s.id)
            all.append(s.plain)
        }
        if all != runStops { runStops = all }
    }

    /// The stops' states, the stops awaiting the app and the approach, from the core.
    private func refreshStops() {
        let states = stopStates()
        if states != stopStatuses { stopStatuses = states }
        let left = stopsLeft
        remember(left)
        let byId = Dictionary(states.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        let waiting = left.filter { byId[$0.id] == .awaiting }.map(\.plain)
        if waiting != awaiting { awaiting = waiting }
        if let a = approaching, byId[a.stop.id] != .approaching { approaching = nil }
    }

    private func finishStart(_ error: Error?) {
        guard let c = starting else { return }
        starting = nil
        if let error { c.resume(throwing: error) } else { c.resume() }
    }

    private func fetch(_ need: NeedRoute) {
        let router = self.router
        inflight[need.id] = Task { [weak self] in
            var body: Data?
            var failure: NavRouteError?
            do { body = try await router.fetch(need) } catch { failure = NavRouteError.of(error) }
            guard let self else { return }
            self.inflight[need.id] = nil
            guard !self.disposed, !Task.isCancelled else { return }
            // Before the core's events, so the failed state and what start() throws find the cause — and an answer
            // the core cannot read fails with none (never an earlier request's).
            if failure != nil || self.lastRouteError != nil { self.lastRouteError = failure }
            if let body {
                self.handle(self.core.answer(need.id, body))
            } else {
                if let failure { self.routeErrorSubject.send(failure) }
                self.handle(self.core.failed(need.id))
            }
        }
    }
}

private struct StartParams: Encodable {
    var from: LngLat
    var heading: Double?
    var stops: [NavStop]
    var costing: String
    var language: String
    var units: String
    var extra: [String: JSONValue]
    var alternatives: Int
    var avoid: [String]
    var vehicle: NavVehicle?
    var lanes: NavLanes?
}

private struct FreeDriveParams: Encodable {
    var costing: String
    var language: String
    var units: String
    var extra: [String: JSONValue]
}

extension NavController {
    /// Runs the clock and the motion sensors while there is guidance or free drive (N33, N42).
    func updateClock() {
        let running = !disposed && [.guiding, .rerouting, .freeDrive].contains(state)
        if running && autoTick {
            if clock == nil {
                let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, let now = self.clockNow else { return }
                        self.tick(now)
                    }
                }
                RunLoop.main.add(t, forMode: .common)
                clock = t
            }
        } else {
            clock?.invalidate()
            clock = nil
        }
        if running && readsMotion && options.motion {
            if motionReader == nil {
                motionReader = SNavMotionReader.start(rateHz: options.motionRateHz) { [weak self] yaw, ax, ay in
                    guard let self, let now = self.clockNow else { return }
                    self.motion(MotionSample(timeMs: now, yawRateDps: yaw, accelX: ax, accelY: ay))
                }
            }
        } else {
            motionReader?.stop()
            motionReader = nil
        }
    }

    func fetchMatch(_ need: NeedMatch) {
        let router = self.router
        let key = UInt64.max - need.id
        inflight[key] = Task { [weak self] in
            var body: Data?
            do { body = try await router.fetchMatch(need) } catch {}
            guard let self else { return }
            self.inflight[key] = nil
            guard !self.disposed, !Task.isCancelled else { return }
            if let body { self.handle(self.core.matchAnswer(need.id, body)) } else { self.handle(self.core.matchFailed(need.id)) }
        }
    }

    /// Sends a probe batch, fire and forget (N43); an answer `probes: false` stops the batches of this session.
    func send(_ samples: [ProbeSample]) {
        guard probesAccepted, !samples.isEmpty else { return }
        let router = self.router
        Task { [weak self] in
            let accepted = try? await router.sendProbes(samples)
            if accepted == .some(false) { self?.probesAccepted = false }
        }
    }
}

/// Appends a journal's lines to its file (DESIGN N45) on a queue of its own, in the order given.
final class SNavJournalWriter: @unchecked Sendable {
    private let file: URL
    private let queue = DispatchQueue(label: "ca.superroute.snav.journal", qos: .utility)
    private let lock = NSLock()
    private var failure: Error?

    init(_ file: URL) { self.file = file }

    /// The last error of a write, nil when every one went through.
    var error: Error? { lock.withLock { failure } }

    func append(_ text: Data) {
        queue.async { [self] in
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: file.path) {
                    try text.write(to: file)
                } else {
                    let h = try FileHandle(forWritingTo: file)
                    defer { try? h.close() }
                    try h.seekToEnd()
                    try h.write(contentsOf: text)
                    try h.synchronize()
                }
            } catch {
                lock.withLock { failure = error }
            }
        }
    }

    /// Returns once every line given so far is in the file.
    func finish() { queue.sync {} }
}
