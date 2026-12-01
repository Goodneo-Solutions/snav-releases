import Combine
import Foundation

/// A driver along a route's shape, a fix every `interval` seconds at `speed` m/s, standing `dwellS` seconds at each
/// stop: for demos and replays without a device (the example apps). It only moves along the shape; every navigation
/// rule stays in the core.
@MainActor
public final class SNavSimulatedDriver {
    public let route: NavRoute
    public var speed: Double
    public var dwellS: Int
    public var interval: TimeInterval
    private let subject = PassthroughSubject<NavFix, Never>()
    private var task: Task<Void, Never>?

    public init(route: NavRoute, speed: Double = 12, dwellS: Int = 4, interval: TimeInterval = 1) {
        self.route = route; self.speed = speed; self.dwellS = dwellS; self.interval = interval
    }

    /// The fixes, as the app's location service would give them.
    public var positions: AnyPublisher<NavFix, Never> { subject.eraseToAnyPublisher() }

    /// Every fix of the drive at once, on a clock starting at `startMs` (replays).
    public func fixes(startMs: Int64 = 0) -> [NavFix] {
        var out: [NavFix] = []
        var t = startMs
        for leg in route.legs where leg.shape.count > 1 {
            var d = 0.0
            while d < leg.shapeM {
                let (p, b) = Self.point(leg, d)
                out.append(NavFix(p, speed: speed, course: b, time: t))
                t += Int64(interval * 1000)
                d += speed * interval
            }
            for _ in 0..<dwellS {
                out.append(NavFix(leg.shape.last!, speed: 0, time: t))
                t += Int64(interval * 1000)
            }
        }
        return out
    }

    /// Drives in real time from now.
    public func start() {
        stop()
        let all = fixes(startMs: Int64(Date().timeIntervalSince1970 * 1000))
        let ns = UInt64(interval * 1_000_000_000)
        task = Task { [weak self] in
            for f in all {
                try? await Task.sleep(nanoseconds: ns)
                guard let self, !Task.isCancelled else { return }
                self.subject.send(f)
            }
        }
    }

    /// Drives in real time from now in continuous mode (DESIGN N25): after each leg it stands at the stop, a fix every
    /// `interval`, until `nav` has no stop awaiting the app, then drives the next leg.
    public func start(waitingAt nav: NavController) {
        stop()
        let ns = UInt64(interval * 1_000_000_000)
        let legs = route.legs.filter { $0.shape.count > 1 }
        task = Task { [weak self] in
            for leg in legs {
                guard let self else { return }
                var t = Int64(Date().timeIntervalSince1970 * 1000)
                var d = 0.0
                while d < leg.shapeM {
                    try? await Task.sleep(nanoseconds: ns)
                    guard !Task.isCancelled else { return }
                    let (p, b) = Self.point(leg, d)
                    self.subject.send(NavFix(p, speed: self.speed, course: b, time: t))
                    t += Int64(self.interval * 1000)
                    d += self.speed * self.interval
                }
                var stood = 0
                // Stands for its dwell, then for as long as a stop awaits the app.
                while stood < self.dwellS || !nav.awaiting.isEmpty {
                    try? await Task.sleep(nanoseconds: ns)
                    guard !Task.isCancelled else { return }
                    self.subject.send(NavFix(leg.shape.last!, speed: 0, time: Int64(Date().timeIntervalSince1970 * 1000)))
                    stood += 1
                    if nav.state == .arrived || nav.state == .idle { break }
                }
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    /// The place `d` metres along `leg` and the direction there.
    static func point(_ leg: NavLeg, _ d: Double) -> (LngLat, Double) {
        let c = leg.cum
        guard c.count == leg.shape.count, c.count > 1 else { return (leg.shape.last ?? LngLat(0, 0), 0) }
        var i = 0
        while i < c.count - 2 && d > c[i + 1] { i += 1 }
        let f = c[i + 1] == c[i] ? 0 : min(1, max(0, (d - c[i]) / (c[i + 1] - c[i])))
        let a = leg.shape[i], b = leg.shape[i + 1]
        return (LngLat(a.lng + (b.lng - a.lng) * f, a.lat + (b.lat - a.lat) * f), bearing(a, b))
    }

    static func bearing(_ a: LngLat, _ b: LngLat) -> Double {
        let r = Double.pi / 180
        let y = sin((b.lng - a.lng) * r) * cos(b.lat * r)
        let x = cos(a.lat * r) * sin(b.lat * r) - sin(a.lat * r) * cos(b.lat * r) * cos((b.lng - a.lng) * r)
        return (atan2(y, x) / r + 360).truncatingRemainder(dividingBy: 360)
    }
}
