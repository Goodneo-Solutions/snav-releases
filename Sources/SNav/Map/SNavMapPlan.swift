import Foundation

/// What the map shows of a run at one moment (DESIGN N10), worked out without a map so every platform's binding draws
/// the same: the current leg, the legs after it, the stops left, the next turn's arrow and whether the camera is close.
public struct SNavMapPlan: Equatable {
    /// The current leg's line (GeoJSON FeatureCollection).
    public var current: JSONValue
    /// The legs after it.
    public var later: JSONValue
    /// The stops left as points; `marker-color` per point (the next blue, the others grey, the run's end dark).
    public var stops: JSONValue
    public var leg: Int

    public static let nextStopColor = "#2563eb"
    public static let laterStopColor = "#64748b"
    public static let endColor = "#212529"

    public init(route: NavRoute, leg: Int, stopsLeft: [NavStop]) {
        let l = max(0, min(leg, route.legs.count - 1))
        self.leg = l
        current = Self.collection(route.legs.isEmpty ? [] : [Self.line(route.legs[l].shape)])
        later = Self.collection(route.legs.indices.filter { $0 > l }.map { Self.line(route.legs[$0].shape) })
        stops = Self.collection(stopsLeft.enumerated().map { i, s in
            .object([
                "type": .string("Feature"),
                "properties": .object(["marker-color": .string(s.isEnd ? Self.endColor : (i == 0 ? Self.nextStopColor : Self.laterStopColor)),
                                       "id": .string(s.id)]),
                "geometry": .object(["type": .string("Point"), "coordinates": .array([.number(s.at.lng), .number(s.at.lat)])]),
            ])
        })
    }

    static func line(_ shape: [LngLat]) -> JSONValue {
        .object([
            "type": .string("Feature"),
            "properties": .object([:]),
            "geometry": .object(["type": .string("LineString"), "coordinates": .array(shape.map { .array([.number($0.lng), .number($0.lat)]) })]),
        ])
    }

    static func collection(_ features: [JSONValue]) -> JSONValue {
        .object(["type": .string("FeatureCollection"), "features": .array(features)])
    }

    /// The next maneuver after the one the driver is on, nil on the leg's last.
    public static func nextManeuver(_ route: NavRoute, _ p: NavProgress) -> NavManeuver? {
        guard route.legs.indices.contains(p.leg) else { return nil }
        let ms = route.legs[p.leg].maneuvers
        return p.maneuver + 1 < ms.count ? ms[p.maneuver + 1] : nil
    }

    /// The next turn's arrow along the current leg (M141): 60 m before it to 30 m after, in metres from the leg's
    /// start; nil when the next maneuver is the leg's end or there is none.
    public static func arrow(_ route: NavRoute, _ p: NavProgress, before: Double = 60, after: Double = 30) -> (from: Double, to: Double)? {
        guard let next = nextManeuver(route, p), !next.isDestination else { return nil }
        let leg = route.legs[p.leg]
        guard !leg.cum.isEmpty else { return nil }
        let at = leg.cum[max(0, min(next.beginShapeIndex, leg.cum.count - 1))]
        return (max(0, min(leg.shapeM, at - before)), max(0, min(leg.shapeM, at + after)))
    }
}
