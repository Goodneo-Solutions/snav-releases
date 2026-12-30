import Foundation
import os
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

/// The navigation track (DESIGN N89–N92), off by default. On without `url`, the position and the way driven ride on
/// Superroute's driver progress report — only when the route is Superroute's driver route and its answer said
/// `nav_track: {upload: true}`. With `url`, they are posted there instead (never to the Open Platform's host: such a
/// URL, or one not http(s), sends nothing), with `headers` (the app's, e.g. its own token; never logged).
public struct NavTrackUpload: Equatable, Sendable {
    public var enabled: Bool
    /// The app's own endpoint; nil: Superroute's driver report only.
    public var url: String?
    /// Sent with each post to `url`, and nowhere else.
    public var headers: [String: String]
    /// The session the posts to `url` go through.
    public var session: URLSession

    public init(enabled: Bool = false, url: String? = nil, headers: [String: String] = [:], session: URLSession = .shared) {
        self.enabled = enabled; self.url = url; self.headers = headers; self.session = session
    }

    /// The URL given, trimmed; nil when none or empty.
    var target: String? {
        guard let u = url?.trimmingCharacters(in: .whitespacesAndNewlines), !u.isEmpty else { return nil }
        return u
    }
}

/// The lock screen's next stop (DESIGN N93), off by default: `NavController.onLockScreen` / `lockScreenState` while
/// guiding, and on iOS 16.2+ a Live Activity (`liveActivity`, on by default; the app's Widget Extension draws it with
/// `SNavLiveActivityWidget`).
public struct NavLockScreen: Equatable, Sendable {
    public var enabled: Bool
    /// The state at most this often (ms) while nothing but the distance changes.
    public var everyMs: Int64
    /// Starts, updates and ends the Live Activity itself (iOS 16.2+, `NSSupportsLiveActivities` in the app's
    /// Info.plist); off, the app draws `onLockScreen` itself.
    public var liveActivity: Bool
    /// The stop's label (stop id, state); nil (or a nil answer): "Stop 4" / the run's end, in the run's language.
    public var stopLabel: (@Sendable (String, NavLockScreenState) -> String?)?

    public init(enabled: Bool = false, everyMs: Int64 = 5000, liveActivity: Bool = true,
                stopLabel: (@Sendable (String, NavLockScreenState) -> String?)? = nil) {
        self.enabled = enabled; self.everyMs = everyMs; self.liveActivity = liveActivity; self.stopLabel = stopLabel
    }

    public static func == (a: NavLockScreen, b: NavLockScreen) -> Bool {
        a.enabled == b.enabled && a.everyMs == b.everyMs && a.liveActivity == b.liveActivity && (a.stopLabel == nil) == (b.stopLabel == nil)
    }
}

/// The next maneuver on the lock screen.
public struct NavLockScreenManeuver: Codable, Equatable, Hashable, Sendable {
    /// sPath's maneuver type (Valhalla's).
    public var type: Int
    public var instruction: String
    /// Left to it (m).
    public var distanceM: Double
    public var streetNames: [String]

    public init(type: Int, instruction: String, distanceM: Double, streetNames: [String] = []) {
        self.type = type; self.instruction = instruction; self.distanceM = distanceM; self.streetNames = streetNames
    }

    enum CodingKeys: String, CodingKey { case type, instruction, distanceM = "distance_m", streetNames = "street_names" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? c.decode(Int.self, forKey: .type)) ?? 0
        instruction = (try? c.decode(String.self, forKey: .instruction)) ?? ""
        distanceM = (try? c.decode(Double.self, forKey: .distanceM)) ?? 0
        streetNames = (try? c.decodeIfPresent([String].self, forKey: .streetNames)) ?? []
    }
}

/// What the lock screen shows (DESIGN N93): the next stop, the way to it and the run left.
public struct NavLockScreenState: Codable, Equatable, Hashable, Sendable {
    public var stopId: String
    public var stopNumber: Int?
    public var orderIds: [Int64]
    /// The run's end, not a stop with orders.
    public var isEnd: Bool
    /// Left to the stop along the route (m) and its time (s).
    public var distanceM: Double
    public var etaS: Double
    /// When the vehicle is at the stop (ms since the epoch, the fixes' clock).
    public var arrivalMs: Int64
    public var maneuver: NavLockScreenManeuver?
    /// The stops left, the end not counted.
    public var stopsLeft: Int
    public var runLeftM: Double
    public var runLeftS: Double
    /// Positions lost: the progress is an estimate.
    public var estimated: Bool

    public init(stopId: String, stopNumber: Int? = nil, orderIds: [Int64] = [], isEnd: Bool = false, distanceM: Double, etaS: Double,
                arrivalMs: Int64, maneuver: NavLockScreenManeuver? = nil, stopsLeft: Int, runLeftM: Double = 0, runLeftS: Double = 0,
                estimated: Bool = false) {
        self.stopId = stopId; self.stopNumber = stopNumber; self.orderIds = orderIds; self.isEnd = isEnd
        self.distanceM = distanceM; self.etaS = etaS; self.arrivalMs = arrivalMs; self.maneuver = maneuver
        self.stopsLeft = stopsLeft; self.runLeftM = runLeftM; self.runLeftS = runLeftS; self.estimated = estimated
    }

    /// When the vehicle is at the stop.
    public var arrival: Date { Date(timeIntervalSince1970: Double(arrivalMs) / 1000) }

