import Foundation

/// Fetches the routes the core asks for (DESIGN N11, N16): only HTTP, no navigation logic. Returns the body of an
/// HTTP 200 answer; throws `NavRouteError` otherwise.
/// A router that wraps another (e.g. a reporting layer of a bridge): the SDK looks through it to the Superroute driver
/// router for the track's rules (N91) and its route id.
public protocol NavRouterWrapping: AnyObject {
    var wrappedRouter: NavRouter? { get }
}

/// `router` through every `NavRouterWrapping`; itself when it wraps none.
public func navUnwrappedRouter(_ router: NavRouter) -> NavRouter {
    var r = router
    for _ in 0..<8 {
        guard let w = r as? NavRouterWrapping, let inner = w.wrappedRouter else { return r }
        r = inner
    }
    return r
}

public protocol NavRouter: AnyObject {
    func fetch(_ need: NeedRoute) async throws -> Data
    /// Free drive (DESIGN N41): posts a `need_match` body to the free-drive endpoint; the body of an HTTP 200
    /// answer. A router without free drive throws (the core then keeps the road it holds and retries).
    func fetchMatch(_ need: NeedMatch) async throws -> Data
    /// Anonymous speed probes (DESIGN N43): posts the samples to the probes endpoint, fire and forget. Returns
    /// the answer's `probes` (false: the server takes none, stop sending), nil when it did not say or nothing was sent.
    func sendProbes(_ samples: [ProbeSample]) async throws -> Bool?
    /// Progress reports (DESIGN N47): takes the report the core gives while guiding a Superroute route, fire and
    /// forget. Returns false when the server takes none for this route (HTTP 404: no such endpoint or feature; or an
    /// answer `progress: false`) — the controller then stops the reports until the next start; nil otherwise
    /// (accepted, a failure, or a router that sends none: the next report is still given).
    func sendProgress(_ body: JSONValue) async throws -> Bool?
}

public extension NavRouter {
    func sendProgress(_ body: JSONValue) async throws -> Bool? { nil }
    func fetchMatch(_ need: NeedMatch) async throws -> Data { throw NavRouteError("sNav: this router has no free drive") }
    func sendProbes(_ samples: [ProbeSample]) async throws -> Bool? { nil }
}

/// sNav Connect (DESIGN N71–N75): a router that posts the progress reports and gives their answer back whole, so the
/// controller applies the commands of Superroute's back office in it. With such a router the reports carry
/// `connect: 1`, the speech `language` and the `acks`; `sendProgress` is then not called.
public protocol NavConnectSink: AnyObject {
    /// Posts the report (N47) and answers its HTTP status and body; status 0 when no answer came. Never throws.
    func postProgress(_ body: JSONValue) async -> NavProgressAnswer
}

/// The answer to a progress report: its HTTP status (0: none came — a network failure, a timeout) and its body.
public struct NavProgressAnswer: Equatable, Sendable {
    public var status: Int
    public var body: Data?
    public init(status: Int, body: Data? = nil) { self.status = status; self.body = body }
    /// No answer came.
    public static let none = NavProgressAnswer(status: 0)
}

/// Posts JSON and reads the answer as the routers do: the body of a 200, else a `NavRouteError` with the status and
/// the server's own message (`serverMessage`).
enum NavHTTP {
    static func post(_ url: URL, body: JSONValue, headers: [String: String], session: URLSession, timeout: TimeInterval) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try body.jsonData()
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let said = serverMessage(data)
            throw NavRouteError(said ?? "HTTP \(status)", status: status, serverMessage: said)
        }
        return data
    }

    /// The server's own message in a refusal: Superroute's `message` (a list — its first line — or a text), the Open
    /// Platform's `error.message` (or `error` as a text); nil when it gave none.
    static func serverMessage(_ data: Data) -> String? {
        guard let v = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        if let first = v["message"]?[0]?.stringValue, !first.isEmpty { return first }
        if let m = v["message"]?.stringValue, !m.isEmpty { return m }
        if let m = v["error"]?["message"]?.stringValue, !m.isEmpty { return m }
        if let m = v["error"]?.stringValue, !m.isEmpty { return m }
        return nil
    }

    /// The body of a probe batch (DESIGN N43): `{"samples": [{time, lat, lng, speed?, course?}], "session"?}`.
    static func probeBody(_ samples: [ProbeSample], session: String? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["samples": .array(samples.map { s in
            var x: [String: JSONValue] = ["time": .number(Double(s.time)), "lat": .number(s.lat), "lng": .number(s.lng)]
            if let v = s.speed { x["speed"] = .number(v) }
            if let v = s.course { x["course"] = .number(v) }
            return .object(x)
        })]
        if let session { o["session"] = .string(session) }
        return .object(o)
    }

    /// An answer's `probes` (the server's switch, N43), nil when it does not say.
    static func probesSwitch(_ data: Data) -> Bool? {
        (try? JSONDecoder().decode(JSONValue.self, from: data))?["probes"]?.boolValue
    }

    /// An answer's `session` (the Open Platform's navigation session, N18).
    static func sessionOf(_ data: Data) -> String? {
        (try? JSONDecoder().decode(JSONValue.self, from: data))?["session"]?.stringValue
    }

    /// `base` with `path` appended (the base may carry a path such as `/api`).
    static func url(_ base: URL, _ path: String) -> URL {
        var s = base.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        return URL(string: s + "/" + path)!
    }
}

