#if os(macOS)
import Foundation
import SMapMac

/// The binding's map calls on the sMap macOS SDK's `SMapMacView`. The macOS SDK 1.6.18 has the layer calls in Swift
/// but not yet the location calls of MAP-SDK-DESIGN §17 (`setUserLocation`, `setTracking`, `pushLocation`,
/// `setLineProgress`, `setLineArrow`, `setTrackingCamera`); its bundled Web SDK has them, so they are made on the map's
/// page through the SDK's public `callJavaScript` (`smap.map` is the page's map) — the same calls, the same layers.
@MainActor
public final class SNavSMapMacSurface: SNavMapSurface {
    public let map: SMapMacView
    public init(map: SMapMacView) { self.map = map }

    private func js(_ body: String, _ args: [String: Any] = [:]) async throws {
        try await map.callJavaScript("var m = smap.map; " + body, arguments: args)
    }

    public func startFollowing(zoom: Double, pitch: Double, bottomInset: Double) async throws {
        try await js("""
            m.setLocationSource('external');
            m.setUserLocation({icon: 'vehicle', accuracyCircle: false});
            m.setTracking('followCourse', {zoom: zoom, pitch: pitch, padding: {top: 0, bottom: bottom, left: 0, right: 0}});
            """, ["zoom": zoom, "pitch": pitch, "bottom": bottomInset])
    }

    public func stopFollowing() async {
        try? await js("m.setTracking('none'); m.setUserLocation(null); m.setLocationSource('device');")
    }

    public func addLines(_ id: String, _ geoJSON: JSONValue, color: String, width: Double, opacity: Double, zIndex: Int) async throws {
        try map.addLines(id, data: .geoJSON(try geoJSON.jsonData()),
                         options: SMapLineOptions(color: SMapColor(smapHex: color), width: width, opacity: opacity, zIndex: zIndex))
    }

    public func addPoints(_ id: String, _ geoJSON: JSONValue, radius: Double, zIndex: Int) async throws {
        var o = SMapPointOptions()
        o.radius = radius
        o.zIndex = zIndex
        try map.addPoints(id, data: .geoJSON(try geoJSON.jsonData()), options: o)
    }

    public func setData(_ id: String, _ geoJSON: JSONValue) async throws {
        try map.setData(id, data: .geoJSON(try geoJSON.jsonData()))
    }

    public func removeLayer(_ id: String) async { map.removeLayer(id) }

    public func setLineProgressFollowingLocation(_ id: String) async throws {
        try await js("m.setLineProgress(id, 'location');", ["id": id])
    }

    public func pushLocation(lat: Double, lng: Double, course: Double?, timeMs: Int64) async throws {
        var p: [String: Any] = ["lat": lat, "lng": lng, "time": Double(timeMs)]
        if let course { p["course"] = course }
        try await js("m.pushLocation(p);", ["p": p])
    }

    public func setLineArrow(_ id: String, from: Double?, to: Double?) async throws {
        if let from, let to {
            try await js("m.setLineArrow(id, from, to);", ["id": id, "from": from, "to": to])
        } else {
            try await js("m.setLineArrow(id, null, null);", ["id": id])
        }
    }

    public func setTrackingZoom(_ zoom: Double, seconds: Double) async {
        try? await js("m.setTrackingCamera({zoom: zoom}, {duration: ms});", ["zoom": zoom, "ms": seconds * 1000])
    }

    /// sMap's own Swift call (1.6.20), which the page keeps when it starts again.
    public func setMaxFps(_ fps: Int?) async { await map.setMaxFps(fps) }

    /// Grey lines with their "+N min" written along them; a tap chooses (sMap's `onTap`).
    public func setAlternatives(_ id: String, _ geoJSON: JSONValue, zIndex: Int, onTap: @escaping (Int) -> Void) async throws {
        map.removeLayer(id)
        guard geoJSON["features"]?.arrayValue?.isEmpty == false else { return }
        var o = SMapLineOptions(color: SMapColor(smapHex: SNavMapPlan.alternativeColor), width: 7, opacity: 0.9, zIndex: zIndex)
        o.label = "label"
        o.labelSpacing = 220
        o.labelColor = SMapColor(smapHex: SNavMapPlan.alternativeLabelColor)
        try map.addLines(id, data: .geoJSON(try geoJSON.jsonData()), options: o)
        map.onTap(id) { props, _ in
            if let i = (props["index"] as? NSNumber)?.intValue ?? (props["index"] as? Int) { onTap(i) }
        }
    }

    /// sMap's custom markers on the map's page (`SMapMacMarkerOptions`, HTML from `SNavMapPlan.stopPinHTML`), drawn
    /// again whole when the stops' states change; the points come in drawing order (the current one last, on top).
    public func setStopMarkers(_ id: String, _ geoJSON: JSONValue, zIndex: Int) async throws {
        map.removeLayer(id)
        let o = SMapMacMarkerOptions(anchor: .bottom, idProperty: "id") { SNavMapPlan.stopPinHTML($0) }
        try map.addCustomMarkers(id, data: .geoJSON(try geoJSON.jsonData()), options: o)
    }
}

public extension SNavMapBinding {
    /// A binding on an sMap macOS map.
    convenience init(map: SMapMacView, nav: NavController) { self.init(surface: SNavSMapMacSurface(map: map), nav: nav) }
}
#endif