    enum CodingKeys: String, CodingKey {
        case stopId = "stop_id", stopNumber = "stop_number", orderIds = "order_ids", isEnd = "is_end", distanceM = "distance_m"
        case etaS = "eta_s", arrivalMs = "arrival_ms", maneuver, stopsLeft = "stops_left", runLeftM = "run_left_m"
        case runLeftS = "run_left_s", estimated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decode(String.self, forKey: .stopId) { stopId = s } else { stopId = String(try c.decode(Int64.self, forKey: .stopId)) }
        stopNumber = (try? c.decodeIfPresent(Int.self, forKey: .stopNumber)) ?? nil
        orderIds = (try? c.decodeIfPresent([Int64].self, forKey: .orderIds)) ?? []
        isEnd = (try? c.decodeIfPresent(Bool.self, forKey: .isEnd)) ?? false
        distanceM = (try? c.decode(Double.self, forKey: .distanceM)) ?? 0
        etaS = (try? c.decode(Double.self, forKey: .etaS)) ?? 0
        arrivalMs = (try? c.decode(Int64.self, forKey: .arrivalMs)) ?? 0
        maneuver = (try? c.decodeIfPresent(NavLockScreenManeuver.self, forKey: .maneuver)) ?? nil
        stopsLeft = (try? c.decode(Int.self, forKey: .stopsLeft)) ?? 0
        runLeftM = (try? c.decode(Double.self, forKey: .runLeftM)) ?? 0
        runLeftS = (try? c.decode(Double.self, forKey: .runLeftS)) ?? 0
        estimated = (try? c.decode(Bool.self, forKey: .estimated)) ?? false
    }

    /// The stop's default label: "Stop 4" (its number, else its id) or the run's end, in `texts`' language.
    public func defaultLabel(_ texts: SNavTexts) -> String {
        isEnd ? texts.end : texts.stopNumber(stopNumber.map(String.init) ?? stopId)
    }

    /// The Live Activity's content for this state.
    public func liveActivityContent(label: String, miles: Bool) -> SNavLiveActivityContent {
        SNavLiveActivityContent(stopLabel: label, stopNumber: stopNumber, distanceM: distanceM, etaS: etaS, arrival: arrival,
                                maneuverType: maneuver?.type, maneuverText: maneuver?.instruction, maneuverDistanceM: maneuver?.distanceM,
                                stopsLeft: stopsLeft, miles: miles)
    }
}

/// The app's identity as Superroute checks it (as sMap's `SMapAppIdentity`): `X-SMap-App: apple:<bundle id>`, read
/// from the system, never from the caller.
public enum SNavAppIdentity {
    public static let appHeader = "X-SMap-App"

    /// The running app's identity headers (empty without a bundle id, as in some test hosts).
    public static var current: [String: String] { headers(bundleIdentifier: Bundle.main.bundleIdentifier) }

    public static func headers(bundleIdentifier: String?) -> [String: String] {
        guard let id = bundleIdentifier, !id.isEmpty else { return [:] }
        return [appHeader: "apple:" + id]
    }
}

/// Posts the navigation track to the app's URL (DESIGN N90): the body as JSON with the app's headers; the HTTP status,
/// 0 when no answer came. Nothing of it is logged.
enum NavTrackPost {
    static func post(_ url: String, body: JSONValue, upload: NavTrackUpload) async -> Int {
        guard let u = URL(string: url), let data = try? body.jsonData() else { return 0 }
        var req = URLRequest(url: u, timeoutInterval: 25)
        req.httpMethod = "POST"
        for (k, v) in upload.headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        do {
            let (_, response) = try await upload.session.data(for: req)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        } catch {
            return 0
        }
    }

    /// `body` with Superroute's route id when the router knows it and the body has none.
    static func withRouteId(_ body: JSONValue, router: NavRouter) -> JSONValue {
        guard let r = navUnwrappedRouter(router) as? SuperrouteDriverRouter, let routeId = r.routeId, case .object(var o) = body, o["route_id"] == nil else { return body }
        o["route_id"] = .number(Double(routeId))
        return .object(o)
    }
}

enum SNavLog {
    static let logger = Logger(subsystem: "ca.superroute.snav", category: "nav")
}

#if canImport(ActivityKit) && os(iOS)
/// Runs the lock screen's Live Activity (DESIGN N93, iOS 16.2+): started on the first state, updated on each (stale
/// after 2 minutes without one), ended at once on none. The controller runs one itself while
/// `NavLockScreen.liveActivity` is on; an app may run its own from `onLockScreen`. Nothing happens when the app may not
/// start Live Activities (`NSSupportsLiveActivities`, the user's setting).
@available(iOS 16.2, *)
@MainActor
public final class SNavLiveActivityManager {
    public let attributes: SNavLiveActivityAttributes
    public private(set) var activity: Activity<SNavLiveActivityAttributes>?

    public init(runTitle: String = "") { attributes = SNavLiveActivityAttributes(runTitle: runTitle) }

    /// Shows `content` (starts the activity on the first), or ends it on nil.
    public func show(_ content: SNavLiveActivityContent?) {
        guard let content else { end(); return }
        let c = ActivityContent(state: content, staleDate: Date().addingTimeInterval(120))
        if let a = activity, a.activityState == .active {
            Task { await a.update(c) }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        activity = try? Activity.request(attributes: attributes, content: c, pushType: nil)
    }

    /// Ends the activity at once.
    public func end() {
        guard let a = activity else { return }
        activity = nil
        Task { await a.end(nil, dismissalPolicy: .immediate) }
    }
}
#endif
