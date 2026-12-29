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
    /// The texts in the run's language, as the app built them (0.2.59; the Widget Extension knows no run language); nil
    /// from an older app: `SNavLockScreenFormat`'s English.
    public var distanceText: String?
    public var maneuverLine: String?
    public var stopsLeftText: String?

    public init(stopLabel: String, stopNumber: Int? = nil, distanceM: Double, etaS: Double, arrival: Date, maneuverType: Int? = nil,
                maneuverText: String? = nil, maneuverDistanceM: Double? = nil, stopsLeft: Int, miles: Bool = false) {
        self.stopLabel = stopLabel; self.stopNumber = stopNumber; self.distanceM = distanceM; self.etaS = etaS; self.arrival = arrival
        self.maneuverType = maneuverType; self.maneuverText = maneuverText; self.maneuverDistanceM = maneuverDistanceM
        self.stopsLeft = stopsLeft; self.miles = miles
    }

    /// The same content with its texts in `language` (a locale tag such as `de-DE`).
    public func localized(_ language: String) -> SNavLiveActivityContent {
        var c = self
        c.distanceText = SNavLockScreenFormat.distance(distanceM, miles: miles, language: language)
        c.maneuverLine = SNavLockScreenFormat.maneuverLine(maneuverText, distanceM: maneuverDistanceM, miles: miles, language: language)
        c.stopsLeftText = SNavLockScreenFormat.stopsLeft(stopsLeft, language: language)
        return c
    }

    var shownDistance: String { distanceText ?? SNavLockScreenFormat.distance(distanceM, miles: miles) }
    var shownManeuver: String? { maneuverLine ?? SNavLockScreenFormat.maneuverLine(maneuverText, distanceM: maneuverDistanceM, miles: miles) }
    var shownStopsLeft: String? { stopsLeftText ?? SNavLockScreenFormat.stopsLeft(stopsLeft) }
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

    // MARK: in the run's language (0.2.59)

    /// `distance` with the decimals as `language` writes them ("1,2 km").
    public static func distance(_ meters: Double, miles: Bool, language: String) -> String {
        let s = distance(meters, miles: miles)
        let k = key(language)
        return k == "en" || k.hasPrefix("zh") ? s : s.replacingOccurrences(of: ".", with: ",")
    }

    /// `maneuverLine` in `language`: "In 300 m: Rechts abbiegen.", "300 m后：右转".
    public static func maneuverLine(_ instruction: String?, distanceM: Double?, miles: Bool, language: String) -> String? {
        guard let text = instruction, !text.isEmpty else { return nil }
        guard let d = distanceM else { return text }
        // The distance first: an instruction is never searched for a placeholder.
        let parts = words(language).inDistance.components(separatedBy: "{m}")
        return parts[0].replacingOccurrences(of: "{d}", with: distance(d, miles: miles, language: language)) + text
    }

    /// `stopsLeft` in `language`, in its plural form; nil for none.
    public static func stopsLeft(_ n: Int, language: String) -> String? {
        if n <= 0 { return nil }
        let w = words(language)
        let d10 = n % 10, d100 = n % 100
        let slavicFew = (2...4).contains(d10) && !(12...14).contains(d100)
        let one: Bool, few: Bool
        switch key(language) {
        case "pl": (one, few) = (n == 1, slavicFew)
        case "cs", "sk": (one, few) = (n == 1, (2...4).contains(n))
        case "sr": (one, few) = (d10 == 1 && d100 != 11, slavicFew)
        default: (one, few) = (n == 1, false)
        }
        let form = (one ? w.one : few ? w.few : nil) ?? w.many
        return form.replacingOccurrences(of: "{n}", with: String(n))
    }

    private struct Words {
        let inDistance: String
        let one: String?
        let few: String?
        let many: String
    }

    /// The table's key for a locale tag: its language, Chinese by script or region; English for one sNav has not.
    private static func key(_ language: String) -> String {
        let parts = language.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-").map(String.init)
        guard let lang = parts.first else { return "en" }
        if lang == "zh" { return parts.dropFirst().contains { ["hant", "tw", "hk", "mo"].contains($0) } ? "zh-Hant" : "zh-Hans" }
        return table[lang] == nil ? "en" : lang
    }

    private static func words(_ language: String) -> Words { table[key(language)]! }

    /// Here and not in SNav's `Localizable.strings`: a Widget Extension links this target alone. The words are the Android
    /// SDK's (`strings_lockscreen.xml`, `snav_stops_left`).
    private static let table: [String: Words] = [
        "en": Words(inDistance: "In {d}: {m}", one: "{n} stop left", few: nil, many: "{n} stops left"),
        "zh-Hans": Words(inDistance: "{d}后：{m}", one: nil, few: nil, many: "剩余 {n} 站"),
        "zh-Hant": Words(inDistance: "{d}後：{m}", one: nil, few: nil, many: "剩餘 {n} 站"),
        "de": Words(inDistance: "In {d}: {m}", one: "Noch {n} Stopp", few: nil, many: "Noch {n} Stopps"),
        "es": Words(inDistance: "En {d}: {m}", one: "Queda {n} parada", few: nil, many: "Quedan {n} paradas"),
        "fr": Words(inDistance: "Dans {d} : {m}", one: "{n} arrêt restant", few: nil, many: "{n} arrêts restants"),
        "it": Words(inDistance: "Tra {d}: {m}", one: "{n} fermata rimanente", few: nil, many: "{n} fermate rimanenti"),
        "nl": Words(inDistance: "Over {d}: {m}", one: "Nog {n} stop", few: nil, many: "Nog {n} stops"),
        "pt": Words(inDistance: "Em {d}: {m}", one: "Falta {n} paragem", few: nil, many: "Faltam {n} paragens"),
        "sr": Words(inDistance: "Za {d}: {m}", one: "Preostalo {n} stajalište", few: "Preostala {n} stajališta", many: "Preostalo {n} stajališta"),
        "hu": Words(inDistance: "{d} múlva: {m}", one: nil, few: nil, many: "Még {n} megálló"),
        "pl": Words(inDistance: "Za {d}: {m}", one: "Pozostał {n} przystanek", few: "Pozostały {n} przystanki", many: "Pozostało {n} przystanków"),
        "sk": Words(inDistance: "O {d}: {m}", one: "Zostáva {n} zastávka", few: "Zostávajú {n} zastávky", many: "Zostáva {n} zastávok"),
        "cs": Words(inDistance: "Za {d}: {m}", one: "Zbývá {n} zastávka", few: "Zbývají {n} zastávky", many: "Zbývá {n} zastávek"),
    ]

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
