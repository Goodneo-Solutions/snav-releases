import Foundation
#if os(iOS)
import CoreMotion
#endif

/// The motion samples of DESIGN N42 from the device's sensors, worked out here without a sensor so they can be
/// checked: the turn rate about gravity's axis and the acceleration in the device's horizontal plane.
public enum SNavMotionMath {
    public typealias Vector = (x: Double, y: Double, z: Double)

    static func dot(_ a: Vector, _ b: Vector) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
    static func cross(_ a: Vector, _ b: Vector) -> Vector { (a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
    static func scale(_ a: Vector, _ k: Double) -> Vector { (a.x * k, a.y * k, a.z * k) }
    static func minus(_ a: Vector, _ b: Vector) -> Vector { (a.x - b.x, a.y - b.y, a.z - b.z) }
    static func norm(_ a: Vector) -> Double { sqrt(dot(a, a)) }

    /// Standard gravity (m/s²): CoreMotion gives accelerations in g.
    public static let g = 9.80665

    /// The horizontal frame the accelerations are given in: device axes projected onto the horizontal plane. The
    /// screen's normal (z) first — horizontal for a phone in a car mount, portrait or landscape —, then y, then x when
    /// the phone lies flat; kept while it stays usable (the core learns the angle between this frame and the vehicle, so
    /// it must not jump).
    public enum Axis: Int, Sendable { case z, y, x

        var vector: Vector {
            switch self {
            case .z: return (0, 0, 1)
            case .y: return (0, 1, 0)
            case .x: return (1, 0, 0)
            }
        }
    }

    /// The device axis whose horizontal projection is long enough: `current` while its projection is at least 0.25 of
    /// its length, else the first of z, y, x with at least 0.5.
    public static func axis(current: Axis?, up: Vector) -> Axis {
        func horizontal(_ a: Axis) -> Double {
            let v = a.vector
            return norm(minus(v, scale(up, dot(v, up))))
        }
        if let c = current, horizontal(c) >= 0.25 { return c }
        for a in [Axis.z, .y, .x] where horizontal(a) >= 0.5 { return a }
        return [Axis.z, .y, .x].max { horizontal($0) < horizontal($1) } ?? .z
    }

    /// One sample from CoreMotion's device motion: `rotationRate` (rad/s, device frame), `userAcceleration` and
    /// `gravity` (g, device frame). Returns the yaw rate (°/s, positive counter-clockwise seen from above: the rotation
    /// about the up axis, against gravity) and the horizontal acceleration `[x, y]` (m/s²) in the frame of `axis`: x
    /// along the axis's horizontal projection, y 90° counter-clockwise from it seen from above.
    public static func sample(rotationRate w: Vector, userAcceleration a: Vector, gravity: Vector, axis: Axis) -> (yawDps: Double, x: Double, y: Double)? {
        let gn = norm(gravity)
        guard gn > 0.1 else { return nil }
        let up = scale(gravity, -1 / gn)
        let yaw = dot(w, up) * 180 / .pi
        let am = scale(a, g)
        let horizontal = minus(am, scale(up, dot(am, up)))
        let v = axis.vector
        let e1raw = minus(v, scale(up, dot(v, up)))
        let n1 = norm(e1raw)
        guard n1 > 1e-6 else { return (yaw, 0, 0) }
        let e1 = scale(e1raw, 1 / n1)
        let e2 = cross(up, e1)
        return (yaw, dot(horizontal, e1), dot(horizontal, e2))
    }
}

/// Reads the device's motion sensors for the controller (DESIGN N42): CoreMotion `deviceMotion` on iOS at the asked
/// rate; nothing on macOS (no sensors: the core keeps N33's estimates).
final class SNavMotionReader {
    #if os(iOS)
    private let manager = CMMotionManager()
    private var axis: SNavMotionMath.Axis?
    #endif

    /// Starts reading at `rateHz`; nil when the device has no motion sensors.
    @MainActor
    static func start(rateHz: Double, _ handler: @escaping @MainActor (Double, Double, Double) -> Void) -> SNavMotionReader? {
        #if os(iOS)
        let r = SNavMotionReader()
        guard r.manager.isDeviceMotionAvailable else { return nil }
        r.manager.deviceMotionUpdateInterval = 1 / max(1, min(100, rateHz))
        r.manager.startDeviceMotionUpdates(to: .main) { [weak r] m, _ in
            guard let r, let m else { return }
            let gr = (m.gravity.x, m.gravity.y, m.gravity.z)
            let gn = SNavMotionMath.norm(gr)
            guard gn > 0.1 else { return }
            let up = SNavMotionMath.scale(gr, -1 / gn)
            let axis = SNavMotionMath.axis(current: r.axis, up: up)
            r.axis = axis
            guard let s = SNavMotionMath.sample(rotationRate: (m.rotationRate.x, m.rotationRate.y, m.rotationRate.z),
                                                userAcceleration: (m.userAcceleration.x, m.userAcceleration.y, m.userAcceleration.z),
                                                gravity: gr, axis: axis) else { return }
            MainActor.assumeIsolated { handler(s.yawDps, s.x, s.y) }
        }
        return r
        #else
        return nil
        #endif
    }

    func stop() {
        #if os(iOS)
        manager.stopDeviceMotionUpdates()
        #endif
    }
}
