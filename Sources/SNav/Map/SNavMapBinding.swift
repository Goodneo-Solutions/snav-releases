import Combine
import Foundation

/// Draws a `NavController`'s guidance on an sMap map (DESIGN N10), only through sMap's public calls:
/// - the run: the current leg (travelled grey as the mark moves, M137) and the legs after it, lighter; the stops;
/// - the snapped position pushed as an external source (M128, M129), the map following the course (M133);
/// - the next maneuver's arrow (M141); the camera closer before a turn (M138).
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
    /// Room at the bottom for the app's card (points): the position sits in the middle of what is left.
    public var bottomInset = 0.0

    public static let legLayer = "snav-leg"
    public static let legCasing = "snav-leg-casing"
    public static let laterLayer = "snav-later"
    public static let stopsLayer = "snav-stops"
    static let layers = [legLayer, legCasing, laterLayer, stopsLayer]

    private var bag = Set<AnyCancellable>()
    private var drawnRoute: NavRoute?
    private var drawnLeg = -1
    private var close: Bool?
    private var arrowFor: Int?
    private var queue: [Work] = []
    private var working = false
    /// The last error of a map call (drawing goes on).
    public private(set) var lastError: Error?

    private enum Work { case redraw, progress(NavProgress) }

    public init(surface: SNavMapSurface, nav: NavController) {
        self.surface = surface
        self.nav = nav
    }

    /// Starts drawing; call once the map is ready.
    public func attach() async throws {
        try await surface.startFollowing(zoom: cruiseZoom, pitch: pitch, bottomInset: bottomInset)
        nav.onRoute.sink { [weak self] _ in self?.enqueue(.redraw) }.store(in: &bag)
        nav.onArrive.sink { [weak self] _ in self?.enqueue(.redraw) }.store(in: &bag)
        nav.onProgress.sink { [weak self] p in self?.enqueue(.progress(p)) }.store(in: &bag)
        if nav.route != nil { enqueue(.redraw) }
    }

    /// Stops drawing and takes the layers away.
    public func detach() async {
        bag.removeAll()
        queue.removeAll()
        for id in Self.layers { await surface.removeLayer(id) }
        drawnRoute = nil
        drawnLeg = -1
        await surface.stopFollowing()
    }

    /// Waits until the map calls asked for so far are made (tests).
    public func drawn() async {
        while working || !queue.isEmpty { await Task.yield() }
    }

    private func enqueue(_ w: Work) {
        if case .progress = w { queue.removeAll { if case .progress = $0 { return true }; return false } }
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
        if r == drawnRoute && leg == drawnLeg { return }
        let fresh = r != drawnRoute || drawnLeg < 0
        drawnRoute = r
        drawnLeg = leg
        arrowFor = nil
        let plan = SNavMapPlan(route: r, leg: leg, stopsLeft: nav.stopsLeft)
        if fresh {
            for id in Self.layers { await surface.removeLayer(id) }
            try await surface.addLines(Self.laterLayer, plan.later, color: "#93c5fd", width: 5, opacity: 0.9, zIndex: 1)
            try await surface.addLines(Self.legCasing, plan.current, color: "#1e3a8a", width: 11, opacity: 0.95, zIndex: 2)
            try await surface.addLines(Self.legLayer, plan.current, color: "#2563eb", width: 7, opacity: 1, zIndex: 3)
            try await surface.addPoints(Self.stopsLayer, plan.stops, radius: 8, zIndex: 4)
        } else {
            try await surface.setData(Self.laterLayer, plan.later)
            try await surface.setData(Self.legCasing, plan.current)
            try await surface.setData(Self.legLayer, plan.current)
            try await surface.setData(Self.stopsLayer, plan.stops)
        }
        try await surface.setLineProgressFollowingLocation(Self.legLayer)
    }

    private func onProgress(_ p: NavProgress) async throws {
        if p.leg != drawnLeg { try await redraw() }
        let s = p.snapped
        try await surface.pushLocation(lat: s.point.lat, lng: s.point.lng, course: s.bearing, timeMs: Int64(Date().timeIntervalSince1970 * 1000))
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
