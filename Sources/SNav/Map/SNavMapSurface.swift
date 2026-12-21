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
    /// The first leg's alternatives (DESIGN N35), from `SNavMapPlan.alternatives`: grey lines labelled with their time
    /// against the route (property `label`); a tap on one calls `onTap` with its property `index`. An empty collection
    /// takes them away.
    func setAlternatives(_ id: String, _ geoJSON: JSONValue, zIndex: Int, onTap: @escaping (Int) -> Void) async throws
    /// The traffic events on the route (DESIGN N62), from `SNavMapPlan.trafficEvents`: an icon per point by its kind;
    /// a tap calls `onTap` with its property `id`. An empty collection takes them away.
    func setTrafficEvents(_ id: String, _ geoJSON: JSONValue, zIndex: Int, onTap: @escaping (String) -> Void) async throws
    /// Caps how often the map draws (sMap 1.6.20 `setMaxFps`): `fps` frames a second, nil for no cap. The binding asks
    /// for `SNavMapBinding.calmFps` while the progress is calm (N49) and takes the cap away when calm ends and at `detach`.
    func setMaxFps(_ fps: Int?) async
    /// The camera follows the course again (DESIGN N53, `SNavMapBinding.recenter`): `followCourse` with this camera,
    /// nothing else of the map changed.
    func follow(zoom: Double, pitch: Double, bottomInset: Double) async throws
    /// Tells the map's tracking changes (MAP-SDK-DESIGN M127: `onTracking` gets the mode's web name, `followCourse`
    /// while the map follows; a pan ends tracking) and the camera's moves (`onMove`, every frame); nils stop telling
    /// (DESIGN N53, N54). Called after `startFollowing` and before `stopFollowing`.
    func watchTracking(_ onTracking: ((_ mode: String) -> Void)?, onMove: (() -> Void)?) async
}

public extension SNavMapSurface {
    /// No cap (an app's own surface): the map draws as it does.
    func setMaxFps(_ fps: Int?) async {}

    /// Following again as at the start (an app's own surface).
    func follow(zoom: Double, pitch: Double, bottomInset: Double) async throws {
        try await startFollowing(zoom: zoom, pitch: pitch, bottomInset: bottomInset)
    }

    /// Nothing told (an app's own surface): the binding takes the map as always following.
    func watchTracking(_ onTracking: ((_ mode: String) -> Void)?, onMove: (() -> Void)?) async {}

    func setStopMarkers(_ id: String, _ geoJSON: JSONValue, zIndex: Int) async throws {
        await removeLayer(id)
        try await addPoints(id, geoJSON, radius: 9, zIndex: zIndex)
    }

    /// Points in the glyph's colour without taps (an app's own surface).
    func setTrafficEvents(_ id: String, _ geoJSON: JSONValue, zIndex: Int, onTap: @escaping (String) -> Void) async throws {
        await removeLayer(id)
        guard geoJSON["features"]?.arrayValue?.isEmpty == false else { return }
        try await addPoints(id, geoJSON, radius: 9, zIndex: zIndex)
    }

    /// Grey lines without labels or taps (an app's own surface); the view's chips still choose.
    func setAlternatives(_ id: String, _ geoJSON: JSONValue, zIndex: Int, onTap: @escaping (Int) -> Void) async throws {
        await removeLayer(id)
        guard geoJSON["features"]?.arrayValue?.isEmpty == false else { return }
        try await addLines(id, geoJSON, color: SNavMapPlan.alternativeColor, width: 6, opacity: 0.9, zIndex: zIndex)
    }
}
