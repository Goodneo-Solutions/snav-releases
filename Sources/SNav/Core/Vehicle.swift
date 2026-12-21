import Foundation

/// The vehicle a route is made for (DESIGN N84). As an option (`NavController.start(vehicle:)`) it goes to the Open
/// Platform as `open_body.vehicle`, its `costing` the request's (Superroute's driver route needs none: the server knows
/// the driver's vehicle); as the answer gave it, it comes back in `NavRoute.vehicle` and `NavProgress.vehicle`.
/// Figures in metres and tonnes; only the ones set are sent.
public struct NavVehicle: Codable, Equatable, Hashable, Sendable {
    /// `auto`, `truck`, `motorcycle`, `motor_scooter`, `bicycle` or `pedestrian` (another is not sent).
    public var costing: String?
    public var heightM: Double?
    public var widthM: Double?
    public var lengthM: Double?
    /// Gross weight (t).
    public var weightT: Double?
    public var axleLoadT: Double?
    public var axleCount: Int?
    /// Dangerous goods on board.
    public var hazmat: Bool?
    /// A bicycle's kind (sPath's `bicycle_type`: `Road`, `Hybrid`, `City`, `Cross`, `Mountain`).
    public var bicycleType: String?
    /// A bicycle's speed (km/h).
    public var cyclingSpeed: Double?

    /// The costings a vehicle may name (N84).
    public static let costings: Set<String> = ["auto", "truck", "motorcycle", "motor_scooter", "bicycle", "pedestrian"]

    public init(costing: String? = nil, heightM: Double? = nil, widthM: Double? = nil, lengthM: Double? = nil,
                weightT: Double? = nil, axleLoadT: Double? = nil, axleCount: Int? = nil, hazmat: Bool? = nil,
                bicycleType: String? = nil, cyclingSpeed: Double? = nil) {
        self.costing = costing; self.heightM = heightM; self.widthM = widthM; self.lengthM = lengthM
        self.weightT = weightT; self.axleLoadT = axleLoadT; self.axleCount = axleCount; self.hazmat = hazmat
        self.bicycleType = bicycleType; self.cyclingSpeed = cyclingSpeed
    }

    enum CodingKeys: String, CodingKey {
        case costing, heightM = "height_m", widthM = "width_m", lengthM = "length_m", weightT = "weight_t"
        case axleLoadT = "axle_load_t", axleCount = "axle_count", hazmat, bicycleType = "bicycle_type"
        case cyclingSpeed = "cycling_speed"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func num(_ k: CodingKeys) -> Double? { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil }
        costing = (try? c.decodeIfPresent(String.self, forKey: .costing)) ?? nil
        heightM = num(.heightM)
        widthM = num(.widthM)
        lengthM = num(.lengthM)
        weightT = num(.weightT)
        axleLoadT = num(.axleLoadT)
        axleCount = num(.axleCount).map { Int($0) }
        hazmat = (try? c.decodeIfPresent(Bool.self, forKey: .hazmat)) ?? nil
        bicycleType = (try? c.decodeIfPresent(String.self, forKey: .bicycleType)) ?? nil
        cyclingSpeed = num(.cyclingSpeed)
    }

    /// A bicycle or on foot (DESIGN N85): no speedometer, speed limit, cameras, lane strip or junction view.
    public static func isSlow(_ costing: String?) -> Bool { costing == "bicycle" || costing == "pedestrian" }
}

/// A stretch of a leg with limits for vehicles (DESIGN N87; sPath's NV22 `attributes.restrictions`):
/// `[begin, end, {max_height_m?, max_width_m?, max_length_m?, max_weight_t?, max_axle_load_t?, hazmat?, hgv?, exceeds?}]`.
public struct NavRestrictionStretch: Codable, Equatable, Sendable {
    public var begin: Int
    public var end: Int
    /// The facts as sPath gave them.
    public var facts: JSONValue
    /// The route's vehicle may not take it (sPath's `exceeds`): drawn orange on the route line (N88).
    public var exceeds: Bool { facts["exceeds"]?.boolValue == true }

    public init(_ begin: Int, _ end: Int, facts: JSONValue) { self.begin = begin; self.end = end; self.facts = facts }

    public init(from decoder: Decoder) throws {
        var a = try decoder.unkeyedContainer()
        begin = Int(try a.decode(Double.self))
        end = Int(try a.decode(Double.self))
        facts = a.isAtEnd ? .object([:]) : ((try? a.decode(JSONValue.self)) ?? .object([:]))
    }

    /// `[begin, end, facts]`, as the core writes it.
    public func encode(to encoder: Encoder) throws {
        var a = encoder.unkeyedContainer()
        try a.encode(begin)
        try a.encode(end)
        try a.encode(facts)
    }
}

/// The next stretch with a limit for vehicles within 2 km along the route (DESIGN N87): `NavProgress.restrictionAhead`.
public struct NavRestrictionAhead: Codable, Equatable, Sendable {
    /// The limits as sPath gave them, without `exceeds`.
    public var limits: JSONValue
    /// The vehicle may not take it.
    public var exceeds: Bool
    /// Along the route from the place (m); 0 inside it.
    public var distanceM: Double
    /// The limit the sign and the line are about: `height`, `width`, `length`, `weight`, `axle_load`, `hazmat`, `hgv`.
    public var kind: String
    /// Its figure (m for height, width and length; t for weight and axle load); nil for `hazmat` and `hgv`.
    public var value: Double?

    public init(limits: JSONValue = .object([:]), exceeds: Bool, distanceM: Double, kind: String, value: Double? = nil) {
        self.limits = limits; self.exceeds = exceeds; self.distanceM = distanceM; self.kind = kind; self.value = value
    }

    enum CodingKeys: String, CodingKey { case limits, exceeds, distanceM = "distance_m", kind, value }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        limits = (try? c.decodeIfPresent(JSONValue.self, forKey: .limits)) ?? nil ?? .object([:])
        exceeds = (try? c.decodeIfPresent(Bool.self, forKey: .exceeds)) ?? nil ?? false
        distanceM = (try? c.decodeIfPresent(Double.self, forKey: .distanceM)) ?? nil ?? 0
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil ?? "hgv"
        value = (try? c.decodeIfPresent(Double.self, forKey: .value)) ?? nil
    }

    /// As the core writes it.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(limits, forKey: .limits)
        try c.encode(exceeds, forKey: .exceeds)
        try c.encode(distanceM, forKey: .distanceM)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(value, forKey: .value)
    }
}

/// A stretch the vehicle exceeds came within 1000 m, then 300 m (DESIGN N87, `NavEvent.restrictionAhead`): once each.
/// `SNavSpeaker` says its line (`SNavTexts.restrictionLine`).
public struct NavRestrictionAlert: Encodable, Equatable, Sendable {
    public var restriction: NavRestrictionAhead
    /// The threshold crossed (m): 1000 or 300.
    public var thresholdM: Double

    public init(restriction: NavRestrictionAhead, thresholdM: Double) { self.restriction = restriction; self.thresholdM = thresholdM }

    private enum K: String, CodingKey { case thresholdM = "threshold_m" }

    /// As the core's event writes it: the restriction's keys and `threshold_m`.
    public func encode(to encoder: Encoder) throws {
        try restriction.encode(to: encoder)
        var c = encoder.container(keyedBy: K.self)
        try c.encode(thresholdM, forKey: .thresholdM)
    }
}
