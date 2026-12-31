import Foundation

// The values sNav's Rust core hands over (docs/DESIGN.md §6): read from its events' JSON, never computed here.

private extension KeyedDecodingContainer {
    /// A number the core may write as null (NaN) or leave out: 0 then.
    func num(_ k: Key) throws -> Double { (try? decodeIfPresent(Double.self, forKey: k)) ?? 0 }
    func int(_ k: Key) throws -> Int { (try? decodeIfPresent(Int.self, forKey: k)) ?? 0 }
}

/// A place: longitude and latitude in degrees.
public struct LngLat: Codable, Equatable, Hashable, Sendable {
    public var lng: Double
    public var lat: Double
    public init(_ lng: Double, _ lat: Double) { self.lng = lng; self.lat = lat }
    public init(lng: Double, lat: Double) { self.lng = lng; self.lat = lat }

    enum CodingKeys: String, CodingKey { case lng, lat }

    /// `{"lng", "lat"}` or `[lng, lat]` (the core writes shapes as pairs).
    public init(from decoder: Decoder) throws {
        if var a = try? decoder.unkeyedContainer() {
            lng = try a.decode(Double.self)
            lat = try a.decode(Double.self)
        } else {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            lng = try c.decode(Double.self, forKey: .lng)
            lat = try c.decode(Double.self, forKey: .lat)
        }
    }
}

/// A position fix from the device (or a replayed trace).
public struct NavFix: Equatable, Sendable {
    public var at: LngLat
    /// Metres per second, degrees from north and metres, when known.
    public var speed: Double?
    public var course: Double?
    public var accuracy: Double?
    /// Milliseconds: since the epoch, or a replay's own clock.
    public var time: Int64

    public init(_ at: LngLat, speed: Double? = nil, course: Double? = nil, accuracy: Double? = nil, time: Int64) {
        self.at = at; self.speed = speed; self.course = course; self.accuracy = accuracy; self.time = time
    }
}

#if canImport(CoreLocation)
import CoreLocation

public extension NavFix {
    /// A fix from Core Location (negative speed, course and accuracy are not known).
    init(_ location: CLLocation) {
        self.init(LngLat(location.coordinate.longitude, location.coordinate.latitude),
                  speed: location.speed >= 0 ? location.speed : nil,
                  course: location.course >= 0 ? location.course : nil,
                  accuracy: location.horizontalAccuracy >= 0 ? location.horizontalAccuracy : nil,
                  time: Int64(location.timestamp.timeIntervalSince1970 * 1000))
    }
}
#endif

/// Where a stop's approach on foot begins (DESIGN N48): the parking point the leg ends at.
public struct NavPortal: Equatable, Hashable, Sendable {
    public var at: LngLat
    public var radiusM: Double?
    /// The side of the road, as Superroute names it.
    public var side: String?
    public init(_ at: LngLat, radiusM: Double? = nil, side: String? = nil) { self.at = at; self.radiusM = radiusM; self.side = side }

    init?(_ j: JSONValue?) {
        guard let lat = j?["lat"]?.doubleValue, let lng = j?["lng"]?.doubleValue else { return nil }
        at = LngLat(lng, lat)
        radiusM = j?["radius_m"]?.doubleValue
        side = j?["side"]?.stringValue
    }
}

/// A stop's approach on foot (DESIGN N48), as Superroute's route answer gave it for a stop whose address has an indoor
/// site: the leg ends at `portal` (the parking point), the driver walks on. sNav draws and speaks nothing of it; the
/// app continues with what it has. `raw` is the answer's object untouched (keys a later Superroute adds are there).
public struct NavStopApproach: Equatable, Hashable, Sendable {
    public var portal: NavPortal?
    /// The walk from the parking point to the delivery point, one way: seconds and metres.
    public var walkS: Double?
    public var walkM: Double?
    /// The walk back to the parking point (seconds); nil when the answer gave none (an older Superroute).
    public var walkBackS: Double?
    public var site: String?
    /// Ids given as numbers are read as text.
    public var deliveryPointId: String?
    public var buildingId: String?
    /// The building has door codes the driver may ask for.
    public var doorCodes: Bool
    public var raw: JSONValue

    /// Reads Superroute's object; nil when `raw` is not an object.
    public init?(raw: JSONValue?) {
        guard let raw, case .object = raw else { return nil }
        func text(_ v: JSONValue?) -> String? {
            switch v {
            case .string(let s)?: return s
            case .number(let n)?: return n.rounded() == n && abs(n) < 9.0e15 ? String(Int64(n)) : String(n)
            default: return nil
            }
        }
        self.raw = raw
        portal = NavPortal(raw["portal"])
        walkS = raw["walk_s"]?.doubleValue
        walkM = raw["walk_m"]?.doubleValue
        walkBackS = raw["walk_back_s"]?.doubleValue
        site = text(raw["site"])
        deliveryPointId = text(raw["delivery_point_id"])
        buildingId = text(raw["building_id"])
        doorCodes = raw["door_codes"]?.boolValue == true
    }
}

