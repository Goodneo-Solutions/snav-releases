import Foundation

enum SNavHouseNumbers {
    static let nearby = "snav-house-numbers"
    static let target = "snav-house-target"

    static func number(_ stop: NavStop, resolve: ((NavStop) -> String?)?) -> String? {
        guard stop.approach == nil, stop.point != "approximate" else { return nil }
        let raw: String?
        if let resolve { raw = resolve(stop) }
        else {
            switch stop.extra["street_number"] ?? stop.extra["addr_housenumber"] {
            case .string(let s): raw = s
            case .number(let n): raw = Int64(exactly: n).map { String($0) }
            default: raw = nil
            }
        }
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...16).contains(text.count), !text.contains(where: { $0.isNewline }) else { return nil }
        return text
    }

    static func zoom(_ meters: Double, lat: Double, room: Double) -> Double {
        let z = log2(78271.517 * cos(lat * .pi / 180) * room / (meters + 12))
        return floor(min(19, max(15, z)) * 4) / 4
    }
}

#if os(iOS)
import SMap

extension SNavSMapSurface {
    func showHouses(_ stop: NavStop, number: String?) {
        // A custom style may lack the basemap. The order label is independent.
        try? map.addStyleLayer([
            "id": SNavHouseNumbers.nearby, "type": "symbol", "source": "basemap", "source-layer": "buildings",
            "minzoom": 15, "maxzoom": 18, "filter": ["==", ["get", "kind"], "address"] as [Any],
            "layout": ["text-field": ["get", "addr_housenumber"], "text-font": ["Noto Sans Medium"],
                       "text-size": 13, "text-padding": 4] as [String: Any],
            "paint": ["text-color": "#475569", "text-halo-color": "#ffffff", "text-halo-width": 1.5] as [String: Any],
        ])
        guard let number else { return }
        let feature: [String: Any] = ["type": "Feature", "properties": ["number": number],
            "geometry": ["type": "Point", "coordinates": [stop.at.lng, stop.at.lat]] as [String: Any]]
        try? map.addStyleLayer([
            "id": SNavHouseNumbers.target, "type": "symbol", "source": ["type": "geojson", "data": feature] as [String: Any],
            "layout": ["text-field": ["get", "number"], "text-font": ["Noto Sans Medium"], "text-size": 22,
                       "text-allow-overlap": true, "text-offset": [0.0, -2.8]] as [String: Any],
            "paint": ["text-color": "#b83e08", "text-halo-color": "#ffffff", "text-halo-width": 2.5] as [String: Any],
        ])
    }

    func clearHouses() {
        map.removeLayer(SNavHouseNumbers.target)
        map.removeLayer(SNavHouseNumbers.nearby)
    }
}
#endif
