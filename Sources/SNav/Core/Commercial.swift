import Foundation

// The commercial round's values (DESIGN N31–N36, N41–N43), read from the core's events as it gives them (§6).

/// One lane at a maneuver as sPath gives it (DESIGN N31): `directions` the arrows painted on the lane (a mask),
/// `active` the arrow to take when this lane is the one to take, `valid` when the lane also leads there.
public struct NavLane: Codable, Equatable, Hashable, Sendable {
    public var directions: Int
    public var active: Int?
    public var valid: Int?

    public init(directions: Int, active: Int? = nil, valid: Int? = nil) {
        self.directions = directions; self.active = active; self.valid = valid
    }

    /// The arrows painted on the lane, left to right (none painted: straight on).
    public var arrows: [NavLaneArrow] {
        let a = NavLaneArrow.all.filter { directions & $0.rawValue != 0 }
        return a.isEmpty ? [.through] : a
    }

    /// The lane leads where the route goes (active or valid).
    public var isTaken: Bool { (active ?? 0) != 0 || (valid ?? 0) != 0 }

    /// The best lane(s) to be in (active), not only one that also leads there.
    public var isPreferred: Bool { (active ?? 0) != 0 }

    /// The arrow to highlight: the active (else valid) direction, nil when the lane is not taken.
    public var highlighted: NavLaneArrow? {
        let m = (active ?? 0) != 0 ? active! : (valid ?? 0)
        guard m != 0 else { return nil }
        return NavLaneArrow.all.first { m & $0.rawValue != 0 } ?? .through
    }
}

/// A lane arrow, sPath's (Valhalla's) turn-lane bits.
public enum NavLaneArrow: Int, CaseIterable, Sendable {
    case through = 2
    case sharpLeft = 4
    case left = 8
    case slightLeft = 16
    case slightRight = 32
    case right = 64
    case sharpRight = 128
    case reverse = 256
    case mergeToLeft = 512
    case mergeToRight = 1024

    /// Left to right as drawn.
    static let all: [NavLaneArrow] = [.reverse, .sharpLeft, .left, .slightLeft, .mergeToLeft, .through, .mergeToRight, .slightRight, .right, .sharpRight]

    /// Degrees from straight ahead, negative to the left (the arrow drawn; CarPlay's lane angles).
    public var angle: Double {
        switch self {
        case .through: return 0
        case .slightLeft: return -45
        case .left: return -90
        case .sharpLeft: return -135
        case .reverse: return -180
        case .slightRight: return 45
        case .right: return 90
        case .sharpRight: return 135
        case .mergeToLeft: return -20
        case .mergeToRight: return 20
        }
    }
}

/// A maneuver's sign as sPath gives it (DESIGN N31): exit numbers, branches, toward and names.
public struct NavSign: Codable, Equatable, Hashable, Sendable {
    public var exitNumbers: [String]
    public var branches: [String]
    public var toward: [String]
    public var names: [String]

    public init(exitNumbers: [String] = [], branches: [String] = [], toward: [String] = [], names: [String] = []) {
        self.exitNumbers = exitNumbers; self.branches = branches; self.toward = toward; self.names = names
    }

    enum CodingKeys: String, CodingKey {
        case exitNumbers = "exit_number_elements", branches = "exit_branch_elements", toward = "exit_toward_elements"
        case names = "exit_name_elements"
    }

    private struct Element: Codable { var text: String? }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func texts(_ k: CodingKeys) -> [String] {
            ((try? c.decodeIfPresent([Element].self, forKey: k)) ?? nil ?? []).compactMap { $0.text }.filter { !$0.isEmpty }
        }
        exitNumbers = texts(.exitNumbers)
        branches = texts(.branches)
        toward = texts(.toward)
        names = texts(.names)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        func put(_ v: [String], _ k: CodingKeys) throws { if !v.isEmpty { try c.encode(v.map { Element(text: $0) }, forKey: k) } }
        try put(exitNumbers, .exitNumbers)
        try put(branches, .branches)
        try put(toward, .toward)
        try put(names, .names)
    }

    /// The exit number the banner shows ("12A"), nil when the sign has none.
    public var exitNumber: String? { exitNumbers.first }

    /// The toward names the banner shows ("Laval / Montréal"), branches when there is no toward; nil when empty.
    public var towardText: String? {
        let t = toward.isEmpty ? branches : toward
        return t.isEmpty ? nil : t.prefix(2).joined(separator: " / ")
    }
}

/// A stretch of a leg's shape `[begin, end)` with a value (speed limits: km/h, nil unknown; tunnels: none).
public struct NavStretch: Codable, Equatable, Hashable, Sendable {
    public var begin: Int
    public var end: Int
    public var kph: Double?

    public init(_ begin: Int, _ end: Int, kph: Double? = nil) { self.begin = begin; self.end = end; self.kph = kph }