/// A stop to drive to; from Superroute's run, with its orders.
public struct NavStop: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var at: LngLat
    public var orderIds: [Int64]
    public var stopNumber: Int?
    /// The run's end (its end address), not a stop with orders.
    public var isEnd: Bool
    /// This stop's approach distance in metres, instead of `NavOptions.approachM` (DESIGN N24).
    public var approachM: Double?
    /// This stop's arrival distance in metres, instead of `NavOptions.arriveM` (DESIGN N24).
    public var arriveM: Double?
    /// The stop's state as the core last gave it (`NavController.stopsLeft` carries it; DESIGN N25); never sent.
    public var state: StopState?
    /// The stop's approach on foot (N48), when Superroute's answer gave one; nil otherwise.
    public var approach: NavStopApproach?
    /// Anything else Superroute's answer gave under the stop's `extra`, untouched (N48); empty when none.
    public var extra: [String: JSONValue] = [:]
    /// The side of the road the stop lies on (DESIGN N79; Superroute's DN15): "left" / "right", nil when not known.
    public var side: String?
    /// How precise the stop's point is (Superroute's DN15 `point`: "precise" / "approximate"), kept untouched.
    public var point: String?

    public init(_ id: String, _ at: LngLat, orderIds: [Int64] = [], stopNumber: Int? = nil, isEnd: Bool = false,
                approachM: Double? = nil, arriveM: Double? = nil, approach: NavStopApproach? = nil, extra: [String: JSONValue] = [:],
                side: String? = nil, point: String? = nil) {
        self.id = id; self.at = at; self.orderIds = orderIds; self.stopNumber = stopNumber; self.isEnd = isEnd
        self.approachM = approachM; self.arriveM = arriveM; self.approach = approach; self.extra = extra
        self.side = side; self.point = point
    }

    enum CodingKeys: String, CodingKey {
        case id, at, orderIds = "order_ids", stopNumber = "stop_number", isEnd = "is_end"
        case approachM = "approach_m", arriveM = "arrive_m", state, approach, extra, side, point
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decode(String.self, forKey: .id) { id = s } else { id = String(try c.decode(Int64.self, forKey: .id)) }
        at = try c.decode(LngLat.self, forKey: .at)
        orderIds = (try? c.decodeIfPresent([Int64].self, forKey: .orderIds)) ?? []
        stopNumber = try? c.decodeIfPresent(Int.self, forKey: .stopNumber)
        isEnd = (try? c.decodeIfPresent(Bool.self, forKey: .isEnd)) ?? false
        approachM = try? c.decodeIfPresent(Double.self, forKey: .approachM)
        arriveM = try? c.decodeIfPresent(Double.self, forKey: .arriveM)
        state = try? c.decodeIfPresent(StopState.self, forKey: .state)
        approach = NavStopApproach(raw: try? c.decodeIfPresent(JSONValue.self, forKey: .approach))
        extra = (try? c.decodeIfPresent([String: JSONValue].self, forKey: .extra)) ?? [:]
        side = (try? c.decodeIfPresent(String.self, forKey: .side)) ?? nil
        point = (try? c.decodeIfPresent(String.self, forKey: .point)) ?? nil
    }

    /// The stop as the core reads it: the distances, the approach and `extra` only when set, the state never.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(at, forKey: .at)
        try c.encode(orderIds, forKey: .orderIds)
        try c.encodeIfPresent(stopNumber, forKey: .stopNumber)
        try c.encode(isEnd, forKey: .isEnd)
        try c.encodeIfPresent(approachM, forKey: .approachM)
        try c.encodeIfPresent(arriveM, forKey: .arriveM)
        try c.encodeIfPresent(approach?.raw, forKey: .approach)
        if !extra.isEmpty { try c.encode(extra, forKey: .extra) }
        try c.encodeIfPresent(side, forKey: .side)
        try c.encodeIfPresent(point, forKey: .point)
    }

    /// The same stop without its state (states change; the stop does not).
    var plain: NavStop { var s = self; s.state = nil; return s }
}

/// Where a stop is in continuous mode (DESIGN N25). With continuous mode off a stop reached is `done` at once.
public enum StopState: String, Codable, Sendable {
    case pending, approaching, awaiting, done, skipped

    /// Done or skipped: no longer driven to.
    public var isFinished: Bool { self == .done || self == .skipped }
}

/// A stop's id and state (progress `stop_states`, `NavController.stopStates()`).
public struct StopStatus: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var state: StopState
    public init(id: String, state: StopState) { self.id = id; self.state = state }

    enum CodingKeys: String, CodingKey { case id, state }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decode(String.self, forKey: .id) { id = s } else { id = String(try c.decode(Int64.self, forKey: .id)) }
        state = try c.decode(StopState.self, forKey: .state)
    }
}

/// A stop coming near (DESIGN N24): the distance left along the route fell to its approach distance.
public struct StopApproach: Equatable, Sendable {
    public var leg: Int
    public var stop: NavStop
    public var distanceM: Double
    public init(leg: Int, stop: NavStop, distanceM: Double) { self.leg = leg; self.stop = stop; self.distanceM = distanceM }
}

/// The vehicle went farther than `leftM` from a stop still awaiting the app (DESIGN N26); the stop stays the target.
public struct StopLeftUnfinished: Equatable, Sendable {
    public var stop: NavStop
    /// Straight-line metres from the vehicle to the stop.
    public var distanceM: Double
    public init(stop: NavStop, distanceM: Double) { self.stop = stop; self.distanceM = distanceM }
}

/// sPath's maneuver types that end a leg.
public let destinationManeuverTypes: Set<Int> = [4, 5, 6]

public struct NavManeuver: Decodable, Equatable, Sendable {
    public var type: Int
    public var instruction: String
    public var verbalAlert: String?
    public var verbalPre: String?
    public var verbalPost: String?
    public var verbalSuccinct: String?
    public var beginShapeIndex: Int
    public var endShapeIndex: Int
    public var lengthM: Double
    public var timeS: Double
    public var streetNames: [String]
    public var bearingAfter: Double?
    /// The road's bearing into the maneuver (DESIGN N82: a roundabout's way in); nil when sPath gave none.
    public var bearingBefore: Double?
    /// The exit to take on a roundabout (N82: sPath's `roundabout_exit_count`, 1 the first); nil otherwise.
    public var roundaboutExitCount: Int?
    /// sPath's lanes at the maneuver (DESIGN N31), nil when the answer has none.
    public var lanes: [NavLane]?
    /// sPath's sign at the maneuver: exit number, branch, toward, name (N31); nil when the answer has none.
    public var sign: NavSign?

    public var isDestination: Bool { destinationManeuverTypes.contains(type) }
    /// A ramp, an exit, a fork, a merge (types 17–25) or a roundabout's entry (26): a junction (DESIGN N81).
    public var isJunction: Bool { (17...26).contains(type) }

