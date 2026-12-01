import Combine
import Foundation

/// What the app tells about a stop for the car screen (DESIGN N44). sNav knows no orders (N29): every field is the
/// app's own text, already in the driver's language — `items` e.g. "3 parcels", `timeWindow` e.g. "10:00–12:00".
/// `number` is the stop's number as the app writes it (nil: `NavStop.stopNumber`); `title` a name for the stop (a
/// business, a building), shown with the number; `extraLines` any more lines, shown on the stop card after the fields.
public struct SNavCarStopInfo: Equatable, Sendable {
    public var number: String?
    public var title: String?
    public var address: String?
    public var items: String?
    public var timeWindow: String?
    public var notes: String?
    public var recipient: String?
    public var phone: String?
    public var extraLines: [String]

    public init(number: String? = nil, title: String? = nil, address: String? = nil, items: String? = nil,
                timeWindow: String? = nil, notes: String? = nil, recipient: String? = nil, phone: String? = nil,
                extraLines: [String] = []) {
        self.number = number
        self.title = title
        self.address = address
        self.items = items
        self.timeWindow = timeWindow
        self.notes = notes
        self.recipient = recipient
        self.phone = phone
        self.extraLines = extraLines
    }
}

/// The fields of the stop card the driver turns on or off (N44).
public enum SNavCarField: String, CaseIterable, Sendable {
    case number, address, items
    case timeWindow = "time_window"
    case notes
    // Passengers see the car screen: off until the driver turns them on.
    case recipient, phone

    public var defaultOn: Bool { self != .recipient && self != .phone }
}

/// The driver's choice for the car screen (N44): `level` 1 navigation only, 2 navigation and the current stop (the
/// default), 3 the same and the list of stops; and which fields the stop card shows.
public struct SNavCarDisplay: Equatable, Sendable {
    public var level: Int
    public var fields: Set<SNavCarField>

    public init(level: Int = 2, fields: Set<SNavCarField> = Set(SNavCarField.allCases.filter(\.defaultOn))) {
        self.level = min(3, max(1, level))
        self.fields = fields
    }

    public func shows(_ f: SNavCarField) -> Bool { fields.contains(f) }
    /// Level 2 or 3: the current stop on the car screen.
    public var showsStop: Bool { level >= 2 }
    /// Level 3: the list of stops too.
    public var showsList: Bool { level >= 3 }

    public func with(level: Int) -> SNavCarDisplay { SNavCarDisplay(level: level, fields: fields) }
    public func with(_ f: SNavCarField, _ on: Bool) -> SNavCarDisplay {
        var c = self
        if on { c.fields.insert(f) } else { c.fields.remove(f) }
        return c
    }
}

/// The driver's choice for the car screen, kept on the device (N44: one per app install) in `UserDefaults` under
/// `snav.car.level` (integer) and `snav.car.<field>` (booleans) — keys the Flutter plugin and the React Native module
/// write too. Published: the car screen and the settings view follow every change, also from another writer.
@MainActor
public final class SNavCarDisplaySettings: ObservableObject {
    /// The app's one settings object (`UserDefaults.standard`).
    public static let shared = SNavCarDisplaySettings()

    public static let levelKey = "snav.car.level"
    public static func key(_ f: SNavCarField) -> String { "snav.car.\(f.rawValue)" }

    public let defaults: UserDefaults
    @Published public private(set) var display: SNavCarDisplay
    private var observer: NSObjectProtocol?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        display = SNavCarDisplaySettings.read(defaults)
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    deinit {
        if let o = observer { NotificationCenter.default.removeObserver(o) }
    }

    static func read(_ d: UserDefaults) -> SNavCarDisplay {
        let level = d.object(forKey: levelKey) as? Int ?? 2
        let fields = SNavCarField.allCases.filter { f in (d.object(forKey: key(f)) as? Bool) ?? f.defaultOn }
        return SNavCarDisplay(level: level, fields: Set(fields))
    }

    /// Reads the stored choice again (done by itself when `UserDefaults` says it changed).
    public func reload() {
        let now = SNavCarDisplaySettings.read(defaults)
        if now != display { display = now }
    }

    /// Writes the whole choice.
    public func set(_ d: SNavCarDisplay) {
        defaults.set(d.level, forKey: SNavCarDisplaySettings.levelKey)
        for f in SNavCarField.allCases { defaults.set(d.shows(f), forKey: SNavCarDisplaySettings.key(f)) }
        if d != display { display = d }
    }

    public var level: Int {
        get { display.level }
        set { set(display.with(level: newValue)) }
    }

    public func isOn(_ f: SNavCarField) -> Bool { display.shows(f) }
    public func set(_ f: SNavCarField, _ on: Bool) { set(display.with(f, on)) }
}

/// The car screen's rules for the stop information (N44), the same on CarPlay and Android Auto: the line under the
/// maneuver, the stop card's title and rows, the list's rows, and when the list and the Call button may show. The
/// platforms' limits win: every text is cut to them.
public enum SNavCarInfoPlan {
    /// The list of stops only while parked or below 8 km/h.
    public static let listMaxSpeed = 8 / 3.6
    /// Parked: below 2 km/h (a fix's speed at a standstill is rarely exactly 0).
    public static let parkedMaxSpeed = 2 / 3.6
    public static let lineMax = 60
    public static let rowMax = 120
    public static let titleMax = 50

