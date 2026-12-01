import Foundation

/// The map calls the binding makes (MAP-SDK-DESIGN §17 and the layer calls), one per platform's sMap SDK: `SMapView`
/// on iOS, `SMapMacView` on macOS. An app may give its own (another map, a recorder in tests).
@MainActor
public protocol SNavMapSurface: AnyObject {
    /// External positions, the vehicle mark without its accuracy circle, the camera following the course.
    func startFollowing(zoom: Double, pitch: Double, bottomInset: Double) async throws
    /// Back to the device's positions, no mark, no tracking.
    func stopFollowing() async
    func addLines(_ id: String, _ geoJSON: JSONValue, color: String, width: Double, opacity: Double, zIndex: Int) async throws
    func addPoints(_ id: String, _ geoJSON: JSONValue, radius: Double, zIndex: Int) async throws
    func setData(_ id: String, _ geoJSON: JSONValue) async throws
    func removeLayer(_ id: String) async
    /// The travelled part of line layer `id` grey, following the mark (M137).
    func setLineProgressFollowingLocation(_ id: String) async throws
    /// The snapped place (M129).
    func pushLocation(lat: Double, lng: Double, course: Double?, timeMs: Int64) async throws
    /// The next turn's arrow along `id` (M141); nils take it away.
    func setLineArrow(_ id: String, from: Double?, to: Double?) async throws
    /// The tracking camera's zoom while it follows (M138).
    func setTrackingZoom(_ zoom: Double, seconds: Double) async
    /// Every stop of the run as numbered pins (DESIGN N28), from `SNavMapPlan.stopMarkers`; called again with new
    /// data as the stops' states change. A surface that has no pins of its own draws them as points.
    func setStopMarkers(_ id: String, _ geoJSON: JSONValue, zIndex: Int) async throws
}

public extension SNavMapSurface {
    func setStopMarkers(_ id: String, _ geoJSON: JSONValue, zIndex: Int) async throws {
        await removeLayer(id)
        try await addPoints(id, geoJSON, radius: 9, zIndex: zIndex)
    }
}