    enum CodingKeys: String, CodingKey {
        case type, instruction, verbalAlert = "verbal_alert", verbalPre = "verbal_pre", verbalPost = "verbal_post"
        case verbalSuccinct = "verbal_succinct", beginShapeIndex = "begin_shape_index", endShapeIndex = "end_shape_index"
        case lengthM = "length_m", timeS = "time_s", streetNames = "street_names", bearingAfter = "bearing_after"
        case lanes, sign, bearingBefore = "bearing_before", roundaboutExitCount = "roundabout_exit_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.int(.type)
        instruction = (try? c.decodeIfPresent(String.self, forKey: .instruction)) ?? ""
        verbalAlert = try? c.decodeIfPresent(String.self, forKey: .verbalAlert)
        verbalPre = try? c.decodeIfPresent(String.self, forKey: .verbalPre)
        verbalPost = try? c.decodeIfPresent(String.self, forKey: .verbalPost)
        verbalSuccinct = try? c.decodeIfPresent(String.self, forKey: .verbalSuccinct)
        beginShapeIndex = try c.int(.beginShapeIndex)
        endShapeIndex = try c.int(.endShapeIndex)
        lengthM = try c.num(.lengthM)
        timeS = try c.num(.timeS)
        streetNames = (try? c.decodeIfPresent([String].self, forKey: .streetNames)) ?? []
        bearingAfter = try? c.decodeIfPresent(Double.self, forKey: .bearingAfter)
        bearingBefore = (try? c.decodeIfPresent(Double.self, forKey: .bearingBefore)) ?? nil
        roundaboutExitCount = ((try? c.decodeIfPresent(Double.self, forKey: .roundaboutExitCount)) ?? nil).map { Int($0) }
        lanes = try? c.decodeIfPresent([NavLane].self, forKey: .lanes)
        sign = try? c.decodeIfPresent(NavSign.self, forKey: .sign)
    }
}

/// One leg: from one stop to the next.
public struct NavLeg: Decodable, Equatable, Sendable {
    public var shape: [LngLat]
    /// Metres from the leg's start to each shape point (the core's).
    public var cum: [Double]
    public var maneuvers: [NavManeuver]
    public var lengthM: Double
    public var timeS: Double
    /// Speed limits along the shape (DESIGN N32): stretches of shape indices with km/h, nil where unknown; empty when
    /// the answer has none.
    public var speedLimits: [NavStretch] = []
    /// Tunnels along the shape (N33): stretches of shape indices.
    public var tunnels: [NavStretch] = []
    /// Live traffic along the shape (DESIGN N62): stretches with their level, nil where unknown; empty when the answer
    /// has none, live traffic is off (`NavOptions.trafficOnRoute`) or the client keeps it from drivers.
    public var congestion: [NavCongestionStretch] = []
    /// The traffic events on this leg (N62), in shape order; empty as `congestion`.
    public var trafficEvents: [NavTrafficEvent] = []
    /// The side of the road the leg's stop lies on (DESIGN N79): "left" / "right", nil when unknown.
    public var arrivalSide: String?
    /// The stretches with limits for vehicles (DESIGN N87, N88), as sPath gave them; empty when the answer has none.
    public var restrictions: [NavRestrictionStretch] = []
    /// The stretches on lanes for full cars (DESIGN N101); empty when the leg uses none.
    public var hovLanes: [NavHovLaneStretch] = []

    public var shapeM: Double { cum.last ?? 0 }

    enum CodingKeys: String, CodingKey { case shape, cum, maneuvers, lengthM = "length_m", timeS = "time_s", speedLimits = "speed_limits", tunnels
        case congestion, trafficEvents = "traffic_events", arrivalSide = "arrival_side", restrictions, hovLanes = "hov_lanes"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shape = try c.decode([LngLat].self, forKey: .shape)
        cum = (try? c.decodeIfPresent([Double].self, forKey: .cum)) ?? []
        maneuvers = (try? c.decodeIfPresent([NavManeuver].self, forKey: .maneuvers)) ?? []
        lengthM = try c.num(.lengthM)
        timeS = try c.num(.timeS)
        speedLimits = (try? c.decodeIfPresent([NavStretch].self, forKey: .speedLimits)) ?? []
        tunnels = (try? c.decodeIfPresent([NavStretch].self, forKey: .tunnels)) ?? []
        congestion = ((try? c.decodeIfPresent([NavCongestionStretch].self, forKey: .congestion)) ?? nil) ?? []
        trafficEvents = ((try? c.decodeIfPresent([NavTrafficEvent].self, forKey: .trafficEvents)) ?? nil) ?? []
        arrivalSide = (try? c.decodeIfPresent(String.self, forKey: .arrivalSide)) ?? nil
        restrictions = ((try? c.decodeIfPresent([NavRestrictionStretch].self, forKey: .restrictions)) ?? nil) ?? []
        hovLanes = ((try? c.decodeIfPresent([NavHovLaneStretch].self, forKey: .hovLanes)) ?? nil) ?? []
    }
}

/// A whole run as the core holds it.
public struct NavRoute: Decodable, Equatable, Sendable {
    public var legs: [NavLeg]
    public var lengthM: Double
    public var timeS: Double
    /// `trip.traffic` (sPath): whether live traffic was used, and its snapshot.
    public var traffic: [String: JSONValue]?
    public var language: String
    /// The stop each leg ends at, when the router named them (Superroute's run, the Open Platform's stops).
    public var stops: [NavStop]
    /// The answer's `driver_traffic` (DESIGN N61): false when the client keeps live traffic from its drivers (the route
    /// then carries none, and the app may hide its setting); nil when the answer does not say.
    public var driverTraffic: Bool?
    /// The vehicle the route was made for (DESIGN N84), as the answer gave it; nil when it gave none.
    public var vehicle: NavVehicle?

    /// The stretches of the route the vehicle may not take (DESIGN N88: `exceeds`).
    public var restrictedStretches: Int { legs.reduce(0) { $0 + $1.restrictions.filter(\.exceeds).count } }

    public var trafficSnapshot: String? { traffic?["snapshot"]?.stringValue }
    public var usedLiveTraffic: Bool { traffic?["used"]?.boolValue == true }