    /// `text` cut to `max` characters with an ellipsis; blanks and line breaks folded to one space.
    public static func cut(_ text: String, _ max: Int) -> String {
        let t = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if t.count <= max { return t }
        if max <= 1 { return "…" }
        return String(t.prefix(max - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func text(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// The app's information for `stop`, or only its number when the app gives none.
    public static func info(_ stop: NavStop, _ provider: ((String) -> SNavCarStopInfo?)?) -> SNavCarStopInfo {
        var i = provider?(stop.id) ?? SNavCarStopInfo()
        if i.number == nil, let n = stop.stopNumber { i.number = String(n) }
        return i
    }

    /// The stop's name: "Stop 3 · title", the title alone, or `fallback`.
    public static func title(_ info: SNavCarStopInfo, _ d: SNavCarDisplay, stopLabel: (String) -> String, fallback: String) -> String {
        let parts = [text(info.number).flatMap { d.shows(.number) ? stopLabel($0) : nil }, text(info.title)].compactMap { $0 }
        return cut(parts.isEmpty ? fallback : parts.joined(separator: " · "), titleMax)
    }

    /// The line under the maneuver while driving (level 2 and 3): number, title, address and items as turned on; nil
    /// at level 1 or with nothing to say. The minutes left are the travel estimate's, beside it.
    public static func line(_ info: SNavCarStopInfo, _ d: SNavCarDisplay, stopLabel: (String) -> String) -> String? {
        guard d.showsStop else { return nil }
        let parts = [
            text(info.number).flatMap { d.shows(.number) ? stopLabel($0) : nil },
            text(info.title),
            text(info.address).flatMap { d.shows(.address) ? $0 : nil },
            text(info.items).flatMap { d.shows(.items) ? $0 : nil },
        ].compactMap { $0 }
        return parts.isEmpty ? nil : cut(parts.joined(separator: " · "), lineMax)
    }

    /// A row of the stop card: the field (nil for one of the app's extra lines) and its text.
    public struct Row: Equatable, Sendable {
        public var field: SNavCarField?
        public var text: String
    }

    /// The stop card's rows: the fields turned on that the app filled, in order, then the app's extra lines.
    public static func rows(_ info: SNavCarStopInfo, _ d: SNavCarDisplay) -> [Row] {
        var out: [Row] = []
        func add(_ f: SNavCarField, _ v: String?) { if d.shows(f), let t = text(v) { out.append(Row(field: f, text: cut(t, rowMax))) } }
        add(.address, info.address)
        add(.items, info.items)
        add(.timeWindow, info.timeWindow)
        add(.notes, info.notes)
        add(.recipient, info.recipient)
        add(.phone, info.phone)
        for l in info.extraLines { if let t = text(l) { out.append(Row(field: nil, text: cut(t, rowMax))) } }
        return out
    }

    /// The list of stops may open: level 3, and the last fix said parked or below 8 km/h (unknown speed: no).
    public static func listAllowed(_ d: SNavCarDisplay, speed: Double?) -> Bool {
        guard d.showsList, let s = speed else { return false }
        return s < listMaxSpeed
    }

    /// Parked: the last fix's speed below 2 km/h (unknown speed: no).
    public static func parked(_ speed: Double?) -> Bool { speed.map { $0 < parkedMaxSpeed } ?? false }

    /// The number Call dials: the phone field on, a number given, parked; else nil.
    public static func callNumber(_ info: SNavCarStopInfo, _ d: SNavCarDisplay, speed: Double?) -> String? {
        guard d.showsStop, d.shows(.phone), parked(speed), let p = info.phone else { return nil }
        let digits = String(p.filter { $0.isASCII && ($0.isNumber || "+*#,;".contains($0)) })
        return digits.contains(where: \.isNumber) ? digits : nil
    }

    /// A stop's state in the list.
    public enum ListState: Equatable, Sendable { case next, atStop, pending, completed, skipped }

    /// A row of the list of stops: the stop, its title (number and address), its state and seconds to it.
    public struct ListRow: Equatable, Sendable {
        public var stopId: String
        public var title: String
        public var state: ListState
        public var eta: Double?
    }

    /// The list of stops (level 3): every stop of the run in its order with its state; the stops still ahead carry
    /// their ETA. Cut to `max` rows around the stops ahead (finished ones first to go).
    public static func listRows(stops: [NavStop], states: [StopStatus], stopsLeft: [NavStop], etas: [Double],
                                provider: ((String) -> SNavCarStopInfo?)?, display d: SNavCarDisplay,
                                stopLabel: (String) -> String, fallback: (NavStop) -> String, max: Int) -> [ListRow] {
        guard max > 0 else { return [] }
        var stateOf: [String: StopState] = [:]
        for s in states { stateOf[s.id] = s.state }
        var etaOf: [String: Double] = [:]
        for (i, s) in stopsLeft.enumerated() where i < etas.count { etaOf[s.id] = etas[i] }
        let next = stopsLeft.first?.id
        let rows = stops.map { s -> ListRow in
            let i = info(s, provider)
            let parts = [text(i.number).flatMap { d.shows(.number) ? stopLabel($0) : nil },
                         text(i.address).flatMap { d.shows(.address) ? $0 : nil } ?? text(i.title)].compactMap { $0 }
            let st: ListState
            switch stateOf[s.id] {
            case .done: st = .completed
            case .skipped: st = .skipped
            case .awaiting: st = .atStop
            default: st = s.id == next ? .next : .pending
            }
            return ListRow(stopId: s.id, title: cut(parts.isEmpty ? fallback(s) : parts.joined(separator: " · "), titleMax), state: st, eta: etaOf[s.id])
        }
        if rows.count <= max { return rows }
        let firstOpen = rows.firstIndex { $0.state != .completed && $0.state != .skipped } ?? rows.count
        let from = Swift.max(0, Swift.min(firstOpen, rows.count - max))
        return Array(rows[from..<(from + max)])
    }
}