/// Superroute's `POST {apiBase}/v1/driver/routes/{routeId}/navigation` with the driver's token (the driver apps'
/// router, DESIGN §4). The body is the event's `superroute_body`. Progress reports (N47) go to
/// `POST {apiBase}/v1/driver/routes/{routeId}/navigation/progress` (`progressURL` replaces it).
public final class SuperrouteDriverRouter: NavRouter, NavConnectSink {
    public let apiBase: URL
    public let routeId: Int64?
    public var routeURL: URL?
    private let token: () async throws -> String
    private let session: URLSession
    private let timeout: TimeInterval
    /// The app's identity on every call (`X-SMap-App: apple:<bundle id>`, `SNavAppIdentity`), read from the system.
    var appHeaders: [String: String] = SNavAppIdentity.current

    /// `apiBase` such as `https://api.superroute.ca/api`; `token` gives the driver's token for each request.
    /// Pass `routeURL` when routing without a `routeId` (e.g. `POST {apiBase}/v1/driver/run/navigation`).
    public init(apiBase: URL, routeId: Int64? = nil, routeURL: URL? = nil, session: URLSession = .shared, timeout: TimeInterval = 40, token: @escaping () async throws -> String) {
        precondition(routeId != nil || routeURL != nil, "SuperrouteDriverRouter needs routeId or routeURL")
        self.apiBase = apiBase; self.routeId = routeId; self.routeURL = routeURL; self.token = token; self.session = session; self.timeout = timeout
    }

    public var url: URL { routeURL ?? NavHTTP.url(apiBase, "v1/driver/routes/\(routeId ?? 0)/navigation") }

    /// The driver's token and the app's identity.
    private func headers() async throws -> [String: String] {
        var h = appHeaders
        h["Authorization"] = "Bearer \(try await token())"
        return h
    }

    public func fetch(_ need: NeedRoute) async throws -> Data {
        try await NavHTTP.post(url, body: need.superrouteBody, headers: try await headers(), session: session, timeout: timeout)
    }

    /// Free drive (DESIGN N41): `POST {apiBase}/v1/driver/navigation/free-drive` unless the app sets another.
    public lazy var freeDriveURL: URL = NavHTTP.url(apiBase, "v1/driver/navigation/free-drive")
    /// Speed probes (DESIGN N43): `POST {apiBase}/v1/driver/navigation/probes` (body `{samples}`, answer
    /// `{accepted, probes}`) unless the app sets another.
    public lazy var probesURL: URL = NavHTTP.url(apiBase, "v1/driver/navigation/probes")

    public func fetchMatch(_ need: NeedMatch) async throws -> Data {
        try await NavHTTP.post(freeDriveURL, body: need.body, headers: try await headers(), session: session, timeout: timeout)
    }

    public func sendProbes(_ samples: [ProbeSample]) async throws -> Bool? {
        guard !samples.isEmpty else { return nil }
        let data = try await NavHTTP.post(probesURL, body: NavHTTP.probeBody(samples), headers: try await headers(),
                                          session: session, timeout: timeout)
        return NavHTTP.probesSwitch(data)
    }

    /// Progress reports (DESIGN N47): `POST {apiBase}/v1/driver/routes/{routeId}/navigation/progress` (or `{routeURL}/progress`)
    /// unless the app sets another.
    public lazy var progressURL: URL = {
        if let custom = routeURL {
            let trimmed = custom.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return URL(string: "\(trimmed)/progress") ?? NavHTTP.url(apiBase, "v1/driver/run/navigation/progress")
        }
        return NavHTTP.url(apiBase, "v1/driver/routes/\(routeId ?? 0)/navigation/progress")
    }()