    enum CodingKeys: String, CodingKey { case legs, lengthM = "length_m", timeS = "time_s", traffic, language, stops, driverTraffic = "driver_traffic", vehicle }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        legs = try c.decode([NavLeg].self, forKey: .legs)
        lengthM = try c.num(.lengthM)
        timeS = try c.num(.timeS)
        traffic = try? c.decodeIfPresent([String: JSONValue].self, forKey: .traffic)
        language = (try? c.decodeIfPresent(String.self, forKey: .language)) ?? "en-US"
        stops = (try? c.decodeIfPresent([NavStop].self, forKey: .stops)) ?? []
        driverTraffic = (try? c.decodeIfPresent(Bool.self, forKey: .driverTraffic)) ?? nil
        vehicle = (try? c.decodeIfPresent(NavVehicle.self, forKey: .vehicle)) ?? nil
    }
}

/// Where a fix lies on a leg.
public struct Snapped: Decodable, Equatable, Sendable {
    public var seg: Int
    public var alongM: Double
    public var point: LngLat
    public var bearing: Double
    public var offM: Double
    public var against: Bool

    enum CodingKeys: String, CodingKey { case seg, alongM = "along_m", point, bearing, offM = "off_m", against }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seg = try c.int(.seg)
        alongM = try c.num(.alongM)
        point = try c.decode(LngLat.self, forKey: .point)
        bearing = try c.num(.bearing)
        offM = try c.num(.offM)
        against = (try? c.decodeIfPresent(Bool.self, forKey: .against)) ?? false
    }
}

/// Where the driver is in the run (DESIGN N4).
public struct NavProgress: Decodable, Equatable, Sendable {
    public var leg: Int
    public var maneuver: Int
    public var alongLegM: Double
    public var toNextManeuverM: Double
    public var legLeftM: Double
    public var legLeftS: Double
    public var runLeftM: Double
    public var runLeftS: Double
    /// Seconds from now to each stop still ahead.
    public var stopEtasS: [Double]
    public var snapped: Snapped
    /// The state of each stop still ahead, in the order of `stopEtasS` (DESIGN N25).
    public var stopStates: [StopStatus]
    /// The next maneuver's lanes and sign (N31), nil when it has none.
    public var lanes: [NavLane]?
    public var sign: NavSign?
    /// The speed limit at the place (km/h, N32), nil when unknown.
    public var speedLimitKph: Double?
    /// A place estimated without a usable fix (N33: a tunnel, a lost position).
    public var estimated = false
    /// Off the route with no connection (N34): the way back to the route.
    public var returnToRoute: ReturnToRoute?
    /// The road's name at the place (free drive, N41).
    public var roadName: String?
    /// A long straight stretch (N49, only with `NavOptions.power` saving): the next maneuver is far, the vehicle moves,
    /// the route is held. The map draws less often; an app may slow its own work too.
    public var calm = false
    /// The next speed camera within `NavOptions.cameraWarnM` along the route or road ahead (N57; only with speed
    /// cameras on), nil when there is none.
    public var camera: NavCamera?
    /// Inside an average speed check (N57): its limit and the distance to its end; nil outside one.
    public var averageZone: NavAverageZone?
    /// The traffic event next ahead on the route (DESIGN N63; only with live traffic on), nil when there is none.
    public var trafficAhead: NavTrafficAhead?
    /// The side of the road the current leg's stop lies on (DESIGN N79): "left" / "right", nil when unknown.
    public var arrivalSide: String?
    /// The next maneuver is a junction the views zoom in on (DESIGN N81), as the core marks it.
    public var junction = false
    /// The route's vehicle as the answer gave it (DESIGN N84); nil when it gave none.
    public var vehicle: NavVehicle?
    /// The costing in force (N84, N85): the route's `vehicle.costing`, else the one the request was made with; empty
    /// when the core gave none (free drive).
    public var costing = ""
    /// The next stretch with a limit for vehicles within 2 km along the route (DESIGN N87); nil when none.
    public var restrictionAhead: NavRestrictionAhead?
    /// The lane for full cars the route is on here (DESIGN N101); nil on an ordinary road.
    public var hovLane: NavHovLane?

    /// A bicycle or on foot (DESIGN N85).
    public var slowCosting: Bool { NavVehicle.isSlow(costing) }

    enum CodingKeys: String, CodingKey {
        case leg, maneuver, alongLegM = "along_leg_m", toNextManeuverM = "to_next_maneuver_m", legLeftM = "leg_left_m"
        case legLeftS = "leg_left_s", runLeftM = "run_left_m", runLeftS = "run_left_s", stopEtasS = "stop_etas_s", snapped
        case stopStates = "stop_states", lanes, sign, speedLimitKph = "speed_limit_kph", estimated
        case returnToRoute = "return_to_route", roadName = "road_name", calm
        case camera, averageZone = "average_zone", trafficAhead = "traffic_ahead"
        case arrivalSide = "arrival_side", junction, vehicle, costing, restrictionAhead = "restriction_ahead", hovLane = "hov_lane"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        leg = try c.int(.leg)
        maneuver = try c.int(.maneuver)
        alongLegM = try c.num(.alongLegM)
        toNextManeuverM = try c.num(.toNextManeuverM)
        legLeftM = try c.num(.legLeftM)
        legLeftS = try c.num(.legLeftS)
        runLeftM = try c.num(.runLeftM)
        runLeftS = try c.num(.runLeftS)
        stopEtasS = ((try? c.decodeIfPresent([Double?].self, forKey: .stopEtasS)) ?? []).map { $0 ?? 0 }
        snapped = try c.decode(Snapped.self, forKey: .snapped)
        stopStates = (try? c.decodeIfPresent([StopStatus].self, forKey: .stopStates)) ?? []
        lanes = try? c.decodeIfPresent([NavLane].self, forKey: .lanes)
        sign = try? c.decodeIfPresent(NavSign.self, forKey: .sign)
        speedLimitKph = (try? c.decodeIfPresent(Double.self, forKey: .speedLimitKph)) ?? nil
        estimated = (try? c.decodeIfPresent(Bool.self, forKey: .estimated)) ?? false
        returnToRoute = try? c.decodeIfPresent(ReturnToRoute.self, forKey: .returnToRoute)
        roadName = try? c.decodeIfPresent(String.self, forKey: .roadName)
        calm = (try? c.decodeIfPresent(Bool.self, forKey: .calm)) ?? false
        camera = (try? c.decodeIfPresent(NavCamera.self, forKey: .camera)) ?? nil
        averageZone = (try? c.decodeIfPresent(NavAverageZone.self, forKey: .averageZone)) ?? nil
        trafficAhead = (try? c.decodeIfPresent(NavTrafficAhead.self, forKey: .trafficAhead)) ?? nil
        arrivalSide = (try? c.decodeIfPresent(String.self, forKey: .arrivalSide)) ?? nil
        junction = (try? c.decodeIfPresent(Bool.self, forKey: .junction)) ?? false
        vehicle = (try? c.decodeIfPresent(NavVehicle.self, forKey: .vehicle)) ?? nil
        costing = ((try? c.decodeIfPresent(String.self, forKey: .costing)) ?? nil) ?? ""
        restrictionAhead = (try? c.decodeIfPresent(NavRestrictionAhead.self, forKey: .restrictionAhead)) ?? nil
        hovLane = (try? c.decodeIfPresent(NavHovLane.self, forKey: .hovLane)) ?? nil
    }
}