    public init(from decoder: Decoder) throws {
        var a = try decoder.unkeyedContainer()
        begin = try a.decode(Int.self)
        end = try a.decode(Int.self)
        kph = a.isAtEnd ? nil : ((try? a.decodeIfPresent(Double.self)) ?? nil)
    }

    public func encode(to encoder: Encoder) throws {
        var a = encoder.unkeyedContainer()
        try a.encode(begin)
        try a.encode(end)
        if let kph { try a.encode(kph) }
    }
}

/// The way back to the route while off it with no connection (DESIGN N34).
public struct ReturnToRoute: Codable, Equatable, Hashable, Sendable {
    /// Degrees from north, from the vehicle to the nearest point of the route ahead.
    public var bearingDeg: Double
    /// Straight-line metres.
    public var distanceM: Double

    public init(bearingDeg: Double, distanceM: Double) { self.bearingDeg = bearingDeg; self.distanceM = distanceM }

    enum CodingKeys: String, CodingKey { case bearingDeg = "bearing_deg", distanceM = "distance_m" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bearingDeg = (try? c.decodeIfPresent(Double.self, forKey: .bearingDeg)) ?? nil ?? 0
        distanceM = (try? c.decodeIfPresent(Double.self, forKey: .distanceM)) ?? nil ?? 0
    }
}

/// An alternative of the first leg (DESIGN N35): drawn grey with its time against the route held, driven with
/// `NavController.chooseAlternative(index)` while it can be chosen.
public struct AlternativeRoute: Decodable, Equatable, Hashable, Sendable {
    public var index: Int
    public var timeS: Double
    public var lengthM: Double
    public var toll: Bool
    public var highway: Bool
    public var ferry: Bool
    /// Against the first leg of the route held (positive: slower / longer).
    public var deltaTimeS: Double
    public var deltaLengthM: Double
    public var shape: [LngLat]

    public init(index: Int, timeS: Double, lengthM: Double, toll: Bool = false, highway: Bool = false, ferry: Bool = false,
                deltaTimeS: Double, deltaLengthM: Double, shape: [LngLat]) {
        self.index = index; self.timeS = timeS; self.lengthM = lengthM; self.toll = toll; self.highway = highway
        self.ferry = ferry; self.deltaTimeS = deltaTimeS; self.deltaLengthM = deltaLengthM; self.shape = shape
    }

    enum CodingKeys: String, CodingKey {
        case index, timeS = "time_s", lengthM = "length_m", toll, highway, ferry, deltaTimeS = "delta_time_s"
        case deltaLengthM = "delta_length_m", shape
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func num(_ k: CodingKeys) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil ?? 0 }
        func flag(_ k: CodingKeys) -> Bool { (try? c.decodeIfPresent(Bool.self, forKey: k)) ?? nil ?? false }
        index = (try? c.decode(Int.self, forKey: .index)) ?? 0
        timeS = num(.timeS)
        lengthM = num(.lengthM)
        toll = flag(.toll)
        highway = flag(.highway)
        ferry = flag(.ferry)
        deltaTimeS = num(.deltaTimeS)
        deltaLengthM = num(.deltaLengthM)
        shape = (try? c.decodeIfPresent([LngLat].self, forKey: .shape)) ?? nil ?? []
    }

    /// The time difference in whole minutes, rounded (the "+N min" label).
    public var deltaMinutes: Int { Int((deltaTimeS / 60).rounded()) }
}

/// A free-drive match the core asks for (DESIGN N41, a `need_match` event): post `body` to
/// `POST /v1/navigation/free-drive` and answer with the same `id`.
public struct NeedMatch: Equatable, Sendable {
    public var id: UInt64
    public var body: JSONValue
    public init(id: UInt64, body: JSONValue) { self.id = id; self.body = body }
}

/// One anonymous speed sample (DESIGN N43): a snapped place, its time (ms, the fixes' clock), speed (m/s) and course.
public struct ProbeSample: Codable, Equatable, Hashable, Sendable {
    public var time: Int64
    public var lat: Double
    public var lng: Double
    public var speed: Double?
    public var course: Double?

    public init(time: Int64, lat: Double, lng: Double, speed: Double? = nil, course: Double? = nil) {
        self.time = time; self.lat = lat; self.lng = lng; self.speed = speed; self.course = course
    }
}

/// Over the speed limit (DESIGN N32), as the last `speeding` event said.
public struct Speeding: Equatable, Hashable, Sendable {
    public var limitKph: Double
    public var speedKph: Double
    public init(limitKph: Double, speedKph: Double) { self.limitKph = limitKph; self.speedKph = speedKph }
}

