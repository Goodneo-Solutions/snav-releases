#if os(iOS)
import Foundation
import SMap
import UIKit

/// The binding's map calls on the sMap iOS SDK's `SMapView` (MAP-SDK-DESIGN §17: `locationSource = .external`,
/// `pushLocation`, `setUserLocation(.vehicle)`, `setTracking(.followCourse)`, `setLineProgress`, `setLineArrow`,
/// `setTrackingCamera`).
@MainActor
public final class SNavSMapSurface: SNavMapSurface {
    public let map: SMapView
    public init(map: SMapView) { self.map = map }

    public func startFollowing(zoom: Double, pitch: Double, bottomInset: Double) async throws {
        map.locationSource = .external
        map.setUserLocation(SMapUserLocationOptions(icon: .vehicle, accuracyCircle: false))
        map.setTracking(.followCourse, options: SMapTrackingOptions(zoom: zoom, pitch: pitch, padding: SMapPadding(top: 0, bottom: bottomInset, left: 0, right: 0)))
    }

    public func stopFollowing() async {
        map.setTracking(.none)
        map.setUserLocation(nil)
        map.locationSource = .device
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

    public func setLineProgressFollowingLocation(_ id: String) async throws { try map.setLineProgress(id, at: .location) }

    public func pushLocation(lat: Double, lng: Double, course: Double?, timeMs: Int64) async throws {
        try map.pushLocation(SMapLocation(lat: lat, lng: lng, course: course, time: timeMs))
    }

    public func setLineArrow(_ id: String, from: Double?, to: Double?) async throws { try map.setLineArrow(id, from: from, to: to) }

    public func setTrackingZoom(_ zoom: Double, seconds: Double) async { map.setTrackingCamera(zoom: zoom, duration: seconds) }
}

public extension SNavMapBinding {
    /// A binding on an sMap iOS map.
    convenience init(map: SMapView, nav: NavController) { self.init(surface: SNavSMapSurface(map: map), nav: nav) }
}
#endif