public enum AnnouncementKind: String, Codable, Sendable { case alert, pre, post }

/// A text to speak (DESIGN N6): sPath's, in the route's language.
public struct Announcement: Decodable, Equatable, Sendable {
    public var text: String
    public var kind: AnnouncementKind
    public var leg: Int
    public var maneuver: Int
    /// Said after the line being said instead of cutting it (DESIGN N77): set by the core on the lines of Superroute's
    /// back office (`say`, `restart`'s and `end`'s texts, N75).
    public var queue: Bool

    public init(text: String, kind: AnnouncementKind, leg: Int, maneuver: Int, queue: Bool = false) {
        self.text = text; self.kind = kind; self.leg = leg; self.maneuver = maneuver; self.queue = queue
    }

    enum CodingKeys: String, CodingKey { case text, kind, leg, maneuver, queue }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        kind = try c.decode(AnnouncementKind.self, forKey: .kind)
        leg = try c.decode(Int.self, forKey: .leg)
        maneuver = try c.decode(Int.self, forKey: .maneuver)
        queue = try c.decodeIfPresent(Bool.self, forKey: .queue) ?? false
    }
}

public enum NavState: String, Codable, Sendable {
    case idle, loading, guiding, rerouting, arrived, failed
    /// Free drive (DESIGN N41): no route, the road ahead followed.
    case freeDrive = "free_drive"
}

/// Why a new route was taken.
public enum RerouteReason: String, Codable, Sendable {
    case offRoute = "off_route"
    case stopsChanged = "stops_changed"
    case traffic
    /// An alternative chosen (N35).
    case alternative
    /// The roads to avoid changed (N36).
    case optionsChanged = "options_changed"
}

/// What a route request is for.
public enum RoutePurpose: String, Codable, Sendable {
    case start
    case reroute
    case trafficCheck = "traffic_check"
}

/// A faster route found with live traffic (DESIGN N9), offered or taken.
public struct FasterRoute: Equatable, Sendable {
    public var savesS: Double
    public var taken: Bool
    public var timeS: Double
    public var lengthM: Double
    public init(savesS: Double, taken: Bool, timeS: Double = 0, lengthM: Double = 0) {
        self.savesS = savesS; self.taken = taken; self.timeS = timeS; self.lengthM = lengthM
    }
}

/// A route the core asks the platform layer to fetch (a `need_route` event). Answer it with the same `id`.
public struct NeedRoute: Equatable, Sendable {
    public var id: UInt64
    public var purpose: RoutePurpose
    public var reason: RerouteReason?
    /// The body of Superroute's `POST /v1/driver/routes/{routeId}/navigation` (DESIGN §4).
    public var superrouteBody: JSONValue
    /// The body of the Open Platform's `POST /v1/navigation/route` (DESIGN N17).
    public var openBody: JSONValue
    /// The body of sPath's own `/route`, for tools and tests (never an app: sPath has no authentication).
    public var spathBody: JSONValue

    public init(id: UInt64, purpose: RoutePurpose, reason: RerouteReason? = nil, superrouteBody: JSONValue, openBody: JSONValue = .null, spathBody: JSONValue = .null) {
        self.id = id; self.purpose = purpose; self.reason = reason
        self.superrouteBody = superrouteBody; self.openBody = openBody; self.spathBody = spathBody
    }
}

/// How much the navigation may spend to look smooth (DESIGN N49).
public enum NavPower: String, Codable, Sendable {
    /// As always: every place drawn.
    case full
    /// A calmer map on long straight stretches (`NavProgress.calm`).
    case saving
}

