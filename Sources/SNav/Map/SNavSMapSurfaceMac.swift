#if os(macOS)
import CoreLocation
import Foundation
import SMapMac
import WebKit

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

    public func follow(zoom: Double, pitch: Double, bottomInset: Double) async throws {
        try await js("m.setTracking('followCourse', {zoom: zoom, pitch: pitch, padding: {top: 0, bottom: bottom, left: 0, right: 0}});",
                     ["zoom": zoom, "pitch": pitch, "bottom": bottomInset])
    }

    public func jumpTo(_ camera: SNavCamera) async {
        map.jumpTo(SMapCameraOptions(center: CLLocationCoordinate2D(latitude: camera.center.lat, longitude: camera.center.lng),
                                     zoom: camera.zoom, bearing: camera.bearing, pitch: camera.pitch))
    }

    public func showOverview(_ points: [LngLat], padding: SNavInsets, seconds: Double) async throws {
        try await js("m.setTracking('none');")
        guard !points.isEmpty else { return }
        map.fitBounds(.positions(points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) }),
                      options: SMapFitOptions(padding: SMapPadding(top: padding.top, bottom: padding.bottom, left: padding.left, right: padding.right),
                                              maxZoom: SNavMapBinding.overviewMaxZoom, pitch: 0, bearing: 0, duration: seconds))
    }

    /// The page's message handler of the tracking changes (`window.webkit.messageHandlers.snavTracking`).
    static let trackingHandler = "snavTracking"
    private var trackingReceiver: SNavTrackingReceiver?
    private var moveToken: SMapListenerToken?

    /// The page map's `trackingchange` (the macOS SDK tells it to no Swift call) through a message handler of sNav's
    /// own on the map's web view, and sMap's `.move` events (DESIGN N53, N54).
    public func watchTracking(_ onTracking: ((_ mode: String) -> Void)?, onMove: (() -> Void)?) async {
        if let token = moveToken {
            map.off(token)
            moveToken = nil
        }
        if trackingReceiver != nil {
            trackingReceiver = nil
            try? await js("if (window.__snavTracking) { m.off('trackingchange', window.__snavTracking); window.__snavTracking = null; }")
            map.webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.trackingHandler)
        }
        if let onTracking {
            let receiver = SNavTrackingReceiver(onTracking)
            map.webView.configuration.userContentController.add(receiver, name: Self.trackingHandler)
            trackingReceiver = receiver
            try? await js("""
                if (window.__snavTracking) m.off('trackingchange', window.__snavTracking);
                window.__snavTracking = function (e) {
                  var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(Self.trackingHandler);
                  if (h) h.postMessage(String((e && e.mode) || 'none'));
                };
                m.on('trackingchange', window.__snavTracking);
                """)
        }
        if let onMove { moveToken = map.on(.move) { _ in onMove() } }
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

    public func setTrackingCamera(zoom: Double, pitch: Double, seconds: Double) async {
        try? await js("m.setTrackingCamera({zoom: zoom, pitch: pitch}, {duration: ms});", ["zoom": zoom, "pitch": pitch, "ms": seconds * 1000])
    }

    /// sMap's own Swift call (1.6.20), which the page keeps when it starts again.
    public func setMaxFps(_ fps: Int?) async { await map.setMaxFps(fps) }

    public var buildings3DOn: Bool { map.buildings3D().enabled }
    public func setBuildings3DOn(_ on: Bool) { map.setBuildings3D(on, tilt: false) }
    public func markBuilding(_ at: LngLat?) {
        map.highlightBuilding(at.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) })
    }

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

    /// sMap's custom markers on the map's page: a round badge with the kind's glyph per event; a tap selects it.
    public func setTrafficEvents(_ id: String, _ geoJSON: JSONValue, zIndex: Int, onTap: @escaping (String) -> Void) async throws {
        map.removeLayer(id)
        guard geoJSON["features"]?.arrayValue?.isEmpty == false else { return }
        var o = SMapMacMarkerOptions(anchor: .center, idProperty: "id") { SNavMapPlan.trafficIconHTML($0) }
        o.onTap = { f in if let i = f.properties["id"] as? String { onTap(i) } }
        try map.addCustomMarkers(id, data: .geoJSON(try geoJSON.jsonData()), options: o)
    }

    /// sMap's custom markers on the map's page (`SMapMacMarkerOptions`, HTML from `SNavMapPlan.stopPinHTML`), drawn
    /// again whole when the stops' states change; the points come in drawing order (the current one last, on top).
    public func setStopMarkers(_ id: String, _ geoJSON: JSONValue, zIndex: Int) async throws {
        map.removeLayer(id)
        let o = SMapMacMarkerOptions(anchor: .bottom, idProperty: "id") { SNavMapPlan.stopPinHTML($0) }
        try map.addCustomMarkers(id, data: .geoJSON(try geoJSON.jsonData()), options: o)
    }
}

/// Takes the page's tracking changes to Swift (the web view keeps its handlers strongly: this one holds only the
/// callback, and is taken away when the binding stops watching).
final class SNavTrackingReceiver: NSObject, WKScriptMessageHandler {
    private let onTracking: (String) -> Void
    init(_ onTracking: @escaping (String) -> Void) { self.onTracking = onTracking }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let mode = message.body as? String else { return }
        let tell = onTracking
        MainActor.assumeIsolated { tell(mode) }
    }
}

public extension SNavMapBinding {
    /// A binding on an sMap macOS map.
    convenience init(map: SMapMacView, nav: NavController) { self.init(surface: SNavSMapMacSurface(map: map), nav: nav) }
}
#endif