    /// False on HTTP 404 or an answer `progress: false`, nil otherwise; a failure is no answer, never thrown.
    public func sendProgress(_ body: JSONValue) async throws -> Bool? {
        do {
            let data = try await NavHTTP.post(progressURL, body: body, headers: try await headers(),
                                              session: session, timeout: timeout)
            return (try? JSONDecoder().decode(JSONValue.self, from: data))?["progress"]?.boolValue == false ? false : nil
        } catch let e as NavRouteError {
            return e.status == 404 ? false : nil
        } catch {
            return nil
        }
    }

    /// sNav Connect (N71): the report posted to `progressURL`, its answer whole (status 0 when none came).
    public func postProgress(_ body: JSONValue) async -> NavProgressAnswer {
        do {
            var req = URLRequest(url: progressURL, timeoutInterval: timeout)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            for (k, v) in try await headers() { req.setValue(v, forHTTPHeaderField: k) }
            req.httpBody = try body.jsonData()
            let (data, response) = try await session.data(for: req)
            return NavProgressAnswer(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data)
        } catch {
            return .none
        }
    }
}

/// The Open Platform's `POST {base}/v1/navigation/route` (DESIGN N16, N17), billed per navigation session (N18). The
/// body is the event's `open_body` (the stops with their ids, costing, language, units, traffic and the session the
/// first answer gave). The app never holds an API key (N20): it sends an sMap map key or an `nv1.` token its own
/// server got from `POST /v1/navigation/token`.
public final class OpenPlatformRouter: NavRouter {
    /// How the request is signed.
    public enum Credential {
        /// An sMap map key (`smk_…`, public, limited to the app's bundle id): header `X-SMap-Key`.
        case mapKey(String)
        /// A short-lived navigation token (`nv1.…`) from the developer's server: `Authorization: Bearer`.
        case token(() async throws -> String)
    }

    public static let defaultBase = URL(string: "https://open.superroute.ca")!

    public let base: URL
    private let credential: Credential
    private let urlSession: URLSession
    private let timeout: TimeInterval

    public init(credential: Credential, base: URL = OpenPlatformRouter.defaultBase, session: URLSession = .shared, timeout: TimeInterval = 40) {
        self.credential = credential; self.base = base; self.urlSession = session; self.timeout = timeout
    }

    /// With an sMap map key.
    public convenience init(mapKey: String, base: URL = OpenPlatformRouter.defaultBase) {
        self.init(credential: .mapKey(mapKey), base: base)
    }

    /// With navigation tokens from the developer's server.
    public convenience init(base: URL = OpenPlatformRouter.defaultBase, token: @escaping () async throws -> String) {
        self.init(credential: .token(token), base: base)
    }

    public var url: URL { NavHTTP.url(base, "v1/navigation/route") }

    func headers() async throws -> [String: String] {
        switch credential {
        case .mapKey(let k): return ["X-SMap-Key": k]
        case .token(let t): return ["Authorization": "Bearer \(try await t())"]
        }
    }

    public func fetch(_ need: NeedRoute) async throws -> Data {
        let data = try await NavHTTP.post(url, body: need.openBody, headers: try await headers(), session: urlSession, timeout: timeout)
        remember(data)
        return data
    }

    /// Free drive (DESIGN N41): `POST {base}/v1/navigation/free-drive` unless the app sets another.
    public lazy var freeDriveURL: URL = NavHTTP.url(base, "v1/navigation/free-drive")
    /// Speed probes (DESIGN N43): `POST {base}/v1/navigation/probes` (with the session) unless the app sets another.
    public lazy var probesURL: URL = NavHTTP.url(base, "v1/navigation/probes")

    private let lock = NSLock()
    private var lastSession: String?
    /// The navigation session the last answer gave (sent with the probes).
    public var navigationSession: String? { lock.withLock { lastSession } }

    private func remember(_ data: Data) {
        if let s = NavHTTP.sessionOf(data) { lock.withLock { lastSession = s } }
    }

    public func fetchMatch(_ need: NeedMatch) async throws -> Data {
        let data = try await NavHTTP.post(freeDriveURL, body: need.body, headers: try await headers(), session: urlSession, timeout: timeout)
        remember(data)
        return data
    }

    public func sendProbes(_ samples: [ProbeSample]) async throws -> Bool? {
        guard !samples.isEmpty else { return nil }
        let data = try await NavHTTP.post(probesURL, body: NavHTTP.probeBody(samples, session: navigationSession), headers: try await headers(),
                                          session: urlSession, timeout: timeout)
        return NavHTTP.probesSwitch(data)
    }

}