/// The thresholds of DESIGN N5–N7 and N9, as the core reads them (snake_case keys).
public struct NavOptions: Encodable, Equatable, Sendable {
    public var offRouteM: Double = 40
    public var offRouteFixes: Int = 3
    public var offRouteMs: Int64 = 5000
    public var againstSpeed: Double = 3
    public var rerouteGapMs: Int64 = 10000
    public var preSeconds: Double = 12
    public var preMinM: Double = 60
    public var alertSeconds: Double = 60
    public var alertMinM: Double = 400
    public var postMinM: Double = 1000
    public var arriveM: Double = 50
    public var arriveSpeed: Double = 2
    public var arriveMs: Int64 = 3000
    public var trafficCheckMs: Int64 = 180_000
    public var fasterByS: Double = 180
    public var fasterShare: Double = 0.10
    /// Take a faster route at once instead of offering it.
    public var autoTrafficReroute = false
    /// Ask the Open Platform for live traffic (`open_body.traffic`, N19); Superroute's driver route follows the
    /// client's own switch.
    public var liveTraffic = true
    /// Continuous mode (DESIGN N23, N25): a stop reached waits for the app (`completeStop`, `skipStop`) before
    /// guidance goes on. Off (the default), arrival goes on to the next stop by itself, as before.
    public var continuous = false
    /// Approach (N24): the distance left along the route to a stop at which it is near (m); a stop's own `approachM`
    /// wins.
    public var approachM: Double = 300
    /// Left unfinished (N26): farther than this from a stop still awaiting the app (m).
    public var leftM: Double = 150
    /// Speeding (N32): over the limit by more than this (km/h) …
    public var speedingMarginKph: Double = 5
    /// … for this long (ms).
    public var speedingAfterMs: Int64 = 3000
    /// Lost positions (N33): no usable fix for this long (ms) …
    public var lostAfterMs: Int64 = 2000
    /// … a fix being usable at this accuracy or better (m);
    public var lostAccuracyM: Double = 50
    /// the estimate slowing to 0 over this long (ms) outside tunnels, never farther than `lostMaxM` (m).
    public var lostDecayMs: Int64 = 30_000
    public var lostMaxM: Double = 2000
    /// Alternatives (N35) can be chosen until this far along the first leg (m) or this long after they came (ms).
    public var alternativesWindowM: Double = 300
    public var alternativesWindowMs: Int64 = 30_000
    /// Sensor fusion (N42): pass the device's motion samples (none on macOS).
    public var motion = true
    /// How often the motion sensors are read (Hz).
    public var motionRateHz: Double = 20
    /// Anonymous speed probes (N43); the server's answer (`probes`) replaces it once given.
    public var shareSpeeds = false
    /// Progress reports to Superroute (N47): one every this long (ms) while guiding one of its routes.
    public var reportEveryMs: Int64 = 60_000
    /// Power (N49). With `.saving` the progress is `calm` once, for `calmAfterMs`, the next maneuver has been farther
    /// than `calmManeuverM` (m) and the speed over `calmSpeed` (m/s) on the route.
    public var power: NavPower = .full
    public var calmManeuverM: Double = 1000
    public var calmSpeed: Double = 8
    public var calmAfterMs: Int64 = 5000
    /// Speed cameras (N57, N58): off by default — no `camera` / `averageZone` in the progress and no camera events.
    /// `NavController.setSpeedCameras(_:)` changes it while guiding (`SNavView.speedCameras` does so).
    public var speedCameras = false
    /// A camera is warned of when it comes this close along the route (m).
    public var cameraWarnM: Double = 500
    /// Live traffic on the route (DESIGN N61): on by default — the route's congestion colours and event icons, the
    /// traffic lines spoken, `trafficAhead` in the progress — when the server gives it (`NavRoute.driverTraffic`).
    /// `NavController.setTrafficOnRoute(_:)` changes it while guiding (`SNavView.trafficOnRoute` does so).
    public var trafficOnRoute = true
    /// The navigation track (DESIGN N89–N92): off by default (`NavTrackUpload`).
    public var trackUpload = NavTrackUpload()
    /// The lock screen's next stop (DESIGN N93): off by default (`NavLockScreen`).
    public var lockScreen = NavLockScreen()

    public init() {}

    /// The options as the core reads them: `track_upload`, `track_url`, `lock_screen` and `lock_screen_every_ms` added
    /// (the track's headers stay here), and `connect` when the router reads the answers (N71).
    func coreJSON(connect: Bool) throws -> Data {
        let json = try JSONEncoder().encode(self)
        guard var o = try JSONSerialization.jsonObject(with: json) as? [String: Any] else { return json }
        o["track_upload"] = trackUpload.enabled
        o["track_url"] = trackUpload.target ?? NSNull()
        o["lock_screen"] = lockScreen.enabled
        o["lock_screen_every_ms"] = lockScreen.everyMs
        if connect { o["connect"] = true }
        return try JSONSerialization.data(withJSONObject: o)
    }

    enum CodingKeys: String, CodingKey {
        case offRouteM = "off_route_m", offRouteFixes = "off_route_fixes", offRouteMs = "off_route_ms"
        case againstSpeed = "against_speed", rerouteGapMs = "reroute_gap_ms", preSeconds = "pre_seconds"
        case preMinM = "pre_min_m", alertSeconds = "alert_seconds", alertMinM = "alert_min_m", postMinM = "post_min_m"
        case arriveM = "arrive_m", arriveSpeed = "arrive_speed", arriveMs = "arrive_ms"
        case trafficCheckMs = "traffic_check_ms", fasterByS = "faster_by_s", fasterShare = "faster_share"
        case autoTrafficReroute = "auto_traffic_reroute", liveTraffic = "live_traffic"
        case continuous, approachM = "approach_m", leftM = "left_m"
        case speedingMarginKph = "speeding_margin_kph", speedingAfterMs = "speeding_after_ms", lostAfterMs = "lost_after_ms"
        case lostAccuracyM = "lost_accuracy_m", lostDecayMs = "lost_decay_ms", lostMaxM = "lost_max_m"
        case alternativesWindowM = "alternatives_window_m", alternativesWindowMs = "alternatives_window_ms"
        case motion, motionRateHz = "motion_rate_hz", shareSpeeds = "share_speeds"
        case reportEveryMs = "report_every_ms", power, calmManeuverM = "calm_maneuver_m", calmSpeed = "calm_speed"
        case calmAfterMs = "calm_after_ms", speedCameras = "speed_cameras", cameraWarnM = "camera_warn_m"
        case trafficOnRoute = "traffic_on_route"
    }
}

