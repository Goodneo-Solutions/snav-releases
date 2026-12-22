import Foundation

/// The lock screen's next stop (DESIGN N93) as the Live Activity shows it: the content state of
/// `SNavLiveActivityAttributes`. On every platform (macOS has no Live Activity, but the value and its texts are plain
/// Swift), so a Widget Extension that imports only `SNavLiveActivity` reads it.
public struct SNavLiveActivityContent: Codable, Hashable, Sendable {
    /// "Stop 4", the run's end label, or the app's own (`NavLockScreen.stopLabel`).
    public var stopLabel: String
    public var stopNumber: Int?
    /// Left to the stop along the route (m).
    public var distanceM: Double
    /// Left to the stop (s).
    public var etaS: Double
    /// When the vehicle is at the stop.
    public var arrival: Date
    /// sPath's maneuver type of the next maneuver (Valhalla's), nil when none.
    public var maneuverType: Int?
    /// Its instruction, in the route's language.
    public var maneuverText: String?
    /// Left to it (m).
    public var maneuverDistanceM: Double?
    /// The stops left, the end not counted.
    public var stopsLeft: Int
    /// Distances in miles and feet instead of kilometres and metres.
    public var miles: Bool

    public init(stopLabel: String, stopNumber: Int? = nil, distanceM: Double, etaS: Double, arrival: Date, maneuverType: Int? = nil,
                maneuverText: String? = nil, maneuverDistanceM: Double? = nil, stopsLeft: Int, miles: Bool = false) {
        self.stopLabel = stopLabel; self.stopNumber = stopNumber; self.distanceM = distanceM; self.etaS = etaS; self.arrival = arrival
        self.maneuverType = maneuverType; self.maneuverText = maneuverText; self.maneuverDistanceM = maneuverDistanceM
        self.stopsLeft = stopsLeft; self.miles = miles
    }
}

/// The lock screen's texts (DESIGN N93), the same on the Live Activity, the Android notification and the plugins.
public enum SNavLockScreenFormat {
    /// A distance as the lock screen shows it: "300 m", "1.2 km", "12 km"; with `miles`, "500 ft", "0.4 mi", "12 mi".
    public static func distance(_ meters: Double, miles: Bool) -> String {
        let m = max(0, meters)
        if miles {
            let mi = m / 1609.344
            if mi < 0.1 {
                let ft = Int((m * 3.28084 / 50).rounded()) * 50
                return "\(max(ft, 0)) ft"
            }
            return mi < 10 ? String(format: "%.1f mi", mi) : "\(Int(mi.rounded())) mi"
        }
        if m < 1000 {
            let r = m < 100 ? Int((m / 10).rounded()) * 10 : Int((m / 50).rounded()) * 50
            return r >= 1000 ? "1.0 km" : "\(r) m"
        }
        let km = m / 1000
        return km < 10 ? String(format: "%.1f km", km) : "\(Int(km.rounded())) km"
    }

    /// The next maneuver's line: "In 300 m: Turn right onto Main Street", or the instruction alone without a
    /// distance; nil without an instruction.
    public static func maneuverLine(_ instruction: String?, distanceM: Double?, miles: Bool) -> String? {
        guard let text = instruction, !text.isEmpty else { return nil }
        guard let d = distanceM else { return text }
        return "In \(distance(d, miles: miles)): \(text)"
    }

    /// "1 stop left", "3 stops left"; nil for none.
    public static func stopsLeft(_ n: Int) -> String? {
        if n <= 0 { return nil }
        return n == 1 ? "1 stop left" : "\(n) stops left"
    }

    /// sPath's maneuver types (Valhalla's) as an SF Symbol (as the guidance view's `SNavSymbols.maneuver`).
    public static func symbol(_ type: Int?) -> String {
        guard let type else { return "arrow.up" }
        switch type {
        case 4, 5, 6: return "flag.checkered"
        case 9, 18, 20, 23: return "arrow.up.right"
        case 10: return "arrow.turn.up.right"
        case 11: return "arrow.down.right"
        case 12: return "arrow.uturn.right"
        case 13: return "arrow.uturn.left"
        case 14: return "arrow.down.left"
        case 15: return "arrow.turn.up.left"
        case 16, 19, 21, 24: return "arrow.up.left"
        case 25, 37, 38: return "arrow.merge"
        case 26, 27: return "arrow.triangle.turn.up.right.circle"
        case 28, 29: return "ferry"
        default: return "arrow.up"
        }
    }
}