/// sPath's own `/route`; for tools and tests, never from an app (sPath has no authentication).
public final class SPathRouter: NavRouter {
    public let base: URL
    private let session: URLSession
    private let liveTraffic: Bool
    public init(base: URL, liveTraffic: Bool = false, session: URLSession = .shared) {
        self.base = base; self.liveTraffic = liveTraffic; self.session = session
    }

    public func fetch(_ need: NeedRoute) async throws -> Data {
        var body = need.spathBody
        if liveTraffic, case .object(var o) = body { o["traffic"] = .string("live"); body = .object(o) }
        return try await NavHTTP.post(NavHTTP.url(base, "route"), body: body, headers: [:], session: session, timeout: 40)
    }
}

/// Answers recorded routes without a network (example apps, replays, tests): `answers` in turn, the last again when
/// they run out; every request kept in `requests`. Safe for requests made at the same time (a reroute and a stop
/// change in flight together).
public final class RecordedRouter: NavRouter, @unchecked Sendable {
    public let answers: [Data]
    private let lock = NSLock()
    private var kept: [NeedRoute] = []
    public var requests: [NeedRoute] { lock.lock(); defer { lock.unlock() }; return kept }
    public init(_ answers: [Data]) { self.answers = answers }

    /// Free-drive answers (DESIGN N41), in turn as `answers`; none: the match fails.
    public var matchAnswers: [Data] = []
    private var matches: [NeedMatch] = []
    private var probes: [[ProbeSample]] = []
    /// The free-drive requests and the probe batches sent (tests, demos).
    public var matchRequests: [NeedMatch] { lock.lock(); defer { lock.unlock() }; return matches }
    public var probeBatches: [[ProbeSample]] { lock.lock(); defer { lock.unlock() }; return probes }
    /// What `sendProbes` answers (`probes`).
    public var probesAnswer: Bool?

    public func fetchMatch(_ need: NeedMatch) async throws -> Data {
        let n: Int = lock.withLock { matches.append(need); return matches.count }
        guard let last = matchAnswers.last else { throw NavRouteError("no recorded match") }
        return n <= matchAnswers.count ? matchAnswers[n - 1] : last
    }

    public func sendProbes(_ samples: [ProbeSample]) async throws -> Bool? {
        lock.withLock { probes.append(samples) }
        return probesAnswer
    }

    private var reports: [JSONValue] = []
    /// The progress reports taken (DESIGN N47; tests, demos).
    public var progressReports: [JSONValue] { lock.lock(); defer { lock.unlock() }; return reports }
    /// What `sendProgress` answers (false: no more reports until the next start).
    public var progressAnswer: Bool?

    public func sendProgress(_ body: JSONValue) async throws -> Bool? {
        lock.withLock { reports.append(body) }
        return progressAnswer
    }

    public func fetch(_ need: NeedRoute) async throws -> Data {
        let n: Int = lock.withLock { kept.append(need); return kept.count }
        guard let last = answers.last else { throw NavRouteError("no recorded answer") }
        return n <= answers.count ? answers[n - 1] : last
    }
}

/// A `RecordedRouter` that speaks sNav Connect (DESIGN N71; example apps, tests): it takes the reports as
/// `RecordedRouter` does and answers each with `connectAnswers` in turn (then `connectAnswer`), as Superroute would.
public final class RecordedConnectRouter: NavRouter, NavConnectSink, @unchecked Sendable {
    public let recorded: RecordedRouter
    private let lock = NSLock()
    /// The answers to the next reports, in turn; once they run out, `connectAnswer`.
    public var connectAnswers: [NavProgressAnswer] = []
    public var connectAnswer = NavProgressAnswer(status: 200, body: Data(#"{"accepted":1,"progress":true}"#.utf8))
    /// Answers the reports instead, when set (a test that answers late, or by what a report carries).
    public var respond: ((JSONValue) async -> NavProgressAnswer)?
    public init(_ answers: [Data]) { recorded = RecordedRouter(answers) }

    public var requests: [NeedRoute] { recorded.requests }
    public var progressReports: [JSONValue] { recorded.progressReports }
    public func fetch(_ need: NeedRoute) async throws -> Data { try await recorded.fetch(need) }
    public func fetchMatch(_ need: NeedMatch) async throws -> Data { try await recorded.fetchMatch(need) }
    public func sendProbes(_ samples: [ProbeSample]) async throws -> Bool? { try await recorded.sendProbes(samples) }

    public func postProgress(_ body: JSONValue) async -> NavProgressAnswer {
        _ = try? await recorded.sendProgress(body)
        if let respond { return await respond(body) }
        return lock.withLock { connectAnswers.isEmpty ? connectAnswer : connectAnswers.removeFirst() }
    }
}