/// What the core said, one call's events in order (DESIGN §6).
public enum NavEvent: Equatable, Sendable {
    case state(NavState)
    case route(NavRoute)
    case progress(NavProgress)
    case announcement(Announcement)
    /// A stop reached; nil when the router named no stop for that leg.
    case arrive(leg: Int, stop: NavStop?)
    case reroute(RerouteReason)
    case needRoute(NeedRoute)
    case fasterRoute(FasterRoute)
    /// A stop coming near (N24, both modes): `distanceM` left along the route.
    case approach(leg: Int, stop: NavStop, distanceM: Double)
    /// Continuous mode (N26): the vehicle is more than `leftM` from a stop still awaiting the app.
    case leftUnfinished(stop: NavStop, distanceM: Double)
    /// Over the speed limit (N32), once until `.speedingEnded`.
    case speeding(limitKph: Double, speedKph: Double)
    case speedingEnded
    /// A request failed (`false`, N34) or the first answer after (`true`).
    case connection(online: Bool)
    /// Off the route with no connection (N34), once per time off the route: sNav speaks "Return to the route".
    case returnToRoute(ReturnToRoute)
    /// The first leg's alternatives (N35); empty once they can no longer be chosen.
    case alternatives([AlternativeRoute])
    /// Free drive (N41): a match the router posts (`fetchMatch`).
    case needMatch(NeedMatch)
    /// Anonymous speed probes (N43): samples the router posts (`sendProbes`).
    case probe([ProbeSample])
    /// A progress report for Superroute (N47): its body, as the router posts it (`sendProgress`). Only while guiding a
    /// route of Superroute's driver endpoint.
    case report(JSONValue)
    /// A speed camera came within `NavOptions.cameraWarnM` (N57; only with speed cameras on): once per camera.
    case speedCameraAhead(NavCamera)
    /// The camera last shown is passed or no longer ahead (N57).
    case speedCameraPassed(NavCameraKind)
    /// A traffic event on the route came within 2000 m, then 500 m (DESIGN N63; only with live traffic on).
    case trafficAhead(NavTrafficAlert)
    /// sNav Connect (DESIGN N71–N75): a command of Superroute's back office from the answer to a progress report, as
    /// it is applied (before the announcement, the new route or the end it leads to). Once per command id.
    case connect(NavConnectCommand)
    /// A stretch the vehicle exceeds came within 1000 m, then 300 m (DESIGN N87): once each.
    case restrictionAhead(NavRestrictionAlert)
    /// The route taken uses a road the vehicle may not take (DESIGN N88): at the start, and on a reroute whose route
    /// newly has one; `stretches` how many.
    case routeRestricted(stretches: Int)
    /// The navigation track to the app's URL (DESIGN N90): the controller posts `body` to `url` itself.
    case trackUpload(url: String, body: JSONValue)
    /// The lock screen's next stop (DESIGN N93; `NavOptions.lockScreen`); nil: remove it (the run ended).
    case lockScreen(NavLockScreenState?)
    /// A type this version does not know (a newer core); ignored.
    case unknown(String)
}

/// A command of Superroute's back office (sNav Connect, DESIGN N71–N75), from the answer to a progress report. The
/// SDK applies it itself — `restart` asks the run left again, `say` speaks `text`, `interval` reports faster for a
/// while, `end` ends the guidance (state `idle`, after `text`) — and gives it here so the app can show a banner or,
/// on `end`, leave the navigation screen.
public struct NavConnectCommand: Decodable, Equatable, Sendable {
    public let id: String
    /// `restart`, `say`, `interval` or `end`.
    public let kind: String
    /// The text said (`restart`: once the new route is there; `say`; `end`), in the driver's language.
    public let text: String?
    /// `interval`: a report every this many seconds (5–60) …
    public let seconds: Double?
    /// … for this many seconds.
    public let forS: Double?

    public init(id: String, kind: String, text: String? = nil, seconds: Double? = nil, forS: Double? = nil) {
        self.id = id; self.kind = kind; self.text = text; self.seconds = seconds; self.forS = forS
    }

    enum CodingKeys: String, CodingKey { case id, kind, text, seconds, forS = "for_s" }
}

