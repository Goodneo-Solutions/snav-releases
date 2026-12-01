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
    /// The last route request that failed (a refusal, the network), nil once a route is taken again.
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

    private let subject = PassthroughSubject<NavEvent, Never>()
    private var streams: [UUID: AsyncStream<NavEvent>.Continuation] = [:]
    private var inflight: [UInt64: Task<Void, Never>] = [:]
    private var starting: CheckedContinuation<Void, Error>?

    /// A controller over `router` (`SuperrouteDriverRouter`, `OpenPlatformRouter` or the app's own). Throws when the
    /// core cannot read the options.
    public init(router: NavRouter, options: NavOptions = NavOptions()) throws {
        self.router = router
        self.options = options
        guard let core = SNavNative(options: try JSONEncoder().encode(options)) else {
            throw NavRouteError("sNav: the options cannot be read")
        }
        self.core = core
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
    /// once the first route is taken; throws `NavRouteError` when it could not be loaded.
    public func start(from: LngLat, stops: [NavStop] = [], heading: Double? = nil, costing: String = "auto",
                      language: String = "en-US", units: String = "kilometers", extra: [String: JSONValue] = [:]) async throws {
        guard !disposed else { throw NavRouteError("sNav: the controller was disposed") }
        let params = StartParams(from: from, heading: heading, stops: stops, costing: costing, language: language, units: units, extra: extra)
        let body = try JSONEncoder().encode(params)
        self.units = units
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
        return handle(core.update(lng: fix.at.lng, lat: fix.at.lat, speed: fix.speed, course: fix.course, accuracy: fix.accuracy, time: fix.time))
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

    /// Waits until no route request is in flight (replays and tests).
    public func settle() async {
        while let t = inflight.values.first { await t.value }
    }

    /// Ends guidance and releases the core; the streams end.
    public func dispose() {
        guard !disposed else { return }
        handle(core.stop())
        disposed = true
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
                if s == .failed { finishStart(NavRouteError(lastRouteError?.message ?? "the route could not be loaded", status: lastRouteError?.status)) }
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
            case .approach(let l, let s, let d):
                approaching = StopApproach(leg: l, stop: s, distanceM: d)
                stopsMoved = true
            case .fasterRoute(let f):
                offeredFaster = f.taken ? nil : f
            case .needRoute(let n):
                fetch(n)
            case .arrive, .leftUnfinished, .reroute:
                stopsMoved = true
            case .announcement, .unknown:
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
            do { body = try await router.fetch(need) } catch let e as NavRouteError { failure = e } catch { failure = NavRouteError(error.localizedDescription) }
            guard let self else { return }
            self.inflight[need.id] = nil
            guard !self.disposed, !Task.isCancelled else { return }
            if let body {
                self.handle(self.core.answer(need.id, body))
            } else {
                self.lastRouteError = failure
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
}