/// The kind of a speed camera (DESIGN N57).
public enum NavCameraKind: String, Codable, Equatable, Hashable, Sendable {
    /// A fixed speed camera.
    case speed
    /// Where an average speed check begins …
    case averageStart = "average_start"
    /// … and where it ends.
    case averageEnd = "average_end"
    /// A red-light camera.
    case redLight = "red_light"
}

/// A speed camera ahead (DESIGN N57): `NavProgress.camera` and `NavEvent.speedCameraAhead`.
public struct NavCamera: Codable, Equatable, Hashable, Sendable {
    public var kind: NavCameraKind
    /// The limit it enforces (km/h), nil when unknown.
    public var limitKph: Double?
    /// Along the route from the place (m).
    public var distanceM: Double

    public init(kind: NavCameraKind, limitKph: Double? = nil, distanceM: Double) {
        self.kind = kind; self.limitKph = limitKph; self.distanceM = distanceM
    }

    enum CodingKeys: String, CodingKey { case kind, limitKph = "limit_kph", distanceM = "distance_m" }
}

/// An average speed check the vehicle is in (DESIGN N57): `NavProgress.averageZone`.
public struct NavAverageZone: Codable, Equatable, Hashable, Sendable {
    /// The limit (km/h), nil when unknown.
    public var limitKph: Double?
    /// Along the route to its end (m), nil when its end is not on the route or road held.
    public var distanceLeftM: Double?

    public init(limitKph: Double? = nil, distanceLeftM: Double? = nil) { self.limitKph = limitKph; self.distanceLeftM = distanceLeftM }

    enum CodingKeys: String, CodingKey { case limitKph = "limit_kph", distanceLeftM = "distance_left_m" }
}

/// A stretch's live traffic (DESIGN N62): how freely it flows.
public enum NavCongestion: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case free, slow, heavy, closed

    /// The map's colour of a stretch (DESIGN N62).
    public var color: String {
        switch self {
        case .free: return "#34A853"
        case .slow: return "#F9AB00"
        case .heavy: return "#EA4335"
        case .closed: return "#7A0010"
        }
    }
}

/// One stretch of live traffic along a leg's shape (DESIGN N62): shape indices `begin`…`end`, its level, nil where the
/// answer has no data (not drawn).
public struct NavCongestionStretch: Codable, Equatable, Hashable, Sendable {
    public var begin: Int
    public var end: Int
    public var level: NavCongestion?

    public init(_ begin: Int, _ end: Int, _ level: NavCongestion?) { self.begin = begin; self.end = end; self.level = level }

    public init(from decoder: Decoder) throws {
        var a = try decoder.unkeyedContainer()
        begin = try a.decode(Int.self)
        end = try a.decode(Int.self)
        // An unknown level (a newer server's) is no data.
        level = a.isAtEnd ? nil : ((try? a.decodeIfPresent(String.self)) ?? nil).flatMap(NavCongestion.init(rawValue:))
    }

    public func encode(to encoder: Encoder) throws {
        var a = encoder.unkeyedContainer()
        try a.encode(begin)
        try a.encode(end)
        if let level { try a.encode(level.rawValue) } else { try a.encodeNil() }
    }
}

/// A traffic event on the route (DESIGN N62): an icon on the map, its card on a tap. `kind` is Superroute's
/// (`closure`, `incident`, `accident`, `works`, `roadworks`, `construction`, `condition`, …).
public struct NavTrafficEvent: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var kind: String
    public var severity: String?
    public var lat: Double
    public var lng: Double
    /// The point of the leg's shape nearest the event.
    public var shapeIndex: Int
    public var leg: Int
    public var title: String
    public var description: String?
    /// ISO 8601 times, either may be missing.
    public var startsAt: String?
    public var endsAt: String?
    /// The delay it causes (s), nil unknown.
    public var delayS: Double?

    public init(id: String, kind: String, severity: String? = nil, lat: Double, lng: Double, shapeIndex: Int = 0, leg: Int = 0,
                title: String, description: String? = nil, startsAt: String? = nil, endsAt: String? = nil, delayS: Double? = nil) {
        self.id = id; self.kind = kind; self.severity = severity; self.lat = lat; self.lng = lng; self.shapeIndex = shapeIndex
        self.leg = leg; self.title = title; self.description = description; self.startsAt = startsAt; self.endsAt = endsAt
        self.delayS = delayS
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, severity, lat, lng, shapeIndex = "shape_index", leg, title, description
        case startsAt = "starts_at", endsAt = "ends_at", delayS = "delay_s"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ((try? c.decode(Int64.self, forKey: .id)).map(String.init) ?? "")
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil ?? ""
        severity = (try? c.decodeIfPresent(String.self, forKey: .severity)) ?? nil
        lat = try c.decode(Double.self, forKey: .lat)
        lng = try c.decode(Double.self, forKey: .lng)
        shapeIndex = (try? c.decodeIfPresent(Int.self, forKey: .shapeIndex)) ?? nil ?? 0
        leg = (try? c.decodeIfPresent(Int.self, forKey: .leg)) ?? nil ?? 0
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil ?? ""
        description = (try? c.decodeIfPresent(String.self, forKey: .description)) ?? nil
        startsAt = (try? c.decodeIfPresent(String.self, forKey: .startsAt)) ?? nil
        endsAt = (try? c.decodeIfPresent(String.self, forKey: .endsAt)) ?? nil
        delayS = (try? c.decodeIfPresent(Double.self, forKey: .delayS)) ?? nil
    }
}