extension NavEvent: Decodable {
    enum CodingKeys: String, CodingKey {
        case type, state, route, progress, announcement, leg, stop, reason, id, purpose
        case superrouteBody = "superroute_body", openBody = "open_body", spathBody = "spath_body"
        case savesS = "saves_s", taken, timeS = "time_s", lengthM = "length_m", distanceM = "distance_m"
        case limitKph = "limit_kph", speedKph = "speed_kph", online, bearingDeg = "bearing_deg", routes, body, samples, kind
        case title, delayS = "delay_s", thresholdM = "threshold_m", command, stretches, url
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "state": self = .state(try c.decode(NavState.self, forKey: .state))
        case "route": self = .route(try c.decode(NavRoute.self, forKey: .route))
        case "progress": self = .progress(try c.decode(NavProgress.self, forKey: .progress))
        case "announcement": self = .announcement(try c.decode(Announcement.self, forKey: .announcement))
        case "arrive": self = .arrive(leg: try c.int(.leg), stop: try? c.decodeIfPresent(NavStop.self, forKey: .stop))
        case "reroute": self = .reroute(try c.decode(RerouteReason.self, forKey: .reason))
        case "need_route":
            self = .needRoute(NeedRoute(
                id: try c.decode(UInt64.self, forKey: .id),
                purpose: try c.decode(RoutePurpose.self, forKey: .purpose),
                reason: try? c.decodeIfPresent(RerouteReason.self, forKey: .reason),
                superrouteBody: (try? c.decodeIfPresent(JSONValue.self, forKey: .superrouteBody)) ?? .null,
                openBody: (try? c.decodeIfPresent(JSONValue.self, forKey: .openBody)) ?? .null,
                spathBody: (try? c.decodeIfPresent(JSONValue.self, forKey: .spathBody)) ?? .null))
        case "faster_route":
            self = .fasterRoute(FasterRoute(savesS: try c.num(.savesS), taken: (try? c.decode(Bool.self, forKey: .taken)) ?? false,
                                            timeS: try c.num(.timeS), lengthM: try c.num(.lengthM)))
        case "approach":
            self = .approach(leg: try c.int(.leg), stop: try c.decode(NavStop.self, forKey: .stop), distanceM: try c.num(.distanceM))
        case "left_unfinished":
            self = .leftUnfinished(stop: try c.decode(NavStop.self, forKey: .stop), distanceM: try c.num(.distanceM))
        case "speeding": self = .speeding(limitKph: try c.num(.limitKph), speedKph: try c.num(.speedKph))
        case "speeding_ended": self = .speedingEnded
        case "connection": self = .connection(online: (try? c.decode(Bool.self, forKey: .online)) ?? true)
        case "return_to_route": self = .returnToRoute(ReturnToRoute(bearingDeg: try c.num(.bearingDeg), distanceM: try c.num(.distanceM)))
        case "alternatives": self = .alternatives((try? c.decodeIfPresent([AlternativeRoute].self, forKey: .routes)) ?? [])
        case "need_match":
            self = .needMatch(NeedMatch(id: try c.decode(UInt64.self, forKey: .id),
                                        body: (try? c.decodeIfPresent(JSONValue.self, forKey: .body)) ?? .object([:])))
        case "probe": self = .probe((try? c.decodeIfPresent([ProbeSample].self, forKey: .samples)) ?? [])
        case "report": self = .report(try c.decode(JSONValue.self, forKey: .body))
        case "connect": self = .connect(try c.decode(NavConnectCommand.self, forKey: .command))
        case "speed_camera_ahead":
            self = .speedCameraAhead(NavCamera(kind: try c.decode(NavCameraKind.self, forKey: .kind),
                                               limitKph: (try? c.decodeIfPresent(Double.self, forKey: .limitKph)) ?? nil,
                                               distanceM: try c.num(.distanceM)))
        case "speed_camera_passed": self = .speedCameraPassed(try c.decode(NavCameraKind.self, forKey: .kind))
        case "traffic_ahead":
            self = .trafficAhead(NavTrafficAlert(id: (try? c.decode(String.self, forKey: .id)) ?? "", kind: (try? c.decode(String.self, forKey: .kind)) ?? "",
                                                 title: (try? c.decode(String.self, forKey: .title)) ?? "", distanceM: try c.num(.distanceM),
                                                 delayS: (try? c.decodeIfPresent(Double.self, forKey: .delayS)) ?? nil,
                                                 thresholdM: (try? c.decode(Double.self, forKey: .thresholdM)) ?? 0))
        case "restriction_ahead":
            self = .restrictionAhead(NavRestrictionAlert(restriction: try NavRestrictionAhead(from: decoder),
                                                         thresholdM: (try? c.decode(Double.self, forKey: .thresholdM)) ?? 0))
        case "route_restricted": self = .routeRestricted(stretches: (try? c.decode(Int.self, forKey: .stretches)) ?? 1)
        case "track_upload":
            self = .trackUpload(url: (try? c.decode(String.self, forKey: .url)) ?? "", body: (try? c.decode(JSONValue.self, forKey: .body)) ?? .object([:]))
        case "lock_screen": self = .lockScreen((try? c.decodeIfPresent(NavLockScreenState.self, forKey: .state)) ?? nil)
        default: self = .unknown(type)
        }
    }

    /// The events of one core call (a JSON array). An event this version cannot read (a newer core's) is `.unknown`,
    /// never a failure of the others.
    public static func decodeAll(_ data: Data) throws -> [NavEvent] {
        try JSONDecoder().decode([Lenient].self, from: data).map(\.event)
    }

    private struct Lenient: Decodable {
        var event: NavEvent
        private enum K: String, CodingKey { case type }
        init(from decoder: Decoder) throws {
            if let e = try? NavEvent(from: decoder) { event = e; return }
            let type = (try? decoder.container(keyedBy: K.self).decode(String.self, forKey: .type)) ?? ""
            event = .unknown(type)
        }
    }
}

/// Why a route (or free-drive) request failed, or an answer could not be read: the router throws it, the controller
/// keeps the last one of a route request (`NavController.lastRouteError`) and `NavController.start` throws one for a
/// first route that failed.
public struct NavRouteError: Error, Equatable, CustomStringConvertible {
    /// The HTTP status of the answer; nil when no answer came (`connection`) or the failure was not an HTTP answer.
    public var status: Int?
    /// What to show or log: the server's message when it gave one, else `HTTP <status>` or the failure's own text.
    public var message: String
    /// The server's own message (Superroute's `message`, the Open Platform's `error.message`); nil when it gave none.
    public var serverMessage: String?
    /// No answer came: no network, the host not reached, the request timed out.
    public var connection: Bool
    /// What was caught: the router's own error behind the error `NavController.start` throws, or the error of the
    /// HTTP client behind a `connection` failure. Not compared by `==`.
    public var cause: Error?

    public init(_ message: String, status: Int? = nil, serverMessage: String? = nil, connection: Bool = false, cause: Error? = nil) {
        self.message = message; self.status = status; self.serverMessage = serverMessage; self.connection = connection; self.cause = cause
    }

    /// `error` as a route error: itself when it is one; a failure of the network (`URLError`: no connection, the host
    /// not found or not reached, the connection lost, a timeout) as a `connection` failure; anything else with its text.
    public static func of(_ error: Error) -> NavRouteError {
        if let e = error as? NavRouteError { return e }
        return NavRouteError(error.localizedDescription, connection: isConnection(error), cause: error)
    }

    /// The `URLError` codes that mean no answer came.
    static let connectionCodes: Set<URLError.Code> = [
        .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed, .notConnectedToInternet,
        .internationalRoamingOff, .callIsActive, .dataNotAllowed, .secureConnectionFailed,
    ]

    static func isConnection(_ error: Error) -> Bool {
        if let u = error as? URLError { return connectionCodes.contains(u.code) }
        let n = error as NSError
        return n.domain == NSURLErrorDomain && connectionCodes.contains(URLError.Code(rawValue: n.code))
    }

    public static func == (a: NavRouteError, b: NavRouteError) -> Bool {
        a.status == b.status && a.message == b.message && a.serverMessage == b.serverMessage && a.connection == b.connection
    }

    public var description: String { "NavRouteError(\(status.map(String.init) ?? "nil"), \(message))" }
}
