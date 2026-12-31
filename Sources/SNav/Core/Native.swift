import Foundation
internal import snav_core

/// The Rust core's C ABI (core/snav-ffi/include/snav.h) for one controller handle. Every call returns the events it
/// caused as a JSON array; the strings are freed here. A handle is used from one thread at a time (the controller
/// keeps it on the main actor).
final class SNavNative {
    private let h: OpaquePointer

    /// A handle with `options` (NavOptions), nil when the core cannot read them.
    init?(options: Data) {
        guard let p = SNavNative.withText(options, { snav_new($0) }) else { return nil }
        h = p
    }

    deinit { snav_free(h) }

    func start(_ params: Data) -> Data { SNavNative.withText(params) { SNavNative.take(snav_start(h, $0)) } }

    func update(lng: Double, lat: Double, speed: Double?, course: Double?, accuracy: Double?, time: Int64) -> Data {
        SNavNative.take(snav_update(h, lng, lat, speed ?? .nan, course ?? .nan, accuracy ?? .nan, time))
    }

    func answer(_ id: UInt64, _ body: Data) -> Data { SNavNative.withText(body) { SNavNative.take(snav_route_answer(h, id, $0)) } }

    func failed(_ id: UInt64) -> Data { SNavNative.take(snav_route_failed(h, id)) }

    func setStops(_ stops: Data) -> Data { SNavNative.withText(stops) { SNavNative.take(snav_set_stops(h, $0)) } }

    func skipStop(_ id: String) -> Data { SNavNative.withText(Data(id.utf8)) { SNavNative.take(snav_skip_stop(h, $0)) } }

    func completeStop(_ id: String) -> Data { SNavNative.withText(Data(id.utf8)) { SNavNative.take(snav_complete_stop(h, $0)) } }

    func completeStops(_ ids: Data) -> Data { SNavNative.withText(ids) { SNavNative.take(snav_complete_stops(h, $0)) } }

    func reopenStop(_ id: String) -> Data { SNavNative.withText(Data(id.utf8)) { SNavNative.take(snav_reopen_stop(h, $0)) } }

    func stopStates() -> Data { SNavNative.take(snav_stop_states(h)) }

    func tick(_ timeMs: Int64) -> Data { SNavNative.take(snav_tick(h, timeMs)) }

    func motion(_ timeMs: Int64, yawRateDps: Double, accelX: Double, accelY: Double) -> Data {
        SNavNative.take(snav_motion(h, timeMs, yawRateDps, accelX, accelY))
    }

    func chooseAlternative(_ index: UInt32) -> Data { SNavNative.take(snav_choose_alternative(h, index)) }

    func setAvoid(_ avoid: Data) -> Data { SNavNative.withText(avoid) { SNavNative.take(snav_set_avoid(h, $0)) } }

    func setLanes(_ lanes: Data) -> Data { SNavNative.withText(lanes) { SNavNative.take(snav_set_lanes(h, $0)) } }

    func startFreeDrive(_ params: Data) -> Data { SNavNative.withText(params) { SNavNative.take(snav_start_free_drive(h, $0)) } }

    func matchAnswer(_ id: UInt64, _ body: Data) -> Data { SNavNative.withText(body) { SNavNative.take(snav_match_answer(h, id, $0)) } }

    func matchFailed(_ id: UInt64) -> Data { SNavNative.take(snav_match_failed(h, id)) }

    /// Starts or stops the journal (DESIGN N45): one JSON line for every call the core gets, after a header line.
    func journal(_ on: Bool) { snav_journal(h, on) }

    /// The journal's lines since the last take, each ending with a line feed; empty when there are none.
    func journalTake() -> Data {
        guard let p = snav_journal_take(h) else { return Data() }
        defer { snav_free_string(p) }
        return Data(bytes: p, count: strlen(p))
    }

    /// No progress report until the next start (N47).
    func reportsOff() -> Data { SNavNative.take(snav_reports_off(h)) }

    /// The answer to a progress report (N47, N71): its HTTP status (0: none came) and body; 200 applies its
    /// `commands` (sNav Connect).
    func reportAnswer(_ status: Int, _ body: Data?) -> Data {
        let code = UInt16(clamping: max(0, status))
        return SNavNative.withText(body ?? Data()) { SNavNative.take(snav_report_answer(h, code, $0)) }
    }

    /// A progress report at the next call (N76).
    func reportNow() -> Data { SNavNative.take(snav_report_now(h)) }

    /// Speed cameras on or off (N57, N58).
    func setSpeedCameras(_ on: Bool) -> Data { SNavNative.take(snav_set_speed_cameras(h, on)) }

    /// Live traffic on the route on or off (N61): on while guiding asks for a new route.
    func setTrafficOnRoute(_ on: Bool) -> Data { SNavNative.take(snav_set_traffic_on_route(h, on)) }

    /// The answer to a `track_upload` event (N90): its HTTP status, 0 when none came.
    func trackAnswer(_ status: Int) -> Data { SNavNative.take(snav_track_answer(h, UInt16(clamping: max(0, status)))) }

    func acceptFaster() -> Data { SNavNative.take(snav_accept_faster(h)) }

    func stop() -> Data { SNavNative.take(snav_stop(h)) }

    func stopsLeft() -> Data { SNavNative.take(snav_stops_left(h)) }

    // MARK: calls without a handle

    static func languageFor(_ tag: String) -> String {
        String(decoding: withText(Data(tag.utf8)) { take(snav_language_for($0)) }, as: UTF8.self)
    }

    static func routeParse(_ body: Data) -> Data { withText(body) { take(snav_route_parse($0)) } }

    static var version: String { String(cString: snav_version()) }

    // MARK: strings

    /// A string the core returned, read and freed.
    private static func take(_ p: UnsafeMutablePointer<CChar>?) -> Data {
        guard let p else { return Data("null".utf8) }
        defer { snav_free_string(p) }
        return Data(bytes: p, count: strlen(p))
    }

    /// `data` as a NUL-terminated C string for the length of `body`.
    private static func withText<T>(_ data: Data, _ body: (UnsafePointer<CChar>) -> T) -> T {
        var bytes = [CChar](repeating: 0, count: data.count + 1)
        data.withUnsafeBytes { raw in
            for (i, b) in raw.enumerated() { bytes[i] = CChar(bitPattern: b) }
        }
        return bytes.withUnsafeBufferPointer { body($0.baseAddress!) }
    }
}