/// The traffic event next ahead on the route (DESIGN N63): `NavProgress.trafficAhead`.
public struct NavTrafficAhead: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var kind: String
    public var title: String
    /// Along the route from the place (m).
    public var distanceM: Double
    public var delayS: Double?

    public init(id: String, kind: String, title: String, distanceM: Double, delayS: Double? = nil) {
        self.id = id; self.kind = kind; self.title = title; self.distanceM = distanceM; self.delayS = delayS
    }

    enum CodingKeys: String, CodingKey { case id, kind, title, distanceM = "distance_m", delayS = "delay_s" }
}

/// A traffic event came within a threshold along the route (DESIGN N63, `NavEvent.trafficAhead`): 2000 m, then 500 m.
public struct NavTrafficAlert: Equatable, Hashable, Sendable {
    public var id: String
    public var kind: String
    public var title: String
    public var distanceM: Double
    public var delayS: Double?
    /// The threshold crossed (m): 2000 or 500.
    public var thresholdM: Double

    public init(id: String, kind: String, title: String, distanceM: Double, delayS: Double? = nil, thresholdM: Double) {
        self.id = id; self.kind = kind; self.title = title; self.distanceM = distanceM; self.delayS = delayS; self.thresholdM = thresholdM
    }
}

/// Roads to avoid (DESIGN N36), at start (`NavController.start(avoid:)`) and while guiding (`setAvoid`).
public enum NavAvoid: String, Codable, CaseIterable, Sendable {
    case tolls, highways, ferries, unpaved
}

/// The lanes for full cars the driver may use (DESIGN N100, `NavController.setLanes`); a part left nil is no choice and
/// is not sent (Superroute then uses the driver's saved choice, else the route's own options; the Open Platform none).
public struct NavLanes: Codable, Equatable, Hashable, Sendable {
    /// People in the car, 1–3 (3: three or more): from 2 a route may use carpool (HOV) lanes. For a car only.
    public var occupants: Int?
    /// Carpool lanes that charge a toll (HOT) may be used; never while tolls are avoided.
    public var hotLanes: Bool?

    public init(occupants: Int? = nil, hotLanes: Bool? = nil) { self.occupants = occupants; self.hotLanes = hotLanes }

    /// Nothing chosen.
    public var isEmpty: Bool { occupants == nil && hotLanes == nil }

    enum CodingKeys: String, CodingKey { case occupants, hotLanes = "hot_lanes" }
}

/// A lane for full cars (DESIGN N101): the people a car needs (2 or 3), and whether it charges a toll (HOT).
public struct NavHovLane: Codable, Equatable, Hashable, Sendable {
    public var people: Int
    public var toll: Bool

    public init(people: Int, toll: Bool = false) { self.people = people; self.toll = toll }
}

/// A run of shape segments on a lane for full cars (DESIGN N101): `[begin, end, {people, toll}]`.
public struct NavHovLaneStretch: Codable, Equatable, Hashable, Sendable {
    public var begin: Int
    public var end: Int
    public var lane: NavHovLane

    public init(_ begin: Int, _ end: Int, _ lane: NavHovLane) { self.begin = begin; self.end = end; self.lane = lane }

    public init(from decoder: Decoder) throws {
        var a = try decoder.unkeyedContainer()
        begin = try a.decode(Int.self)
        end = try a.decode(Int.self)
        lane = try a.decode(NavHovLane.self)
    }

    public func encode(to encoder: Encoder) throws {
        var a = encoder.unkeyedContainer()
        try a.encode(begin)
        try a.encode(end)
        try a.encode(lane)
    }
}

/// One motion sample (DESIGN N42): the turn rate about gravity's axis (°/s, positive counter-clockwise seen from
/// above) and the acceleration in the device's horizontal plane (m/s², gravity removed); `timeMs` on the fixes'
/// clock.
public struct MotionSample: Equatable, Sendable {
    public var timeMs: Int64
    public var yawRateDps: Double
    public var accelX: Double
    public var accelY: Double
    public init(timeMs: Int64, yawRateDps: Double, accelX: Double, accelY: Double) {
        self.timeMs = timeMs; self.yawRateDps = yawRateDps; self.accelX = accelX; self.accelY = accelY
    }
}
