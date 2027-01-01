#if os(iOS)
import CoreLocation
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

    /// The map's own speedometer and camera alerts (sMap M170–M173) as the app had them before guidance; nil: not taken.
    private var appSpeed: (SMapOverlayPlacement?, SMapSpeedCamerasOptions?)?

    /// While sNav guides on the map (sMap M173) the guidance view's speedometer and camera warnings (DESIGN N56–N58)
    /// are the ones shown and spoken: the map's speedometer goes, its cameras keep their icons without chip or chime.
    func quietMapSpeed() {
        guard appSpeed == nil else { return }
        let speedometer = map.speedometer, cameras = map.speedCameras
        appSpeed = (speedometer, cameras)
        if speedometer != nil { map.setSpeedometer(nil) }
        if let c = cameras { map.setSpeedCameras(c.show ? SMapSpeedCamerasOptions(show: true, alert: nil, chime: false) : nil) }
    }

    /// Guidance over: the map's speedometer and cameras back as the app had them.
    func restoreMapSpeed() {
        guard let was = appSpeed else { return }
        appSpeed = nil
        if let p = was.0 { map.setSpeedometer(p) }
        if let c = was.1 { map.setSpeedCameras(c) }
    }

    public func startFollowing(zoom: Double, pitch: Double, bottomInset: Double) async throws {
        quietMapSpeed()
        map.locationSource = .external
        map.setUserLocation(SMapUserLocationOptions(icon: .vehicle, accuracyCircle: false))
        map.setTracking(.followCourse, options: SMapTrackingOptions(zoom: zoom, pitch: pitch, padding: SMapPadding(top: 0, bottom: bottomInset, left: 0, right: 0)))
    }

    public func follow(zoom: Double, pitch: Double, bottomInset: Double) async throws {
        map.setTracking(.followCourse, options: SMapTrackingOptions(zoom: zoom, pitch: pitch, padding: SMapPadding(top: 0, bottom: bottomInset, left: 0, right: 0)))
    }

    public func jumpTo(_ camera: SNavCamera) async {
        map.jumpTo(SMapCameraOptions(center: CLLocationCoordinate2D(latitude: camera.center.lat, longitude: camera.center.lng),
                                     zoom: camera.zoom, bearing: camera.bearing, pitch: camera.pitch))
    }

    public func showOverview(_ points: [LngLat], padding: SNavInsets, seconds: Double) async throws {
        map.setTracking(.none)
        guard !points.isEmpty else { return }
        map.fitBounds(.positions(points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) }),
                      options: SMapFitOptions(padding: SMapPadding(top: padding.top, bottom: padding.bottom, left: padding.left, right: padding.right),
                                              maxZoom: SNavMapBinding.overviewMaxZoom, pitch: 0, bearing: 0, duration: seconds))
    }

    private var watching = false
    private var appTracking: ((SMapTrackingChange) -> Void)?
    private var appCamera: ((SMapView) -> Void)?

    /// sMap's `onTrackingChange` and `onCameraChange` (DESIGN N53, N54); what the app had set on them is still called,
    /// and set back when the binding stops watching.
    public func watchTracking(_ onTracking: ((_ mode: String) -> Void)?, onMove: (() -> Void)?) async {
        if watching {
            map.onTrackingChange = appTracking
            map.onCameraChange = appCamera
            appTracking = nil
            appCamera = nil
            watching = false
        }
        guard onTracking != nil || onMove != nil else { return }
        let tracking = map.onTrackingChange, camera = map.onCameraChange
        appTracking = tracking
        appCamera = camera
        watching = true
        map.onTrackingChange = { change in
            tracking?(change)
            onTracking?(change.mode.rawValue)
        }
        map.onCameraChange = { view in
            camera?(view)
            onMove?()
        }
    }

    public func stopFollowing() async {
        map.setTracking(.none)
        map.setUserLocation(nil)
        map.locationSource = .device
        restoreMapSpeed()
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

    public func setLineProgressFollowingLocation(_ id: String) async throws { try map.setLineProgress(id, at: .location) }

    public func pushLocation(lat: Double, lng: Double, course: Double?, timeMs: Int64) async throws {
        try map.pushLocation(SMapLocation(lat: lat, lng: lng, course: course, time: timeMs))
    }

    public func setLineArrow(_ id: String, from: Double?, to: Double?) async throws { try map.setLineArrow(id, from: from, to: to) }

    public func setTrackingZoom(_ zoom: Double, seconds: Double) async { map.setTrackingCamera(zoom: zoom, duration: seconds) }

    public func setTrackingCamera(zoom: Double, pitch: Double, seconds: Double) async {
        map.setTrackingCamera(zoom: zoom, pitch: pitch, duration: seconds)
    }

    public func setMaxFps(_ fps: Int?) async { map.setMaxFps(fps) }

    public var buildings3DOn: Bool { map.buildings3D().enabled }
    public func setBuildings3DOn(_ on: Bool) { map.setBuildings3D(on, tilt: false) }
    public func markBuilding(_ at: LngLat?) {
        map.highlightBuilding(at.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) })
    }

    private var markerLayers = Set<String>()

    /// sMap's custom markers (G1), one view per stop kept by its id and made again when its properties change.
    public func setStopMarkers(_ id: String, _ geoJSON: JSONValue, zIndex: Int) async throws {
        let data = SMapData.geoJSON(try geoJSON.jsonData())
        if markerLayers.contains(id) {
            try map.setData(id, data: data)
            return
        }
        var o = SMapCustomMarkerOptions(anchor: .bottom, idProperty: "id") { SNavStopPinView(properties: $0) }
        o.zIndex = .computed { ($0["z"] as? NSNumber)?.intValue }
        o.overlap = nil
        try map.addCustomMarkers(id, data: data, options: o)
        markerLayers.insert(id)
    }

    /// sMap's custom markers (G1): a round badge with the kind's glyph per event; a tap selects it.
    public func setTrafficEvents(_ id: String, _ geoJSON: JSONValue, zIndex: Int, onTap: @escaping (String) -> Void) async throws {
        markerLayers.remove(id)
        map.removeLayer(id)
        guard geoJSON["features"]?.arrayValue?.isEmpty == false else { return }
        var o = SMapCustomMarkerOptions(anchor: .center, idProperty: "id") { SNavTrafficIconView(properties: $0) }
        o.zIndex = .constant(zIndex)
        o.onTap = { f in if let i = f.properties["id"] as? String { onTap(i) } }
        try map.addCustomMarkers(id, data: .geoJSON(try geoJSON.jsonData()), options: o)
        markerLayers.insert(id)
    }

    public func removeLayer(_ id: String) async {
        markerLayers.remove(id)
        map.removeLayer(id)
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
            if let i = (props["index"] as? NSNumber)?.intValue { onTap(i) }
        }
    }
}

