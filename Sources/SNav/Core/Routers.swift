import Foundation

/// Fetches the routes the core asks for (DESIGN N11, N16): only HTTP, no navigation logic. Returns the body of an
/// HTTP 200 answer; throws `NavRouteError` otherwise.
public protocol NavRouter: AnyObject {
    func fetch(_ need: NeedRoute) async throws -> Data
}

/// Posts JSON and reads the answer as the routers do: the body of a 200, else the first of Superroute's `message`s.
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
        guard status == 200 else { throw NavRouteError(refusal(data, status: status), status: status) }
        return data
    }

    /// The message of a refusal: Superroute's `message` (a list or a text), the Open Platform's `error.message`, else
    /// `HTTP <status>`.
    static func refusal(_ data: Data, status: Int) -> String {
        if let v = try? JSONDecoder().decode(JSONValue.self, from: data) {
            if let first = v["message"]?[0]?.stringValue { return first }
            if let m = v["message"]?.stringValue, !m.isEmpty { return m }
            if let m = v["error"]?["message"]?.stringValue { return m }
            if let m = v["error"]?.stringValue { return m }
        }
        return "HTTP \(status)"
    }

    /// `base` with `path` appended (the base may carry a path such as `/api`).
    static func url(_ base: URL, _ path: String) -> URL {
        var s = base.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        return URL(string: s + "/" + path)!
    }
}

/// Superroute's `POST {apiBase}/v1/driver/routes/{routeId}/navigation` with the driver's token (the driver apps'
/// router, DESIGN §4). The body is the event's `superroute_body`.
public final class SuperrouteDriverRouter: NavRouter {
    public let apiBase: URL
    public let routeId: Int64
    private let token: () async throws -> String
    private let session: URLSession
    private let timeout: TimeInterval

    /// `apiBase` such as `https://api.superroute.ca/api`; `token` gives the driver's token for each request.
    public init(apiBase: URL, routeId: Int64, session: URLSession = .shared, timeout: TimeInterval = 40, token: @escaping () async throws -> String) {
        self.apiBase = apiBase; self.routeId = routeId; self.token = token; self.session = session; self.timeout = timeout
    }

    public var url: URL { NavHTTP.url(apiBase, "v1/driver/routes/\(routeId)/navigation") }

    public func fetch(_ need: NeedRoute) async throws -> Data {
        try await NavHTTP.post(url, body: need.superrouteBody, headers: ["Authorization": "Bearer \(try await token())"], session: session, timeout: timeout)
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
    private let session: URLSession
    private let timeout: TimeInterval

    public init(credential: Credential, base: URL = OpenPlatformRouter.defaultBase, session: URLSession = .shared, timeout: TimeInterval = 40) {
        self.credential = credential; self.base = base; self.session = session; self.timeout = timeout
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
        try await NavHTTP.post(url, body: need.openBody, headers: try await headers(), session: session, timeout: timeout)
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

    public func fetch(_ need: NeedRoute) async throws -> Data {
        let n: Int = lock.withLock { kept.append(need); return kept.count }
        guard let last = answers.last else { throw NavRouteError("no recorded answer") }
        return n <= answers.count ? answers[n - 1] : last
    }
}
