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

    /// The alternatives' grey (DESIGN N35) and their label's colour.
    public static let alternativeColor = "#9ca3af"
    public static let alternativeLabelColor = "#374151"

    /// The first leg's alternatives as GeoJSON lines (N35) with `index` (for `chooseAlternative`) and `label` ("+4 min").
    public static func alternatives(_ alternatives: [AlternativeRoute], texts: SNavTexts) -> JSONValue {
        collection(alternatives.filter { $0.shape.count > 1 }.map { a in
            .object([
                "type": .string("Feature"),
                "properties": .object(["index": .number(Double(a.index)), "label": .string(texts.alternativeDelta(a))]),
                "geometry": .object(["type": .string("LineString"), "coordinates": .array(a.shape.map { .array([.number($0.lng), .number($0.lat)]) })]),
            ])
        })
    }

    // MARK: the vehicle (N88)

    /// The stretches the route's vehicle may not take (DESIGN N88: `exceeds`) from leg `from` on, as lines; an empty
    /// collection when there are none.
    public static func restricted(_ route: NavRoute, from leg: Int = 0) -> JSONValue {
        var lines: [JSONValue] = []
        for (i, l) in route.legs.enumerated() where i >= leg {
            for r in l.restrictions where r.exceeds {
                let b = max(0, r.begin), e = min(r.end, l.shape.count - 1)
                guard e > b else { continue }
                lines.append(.object([
                    "type": .string("Feature"),
                    "properties": .object(["restricted": .bool(true)]),
                    "geometry": .object(["type": .string("LineString"),
                                         "coordinates": .array(l.shape[b...e].map { .array([.number($0.lng), .number($0.lat)]) })]),
                ]))
            }
        }
        return collection(lines)
    }

    // MARK: live traffic (N62)

    /// The route's live traffic from leg `from` on (DESIGN N62), one collection of lines per level (the levels with no
    /// stretch left out): stretches with no data are not drawn. Empty when the route has none.
    public static func congestion(_ route: NavRoute, from leg: Int = 0) -> [NavCongestion: JSONValue] {
        var lines: [NavCongestion: [JSONValue]] = [:]
        for (i, l) in route.legs.enumerated() where i >= leg {
            for c in l.congestion {
                guard let level = c.level else { continue }
                let b = max(0, c.begin), e = min(c.end, l.shape.count - 1)
                guard e > b else { continue }
                lines[level, default: []].append(.object([
                    "type": .string("Feature"),
                    "properties": .object(["congestion": .string(level.rawValue), "color": .string(level.color)]),
                    "geometry": .object(["type": .string("LineString"),
                                         "coordinates": .array(l.shape[b...e].map { .array([.number($0.lng), .number($0.lat)]) })]),
                ]))
            }
        }
        return lines.mapValues(collection)
    }

    /// A traffic event's glyph on the map (DESIGN N62), by its kind: an SF Symbol (iOS), a character (the macOS page)
    /// and the badge's colour; unknown kinds get the generic one.
    public struct TrafficGlyph: Equatable {
        public let symbol: String
        public let text: String
        public let color: String
    }

    public static func trafficGlyph(_ kind: String) -> TrafficGlyph {
        switch kind.lowercased() {
        case "closure", "closed", "road_closed": return TrafficGlyph(symbol: "nosign", text: "\u{26D4}", color: "#7A0010")
        case "incident", "accident": return TrafficGlyph(symbol: "exclamationmark.triangle.fill", text: "!", color: "#EA4335")
        case "works", "roadworks", "road_works", "construction": return TrafficGlyph(symbol: "hammer.fill", text: "\u{1F6A7}", color: "#F9AB00")
        case "snow", "ice", "weather": return TrafficGlyph(symbol: "snowflake", text: "\u{2744}", color: "#1A73E8")
        default: return TrafficGlyph(symbol: "exclamationmark", text: "!", color: "#5F6368")
        }
    }

    /// The route's traffic events from leg `from` on as GeoJSON points (DESIGN N62): `id`, `kind`, `title`, the glyph
    /// (`symbol`, `glyph`) and `marker-color`.
    public static func trafficEvents(_ route: NavRoute, from leg: Int = 0) -> JSONValue {
        collection(route.legs.enumerated().filter { $0.offset >= leg }.flatMap { $0.element.trafficEvents }.map { e in
            let g = trafficGlyph(e.kind)
            return .object([
                "type": .string("Feature"),
                "properties": .object(["id": .string(e.id), "kind": .string(e.kind), "title": .string(e.title),
                                       "symbol": .string(g.symbol), "glyph": .string(g.text), "marker-color": .string(g.color)]),
                "geometry": .object(["type": .string("Point"), "coordinates": .array([.number(e.lng), .number(e.lat)])]),
            ])
        })
    }

    /// One traffic icon as HTML (the macOS page): a round badge in the glyph's colour with its character.
    public static func trafficIconHTML(_ p: [String: Any]) -> String {
        let g = trafficGlyph(p["kind"] as? String ?? "")
        return "<div style=\"width:28px;height:28px;border-radius:14px;background:\(g.color);border:2px solid #fff;box-sizing:border-box;"
            + "display:flex;align-items:center;justify-content:center;color:#fff;font:700 14px -apple-system,sans-serif;"
            + "box-shadow:0 1px 3px rgba(0,0,0,.4);cursor:pointer\" title=\"\(escape(p["title"] as? String ?? ""))\">\(g.text)</div>"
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

    // MARK: numbered stops (N28)

    /// Pin colours, as Superroute's route map and navigation preview draw stops (DESIGN N28): the stops to come
    /// (#1a73e8), the current one (the route map's "on route" orange), done / skipped ones greyed, the run's end, the
    /// order-count badge, the skipped stop's cross badge (the route map's "need reschedule" red).
    public static let pinColor = "#1a73e8"
    public static let currentPinColor = "#f16c24"
    public static let finishedPinColor = "#9aa0a6"
    public static let endPinColor = "#212529"
    public static let badgeColor = "#e74c3c"
    public static let crossBadgeColor = "#de0a1b"
    /// Done and skipped pins, badges included, as the route map draws settled stops.
    public static let finishedOpacity = 0.72

    /// Every stop of the run as the route map draws it (DESIGN N28), as GeoJSON points with the properties a pin needs:
    /// `id`, `label` (its stop number, else its place in the run), `orders` (its order count), `state`, `current`
    /// (the stop the guidance leads to, or one awaiting the app), `end` (the run's end), `z` (done / skipped 1, the
    /// stops to come 2, the current 3). The points are in drawing order (`z`, then the run's order), so a map that
    /// draws them one over the other in data order keeps the current one on top.
    public static func stopMarkers(runStops: [NavStop], statuses: [StopStatus], target: String?) -> JSONValue {
        let byId = Dictionary(statuses.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        var place = 0
        let pins: [(z: Int, feature: JSONValue)] = runStops.map { s in
            if !s.isEnd { place += 1 }
            let state = byId[s.id] ?? .pending
            let current = !state.isFinished && (s.id == target || state == .awaiting)
            let z = current ? 3 : (state.isFinished ? 1 : 2)
            return (z, .object([
                "type": .string("Feature"),
                "properties": .object([
                    "id": .string(s.id),
                    "label": .string(s.isEnd ? "" : String(s.stopNumber ?? place)),
                    "orders": .number(Double(s.orderIds.count)),
                    "state": .string(state.rawValue),
                    "current": .bool(current),
                    "end": .bool(s.isEnd),
                    "z": .number(Double(z)),
                    "marker-color": .string(pinColor(state: state, current: current, end: s.isEnd)),
                ]),
                "geometry": .object(["type": .string("Point"), "coordinates": .array([.number(s.at.lng), .number(s.at.lat)])]),
            ]))
        }
        return collection(pins.enumerated().sorted { ($0.element.z, $0.offset) < ($1.element.z, $1.offset) }.map(\.element.feature))
    }

    static func pinColor(state: StopState, current: Bool, end: Bool) -> String {
        // The same order on every platform: finished grey, then the current orange (the run's end too), the end dark.
        if state.isFinished { return finishedPinColor }
        if current { return currentPinColor }
        return end ? endPinColor : pinColor
    }

    /// A pin's geometry (DESIGN N28), the same on every surface: a teardrop map pin whose round head carries the
    /// number, its tip at the stop (the bottom centre of the box, the marker's anchor); badges on the head's circle,
    /// the order count at its top right, the skipped cross at its top left.
    public struct PinGeometry: Equatable {
        /// The head's diameter: 32, the current pin 40.
        public let head: Double
        public let width: Double
        public let height: Double
        public let border = 3.0
        public let badge = 18.0
        public let fontSize: Double
        public var radius: Double { head / 2 }
        public var centre: (x: Double, y: Double) { (width / 2, Self.margin + radius) }
        /// Where the head's outline meets the tip's sides (left, right).
        public var tangents: (left: (x: Double, y: Double), right: (x: Double, y: Double)) {
            let d = height - centre.y, phi = acos(radius / d)
            return ((centre.x - radius * sin(phi), centre.y + radius * cos(phi)), (centre.x + radius * sin(phi), centre.y + radius * cos(phi)))
        }
        /// The badges' centres: on the head's circle at 45° (count, top right) and 135° (cross, top left).
        public var countBadge: (x: Double, y: Double) { (centre.x + radius * 0.7071, centre.y - radius * 0.7071) }
        public var crossBadge: (x: Double, y: Double) { (centre.x - radius * 0.7071, centre.y - radius * 0.7071) }
        /// Room around the head for the badges.
        static let margin = 12.0

        public init(current: Bool) {
            head = current ? 40 : 32
            fontSize = current ? 16 : 14
            width = head + 2 * Self.margin
            height = Self.margin + head + head * 0.35
        }

        public static func == (a: PinGeometry, b: PinGeometry) -> Bool { a.head == b.head }
    }

    /// One stop pin as HTML, from `stopMarkers`' properties (the macOS map draws pins on its page): the teardrop pin
    /// with its number, a red badge with the order count when several, done greyed, skipped greyed with a cross badge
    /// and its number kept, the current one larger and orange, the run's end dark with a flag. Anchored at its bottom.
    public static func stopPinHTML(_ p: [String: Any]) -> String {
        let label = escape(p["label"] as? String ?? "")
        let orders = (p["orders"] as? Double).map { Int($0) } ?? (p["orders"] as? Int ?? 0)
        let state = StopState(rawValue: p["state"] as? String ?? "") ?? .pending
        let current = p["current"] as? Bool ?? false
        let end = p["end"] as? Bool ?? false
        let g = PinGeometry(current: current)
        let color = pinColor(state: state, current: current, end: end)
        let opacity = state.isFinished ? finishedOpacity : 1
        let (l, r) = g.tangents
        func n(_ v: Double) -> String { String(format: "%.2f", v) }
        let path = "M\(n(g.width / 2)) \(n(g.height)) L\(n(l.x)) \(n(l.y)) A\(n(g.radius)) \(n(g.radius)) 0 1 1 \(n(r.x)) \(n(r.y)) Z"
        var html = "<div style=\"position:relative;width:\(n(g.width))px;height:\(n(g.height))px;opacity:\(opacity)\">"
        html += "<svg width=\"\(n(g.width))\" height=\"\(n(g.height))\" style=\"position:absolute;left:0;top:0;overflow:visible;"
        html += "filter:drop-shadow(0 2px 2px rgba(0,0,0,.35))\"><path d=\"\(path)\" fill=\"\(color)\" stroke=\"#fff\" "
        html += "stroke-width=\"\(n(g.border))\" stroke-linejoin=\"round\"/></svg>"
        html += "<div style=\"position:absolute;left:\(n(g.centre.x - g.radius))px;top:\(n(g.centre.y - g.radius))px;width:\(n(g.head))px;"
        html += "height:\(n(g.head))px;display:flex;align-items:center;justify-content:center;color:#fff;"
        html += "font:700 \(n(g.fontSize))px -apple-system,sans-serif;text-shadow:0 1px 2px rgba(0,0,0,.5)\">\(end ? "&#9873;" : label)</div>"
        if state == .skipped {
            let c = g.crossBadge, h = g.badge / 2
            html += "<svg width=\"\(n(g.badge))\" height=\"\(n(g.badge))\" style=\"position:absolute;left:\(n(c.x - h))px;top:\(n(c.y - h))px;overflow:visible\">"
            html += "<circle cx=\"\(n(h))\" cy=\"\(n(h))\" r=\"\(n(h - 1))\" fill=\"\(crossBadgeColor)\" stroke=\"#fff\" stroke-width=\"2\"/>"
            html += "<path d=\"M\(n(h - 4)) \(n(h - 4)) L\(n(h + 4)) \(n(h + 4)) M\(n(h + 4)) \(n(h - 4)) L\(n(h - 4)) \(n(h + 4))\" "
            html += "stroke=\"#fff\" stroke-width=\"2\" stroke-linecap=\"round\"/></svg>"
        }
        if orders > 1 {
            let c = g.countBadge
            let w = max(g.badge, Double(String(orders).count) * 7 + 8)
            html += "<div style=\"position:absolute;left:\(n(c.x - w / 2))px;top:\(n(c.y - g.badge / 2))px;width:\(n(w))px;height:\(n(g.badge))px;"
            html += "box-sizing:border-box;border-radius:\(n(g.badge / 2))px;background:\(badgeColor);border:2px solid #fff;color:#fff;"
            html += "font:700 10px -apple-system,sans-serif;line-height:\(n(g.badge - 4))px;text-align:center\">\(orders)</div>"
        }
        return html + "</div>"
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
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

    // MARK: junction view (N81)

    /// The tracking camera's zoom for the junction view (DESIGN N81): nil unless the core marks the next maneuver as a
    /// junction (`p.junction`). The zoom puts the maneuver's point and the next `afterM` metres of the leg in the part
    /// of the map ahead of the vehicle (the view's height less the insets; the vehicle sits low), no closer than
    /// `maxZoom` nor farther than `minZoom`. The camera keeps following the vehicle along its course (the approach).
    public static func junctionZoom(_ route: NavRoute, _ p: NavProgress, viewHeight: Double, topInset: Double,
                                    bottomInset: Double, pitch: Double, maxZoom: Double, minZoom: Double = 13,
                                    afterM: Double = 200) -> Double? {
        guard p.junction, let next = nextManeuver(route, p), next.isJunction else { return nil }
        let pts = junctionPoints(route, p, afterM: afterM)
        guard !pts.isEmpty else { return nil }
        let here = p.snapped.point
        let far = pts.map { metres(here, $0) }.max() ?? 0
        let height = (viewHeight > 0 ? viewHeight : 700) - topInset - bottomInset
        // The part ahead of the vehicle; a pitched map shows more ground there than a flat one.
        let ahead = max(120, height * 0.7) * (pitch > 0 ? 1 + min(pitch, 60) / 60 : 1)
        let metresPerPoint = max(far, 60) * 1.15 / ahead
        let z = log2(40_075_016.686 * cos(here.lat * .pi / 180) / (512 * metresPerPoint))
        return min(maxZoom, max(minZoom, z.isFinite ? z : maxZoom))
    }

    /// The junction's point (the next maneuver's) and the leg's shape for `afterM` metres after it (N81).
    public static func junctionPoints(_ route: NavRoute, _ p: NavProgress, afterM: Double = 200) -> [LngLat] {
        guard let next = nextManeuver(route, p) else { return [] }
        let leg = route.legs[p.leg]
        guard !leg.shape.isEmpty else { return [] }
        let b = max(0, min(next.beginShapeIndex, leg.shape.count - 1))
        var out = [leg.shape[b]]
        var d = 0.0
        var i = b
        while i + 1 < leg.shape.count && d < afterM {
            let step = metres(leg.shape[i], leg.shape[i + 1])
            if d + step >= afterM {
                let f = step > 0 ? (afterM - d) / step : 0
                let a = leg.shape[i], c = leg.shape[i + 1]
                out.append(LngLat(lng: a.lng + (c.lng - a.lng) * f, lat: a.lat + (c.lat - a.lat) * f))
                break
            }
            d += step
            i += 1
            out.append(leg.shape[i])
        }
        return out
    }

    static func metres(_ a: LngLat, _ b: LngLat) -> Double {
        let r = 6_371_008.8, f1 = a.lat * .pi / 180, f2 = b.lat * .pi / 180
        let df = f2 - f1, dl = (b.lng - a.lng) * .pi / 180
        let h = sin(df / 2) * sin(df / 2) + cos(f1) * cos(f2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }
}