/// One stop pin on iOS (DESIGN N28), the same look as `SNavMapPlan.stopPinHTML` (`SNavMapPlan.PinGeometry`): the
/// teardrop pin with its number, a red badge with the order count when several, done greyed, skipped greyed with a
/// cross badge and its number kept, the current one larger and orange, the run's end dark with a flag; anchored at the
/// tip (the view's bottom centre).
final class SNavStopPinView: UIView {
    init(properties p: [String: Any]) {
        let label = p["label"] as? String ?? ""
        let orders = (p["orders"] as? NSNumber)?.intValue ?? 0
        let state = StopState(rawValue: p["state"] as? String ?? "") ?? .pending
        let current = (p["current"] as? NSNumber)?.boolValue ?? false
        let end = (p["end"] as? NSNumber)?.boolValue ?? false
        let g = SNavMapPlan.PinGeometry(current: current)
        super.init(frame: CGRect(x: 0, y: 0, width: g.width, height: g.height))
        isUserInteractionEnabled = false
        clipsToBounds = false
        alpha = state.isFinished ? SNavMapPlan.finishedOpacity : 1

        let (l, r) = g.tangents
        let path = UIBezierPath()
        path.move(to: CGPoint(x: g.width / 2, y: g.height))
        path.addLine(to: CGPoint(x: l.x, y: l.y))
        let phi = atan2(l.y - g.centre.y, l.x - g.centre.x)
        let phiR = atan2(r.y - g.centre.y, r.x - g.centre.x)
        path.addArc(withCenter: CGPoint(x: g.centre.x, y: g.centre.y), radius: g.radius, startAngle: phi, endAngle: phiR + 2 * .pi, clockwise: true)
        path.close()
        let pin = CAShapeLayer()
        pin.path = path.cgPath
        pin.fillColor = UIColor(snavHex: SNavMapPlan.pinColor(state: state, current: current, end: end)).cgColor
        pin.strokeColor = UIColor.white.cgColor
        pin.lineWidth = g.border
        pin.lineJoin = .round
        pin.shadowColor = UIColor.black.cgColor
        pin.shadowOpacity = 0.35
        pin.shadowRadius = 2
        pin.shadowOffset = CGSize(width: 0, height: 2)
        layer.addSublayer(pin)

        let head = CGRect(x: g.centre.x - g.radius, y: g.centre.y - g.radius, width: g.head, height: g.head)
        if end {
            let flag = UIImageView(image: UIImage(systemName: "flag.fill"))
            flag.tintColor = .white
            flag.contentMode = .scaleAspectFit
            flag.frame = head.insetBy(dx: g.head * 0.27, dy: g.head * 0.27)
            addSubview(flag)
        } else {
            let text = UILabel(frame: head.insetBy(dx: 3, dy: 0))
            text.text = label
            text.textAlignment = .center
            text.textColor = .white
            text.font = .systemFont(ofSize: g.fontSize, weight: .bold)
            text.adjustsFontSizeToFitWidth = true
            text.minimumScaleFactor = 0.6
            text.layer.shadowColor = UIColor.black.cgColor
            text.layer.shadowOpacity = 0.5
            text.layer.shadowRadius = 1
            text.layer.shadowOffset = CGSize(width: 0, height: 1)
            addSubview(text)
        }
        if state == .skipped {
            let c = g.crossBadge, h = g.badge / 2
            let badge = UIView(frame: CGRect(x: c.x - h, y: c.y - h, width: g.badge, height: g.badge))
            badge.backgroundColor = UIColor(snavHex: SNavMapPlan.crossBadgeColor)
            badge.layer.cornerRadius = h
            badge.layer.borderColor = UIColor.white.cgColor
            badge.layer.borderWidth = 2
            let cross = UIBezierPath()
            cross.move(to: CGPoint(x: h - 4, y: h - 4)); cross.addLine(to: CGPoint(x: h + 4, y: h + 4))
            cross.move(to: CGPoint(x: h + 4, y: h - 4)); cross.addLine(to: CGPoint(x: h - 4, y: h + 4))
            let strokes = CAShapeLayer()
            strokes.path = cross.cgPath
            strokes.strokeColor = UIColor.white.cgColor
            strokes.lineWidth = 2
            strokes.lineCap = .round
            badge.layer.addSublayer(strokes)
            addSubview(badge)
        }
        if orders > 1 {
            let c = g.countBadge
            let badge = UILabel()
            badge.text = String(orders)
            badge.font = .systemFont(ofSize: 10, weight: .bold)
            badge.textColor = .white
            badge.textAlignment = .center
            badge.backgroundColor = UIColor(snavHex: SNavMapPlan.badgeColor)
            badge.layer.borderColor = UIColor.white.cgColor
            badge.layer.borderWidth = 2
            badge.layer.cornerRadius = g.badge / 2
            badge.clipsToBounds = true
            let w = max(g.badge, Double(String(orders).count) * 7 + 8)
            badge.frame = CGRect(x: c.x - w / 2, y: c.y - g.badge / 2, width: w, height: g.badge)
            addSubview(badge)
        }
        accessibilityLabel = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// One traffic event's icon on iOS (DESIGN N62): a round badge in its kind's colour with the kind's glyph.
final class SNavTrafficIconView: UIView {
    init(properties p: [String: Any]) {
        let g = SNavMapPlan.trafficGlyph(p["kind"] as? String ?? "")
        super.init(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        backgroundColor = UIColor(snavHex: g.color)
        layer.cornerRadius = 14
        layer.borderColor = UIColor.white.cgColor
        layer.borderWidth = 2
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.4
        layer.shadowRadius = 2
        layer.shadowOffset = CGSize(width: 0, height: 1)
        let image = UIImageView(image: UIImage(systemName: g.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)))
        image.tintColor = .white
        image.contentMode = .center
        image.frame = bounds
        addSubview(image)
        accessibilityLabel = p["title"] as? String
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

extension UIColor {
    /// `#rrggbb`.
    convenience init(snavHex hex: String) {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
}

public extension SNavMapBinding {
    /// A binding on an sMap iOS map.
    convenience init(map: SMapView, nav: NavController) { self.init(surface: SNavSMapSurface(map: map), nav: nav) }
}
#endif
