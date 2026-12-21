import SwiftUI
#if os(iOS)
import AudioToolbox
import SMap
#elseif os(macOS)
import AppKit
#endif

/// The speed limit badge (DESIGN N32): the number in the run's units (km/h or mph), the sign's shape (a red ring in
/// km/h, a white rectangle "SPEED LIMIT" in miles) and red while speeding.
public struct SNavSpeedLimit: Equatable, Sendable {
    public var value: Int
    public var miles: Bool
    public var speeding: Bool

    public init(kph: Double, miles: Bool, speeding: Bool) {
        value = Int((miles ? kph / 1.609344 : kph).rounded())
        self.miles = miles
        self.speeding = speeding
    }
}

/// The speedometer (DESIGN N56): the vehicle's speed in the run's units (km/h or mph), red while speeding.
public struct SNavSpeedometer: Equatable, Sendable {
    public var value: Int
    public var miles: Bool
    public var speeding: Bool

    /// `metresPerSecond` the last fix's speed; a negative one is unknown.
    public init?(metresPerSecond: Double?, miles: Bool, speeding: Bool) {
        guard let v = metresPerSecond, v >= 0, v.isFinite else { return nil }
        value = Int((miles ? v * 3.6 / 1.609344 : v * 3.6).rounded())
        self.miles = miles
        self.speeding = speeding
    }

    /// The unit written under the number (not translated).
    public var unit: String { miles ? "mph" : "km/h" }
}

/// The speed camera chip (DESIGN N59): the camera ahead (its kind, distance and limit) or, with none ahead, the average
/// speed check the vehicle is in (its limit and the distance to its end when known); red while speeding near it.
public struct SNavCameraChip: Equatable, Sendable {
    /// The camera ahead; nil when the chip shows the average check only.
    public var kind: NavCameraKind?
    /// To the camera, or to the average check's end (m); nil unknown.
    public var distanceM: Double?
    /// The limit badge (the camera's, else the check's), nil unknown.
    public var limit: SNavSpeedLimit?
    /// Inside an average speed check.
    public var averageZone: Bool
    public var speeding: Bool

    public init?(progress p: NavProgress, miles: Bool, speeding: Bool) {
        let zone = p.averageZone
        if let c = p.camera {
            kind = c.kind
            distanceM = c.distanceM
            let kph = c.limitKph ?? zone?.limitKph
            limit = kph.flatMap { $0 > 0 ? SNavSpeedLimit(kph: $0, miles: miles, speeding: speeding) : nil }
        } else if let z = zone {
            kind = nil
            distanceM = z.distanceLeftM
            limit = z.limitKph.flatMap { $0 > 0 ? SNavSpeedLimit(kph: $0, miles: miles, speeding: speeding) : nil }
        } else {
            return nil
        }
        averageZone = zone != nil
        self.speeding = speeding
    }
}

/// What the guidance view shows of the commercial round at one moment (DESIGN N31–N35, N41), worked out without a view
/// so it can be checked: free drive, offline, the exit and toward names, the lane strip, the limit badge, the way back
/// to the route and the alternatives.
public struct SNavGuidanceState: Equatable {
    public var freeDrive = false
    /// "Offline" on the banner (N34).
    public var offline = false
    /// The next maneuver's exit number and toward names (N31).
    public var exitNumber: String?
    public var toward: String?
    /// The lane strip (N31): shown from 1 km (0.6 mi) before the maneuver or from its alert; nil hidden.
    public var lanes: [NavLane]?
    public var speedLimit: SNavSpeedLimit?
    /// Off the route with no connection (N34): the arrow's angle against the vehicle's heading (degrees, clockwise) and
    /// the distance.
    public var returnArrowDeg: Double?
    public var returnDistanceM: Double?
    /// The alternatives that can be chosen (N35).
    public var alternatives: [AlternativeRoute] = []
    /// The road's name in free drive (N41).
    public var roadName: String?
    /// The vehicle's speed (N56), nil when the last fix had none.
    public var speedometer: SNavSpeedometer?
    /// The camera chip (N57, N59): only with `cameras`, while a camera is ahead or the vehicle is in an average check.
    public var camera: SNavCameraChip?

    /// The lane strip shows from this far before the maneuver (m): 1 km, or 0.6 mi in miles.
    public static func laneDistance(miles: Bool) -> Double { miles ? 0.6 * 1609.344 : 1000 }

    public init() {}

    /// `alerted`: the maneuver (leg, index) whose alert was spoken last.
    public init(state: NavState, progress: NavProgress?, online: Bool, speeding: Speeding?, alternatives: [AlternativeRoute],
                miles: Bool, alerted: SNavManeuverRef? = nil, speedMps: Double? = nil, cameras: Bool = false) {
        freeDrive = state == .freeDrive
        offline = !online
        self.alternatives = (state == .guiding || state == .rerouting) ? alternatives : []
        guard let p = progress else { return }
        if let kph = p.speedLimitKph, kph > 0 { speedLimit = SNavSpeedLimit(kph: kph, miles: miles, speeding: speeding != nil) }
        // On a bicycle or on foot (DESIGN N85): no speedometer (the core gives no limit, cameras or lanes then).
        if (state == .guiding || state == .freeDrive || state == .rerouting) && !p.slowCosting {
            speedometer = SNavSpeedometer(metresPerSecond: speedMps, miles: miles, speeding: speeding != nil)
        }
        if cameras { camera = SNavCameraChip(progress: p, miles: miles, speeding: speeding != nil) }
        if freeDrive {
            roadName = p.roadName.flatMap { $0.isEmpty ? nil : $0 }
            return
        }
        exitNumber = p.sign?.exitNumber
        toward = p.sign?.towardText
        if let l = p.lanes, !l.isEmpty, l.contains(where: \.isTaken) {
            let near = p.toNextManeuverM <= Self.laneDistance(miles: miles)
            let wasAlerted = alerted == SNavManeuverRef(leg: p.leg, maneuver: p.maneuver + 1)
            if near || wasAlerted { lanes = l }
        }
        if let r = p.returnToRoute {
            returnDistanceM = r.distanceM
            returnArrowDeg = ((r.bearingDeg - p.snapped.bearing).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180
        }
    }
}

/// A maneuver of the route: its leg and its index in the leg.
public struct SNavManeuverRef: Equatable, Hashable, Sendable {
    public var leg: Int
    public var maneuver: Int
    public init(leg: Int, maneuver: Int) { self.leg = leg; self.maneuver = maneuver }
}

/// SF Symbols for lane arrows and maneuvers (the guidance view, CarPlay's images).
public enum SNavSymbols {
    public static func lane(_ a: NavLaneArrow) -> String {
        switch a {
        case .through: return "arrow.up"
        case .slightLeft, .mergeToLeft: return "arrow.up.left"
        case .left: return "arrow.turn.up.left"
        case .sharpLeft: return "arrow.down.left"
        case .reverse: return "arrow.uturn.down"
        case .slightRight, .mergeToRight: return "arrow.up.right"
        case .right: return "arrow.turn.up.right"
        case .sharpRight: return "arrow.down.right"
        }
    }

    /// sPath's maneuver types (Valhalla's) as a symbol.
    public static func maneuver(_ type: Int) -> String {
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

/// The lane strip (DESIGN N31): one arrow per lane, the lanes to take white, the others dimmed.
struct SNavLaneStrip: View {
    let lanes: [NavLane]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(lanes.enumerated()), id: \.offset) { i, lane in
                if i > 0 { Rectangle().fill(Color.white.opacity(0.35)).frame(width: 1, height: 30) }
                ZStack {
                    ForEach(lane.arrows, id: \.rawValue) { a in
                        Image(systemName: SNavSymbols.lane(a))
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(lane.highlighted == a ? .white : Color.white.opacity(0.35))
                    }
                }
                .frame(width: 40, height: 36)
            }
        }
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(red: 0x17 / 255, green: 0x2B / 255, blue: 0x6B / 255)))
        .accessibilityHidden(true)
    }
}

/// The speed limit badge (DESIGN N32).
struct SNavSpeedBadge: View {
    let limit: SNavSpeedLimit
    let texts: SNavTexts

    var body: some View {
        Group {
            if limit.miles {
                VStack(spacing: 0) {
                    Text(texts.speedLimitSign)
                        .font(.system(size: 8, weight: .bold))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                    Text("\(limit.value)").font(.system(size: 24, weight: .bold))
                }
                .foregroundColor(limit.speeding ? .white : .black)
                .frame(width: 52, height: 64)
                .background(RoundedRectangle(cornerRadius: 6).fill(limit.speeding ? Color(red: 0.86, green: 0.15, blue: 0.15) : .white))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.black, lineWidth: 2).padding(3))
            } else {
                Text("\(limit.value)")
                    .font(.system(size: 22, weight: .bold))
                    .minimumScaleFactor(0.6)
                    .foregroundColor(limit.speeding ? .white : .black)
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(limit.speeding ? Color(red: 0.86, green: 0.15, blue: 0.15) : .white))
                    .overlay(Circle().stroke(Color(red: 0.86, green: 0.15, blue: 0.15), lineWidth: 6).padding(1))
            }
        }
        .shadow(radius: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(texts.speedLimit) \(limit.value)")
    }
}

/// The speedometer (DESIGN N56): the number in the run's units, the unit under it; red while speeding.
struct SNavSpeedometerView: View {
    let speed: SNavSpeedometer

    static let red = Color(red: 0.86, green: 0.15, blue: 0.15)

    var body: some View {
        VStack(spacing: 0) {
            Text("\(speed.value)").font(.system(size: 22, weight: .bold)).minimumScaleFactor(0.6).lineLimit(1)
            Text(speed.unit).font(.system(size: 10, weight: .semibold))
        }
        .foregroundColor(speed.speeding ? .white : .black)
        .frame(width: 56, height: 56)
        .background(RoundedRectangle(cornerRadius: 12).fill(speed.speeding ? Self.red : .white))
        .shadow(radius: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(speed.value) \(speed.unit)")
    }
}

/// The speedometer beside the limit badge (N56): the badge first when known.
struct SNavSpeedCluster: View {
    let limit: SNavSpeedLimit?
    let speed: SNavSpeedometer?
    let texts: SNavTexts

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if let limit { SNavSpeedBadge(limit: limit, texts: texts) }
            if let speed { SNavSpeedometerView(speed: speed) }
        }
    }
}

/// The speed camera chip (DESIGN N59): a camera glyph, the distance and the limit badge when known; red while
/// speeding near it. Inside an average check with no camera ahead: "Average speed check".
struct SNavCameraChipView: View {
    let chip: SNavCameraChip
    let distance: String?
    let texts: SNavTexts

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "camera.fill").font(.system(size: 18, weight: .bold))
            VStack(alignment: .leading, spacing: 0) {
                if chip.kind == nil { Text(texts.averageSpeedCheck).font(.system(size: 12, weight: .semibold)).lineLimit(1) }
                if let distance { Text(distance).font(.system(size: 16, weight: .bold)).lineLimit(1) }
            }
            if let limit = chip.limit { SNavSpeedBadge(limit: limit, texts: texts).scaleEffect(0.7).frame(width: 40, height: limit.miles ? 46 : 40) }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 12).fill(chip.speeding ? SNavSpeedometerView.red : Color(red: 0x17 / 255, green: 0x2B / 255, blue: 0x6B / 255)))
        .shadow(radius: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([chip.kind == nil ? texts.averageSpeedCheck : texts.speedCameraAhead, distance, chip.limit.map { "\(texts.speedLimit) \($0.value)" }]
            .compactMap { $0 }.joined(separator: ", "))
    }
}

/// A traffic event's card (DESIGN N62), as the view shows it after a tap on its icon: the feed's title as given, its
/// description, and — when the feed gives them — the time ("start – end", local) and the delay ("+N min").
public struct SNavTrafficCard: Equatable {
    public var title: String
    public var description: String?
    public var time: String?
    public var delay: String?

    public init(title: String, description: String? = nil, time: String? = nil, delay: String? = nil) {
        self.title = title; self.description = description; self.time = time; self.delay = delay
    }

    public init(_ e: NavTrafficEvent, texts: SNavTexts, now: Date = Date(), timeZone: TimeZone = .current) {
        title = e.title.isEmpty ? texts.trafficLine(kind: e.kind) : e.title
        description = e.description.flatMap { $0.isEmpty ? nil : $0 }
        time = texts.trafficTime(startsAt: e.startsAt, endsAt: e.endsAt, now: now, timeZone: timeZone)
        delay = texts.trafficDelay(e.delayS)
    }
}

struct SNavTrafficCardView: View {
    let card: SNavTrafficCard
    let texts: SNavTexts
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(card.title).font(.system(size: 16, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                if let d = card.description { Text(d).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true) }
                if card.time != nil || card.delay != nil {
                    HStack(spacing: 8) {
                        if let t = card.time { Text(t).font(.system(size: 13)).foregroundColor(.secondary) }
                        if let d = card.delay {
                            Text(d).font(.system(size: 13, weight: .bold)).foregroundColor(Color(red: 0xEA / 255, green: 0x43 / 255, blue: 0x35 / 255))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).padding(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(texts.exit)
        }
        .foregroundColor(.black)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
        .shadow(radius: 4)
        .accessibilityElement(children: .contain)
    }
}

/// The note under the banner after a reroute for traffic (DESIGN N64): "Faster route: traffic ahead".
struct SNavTrafficNoteView: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "car.2.fill").font(.system(size: 14, weight: .bold))
            Text(text).font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(red: 0x15 / 255, green: 0x80 / 255, blue: 0x3D / 255)))
        .shadow(radius: 3)
        .accessibilityElement(children: .combine)
    }
}

/// The way back to the route while off it with no connection (DESIGN N34).
struct SNavReturnCard: View {
    let arrowDeg: Double
    let distance: String
    let texts: SNavTexts

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.up")
                .font(.system(size: 22, weight: .bold))
                .rotationEffect(.degrees(arrowDeg))
            Text(texts.returnToRoute).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading)
            Text(distance).fontWeight(.bold)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(red: 0xC2 / 255, green: 0x41 / 255, blue: 0x0C / 255)))
        .shadow(radius: 4)
    }
}

/// The alternatives' choices (DESIGN N35): "+N min" for each, a tap drives it (the map's grey lines choose too).
struct SNavAlternativeChips: View {
    let alternatives: [AlternativeRoute]
    let texts: SNavTexts
    let choose: (Int) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(alternatives, id: \.index) { a in
                Button { choose(a.index) } label: {
                    Text(texts.alternativeDelta(a))
                        .fontWeight(.semibold)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white))
                        .overlay(Capsule().stroke(Color(red: 0x9C / 255, green: 0xA3 / 255, blue: 0xAF / 255), lineWidth: 2))
                        .foregroundColor(Color(red: 0x37 / 255, green: 0x41 / 255, blue: 0x51 / 255))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }
}

/// A round control of the guidance view over the map (the voice button, the close control): a white disc 44 points
/// across with a shadow, an SF Symbol in it, `label` its name for VoiceOver.
public struct SNavRoundButton: View {
    public let symbol: String
    public let label: String
    public var color: Color
    public let action: () -> Void

    public init(symbol: String, label: String, color: Color = Color(red: 0x1F / 255, green: 0x29 / 255, blue: 0x37 / 255), action: @escaping () -> Void) {
        self.symbol = symbol; self.label = label; self.color = color; self.action = action
    }

    public static let size: CGFloat = 44

    public var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(color)
                .frame(width: Self.size, height: Self.size)
                .background(Circle().fill(Color.white))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .shadow(color: Color.black.opacity(0.2), radius: 3, x: 0, y: 2)
        .accessibilityLabel(label)
    }
}

/// The voice button: a speaker with its waves while the voice is on, crossed out while it is muted. A tap asks for the
/// other (`onChanged` gets the new `muted`); its name is what the tap does (`SNavTexts.mute` / `SNavTexts.unmute`).
public struct SNavVoiceButton: View {
    public let muted: Bool
    public let texts: SNavTexts
    public let onChanged: (Bool) -> Void

    public init(muted: Bool, texts: SNavTexts = SNavTexts(), onChanged: @escaping (_ muted: Bool) -> Void) {
        self.muted = muted; self.texts = texts; self.onChanged = onChanged
    }

    /// The button's symbol and name for `muted`.
    public static func symbol(muted: Bool) -> String { muted ? "speaker.slash.fill" : "speaker.wave.2.fill" }
    public static func label(muted: Bool, texts: SNavTexts) -> String { muted ? texts.unmute : texts.mute }

    public var body: some View {
        SNavRoundButton(symbol: Self.symbol(muted: muted), label: Self.label(muted: muted, texts: texts),
                        color: muted ? Color(red: 0x9C / 255, green: 0xA3 / 255, blue: 0xAF / 255) : Color(red: 0x1F / 255, green: 0x29 / 255, blue: 0x37 / 255)) {
            onChanged(!muted)
        }
    }
}

/// The close control of the guidance view: a cross; its name is `SNavTexts.exit`.
public struct SNavExitButton: View {
    public let texts: SNavTexts
    public let action: () -> Void

    public init(texts: SNavTexts = SNavTexts(), action: @escaping () -> Void) { self.texts = texts; self.action = action }

    public var body: some View { SNavRoundButton(symbol: "xmark", label: texts.exit, action: action) }
}

/// The back-to-the-vehicle button of the guidance view (DESIGN N53, N66), drawn as Google Maps draws it: a white pill
/// 44 points high with the navigation arrow in blue and "Re-center" (`SNavTexts.recenterShort`) in dark text, a shadow
/// as the other controls; its accessibility name is the long `SNavTexts.recenter`. Shown while the map does not follow.
public struct SNavRecenterButton: View {
    public let texts: SNavTexts
    public let action: () -> Void

    public init(texts: SNavTexts = SNavTexts(), action: @escaping () -> Void) { self.texts = texts; self.action = action }

    /// The glyph's colour (#2563eb, the route's blue) and the text's (#1f2937).
    static let color = Color(red: 0x25 / 255, green: 0x63 / 255, blue: 0xEB / 255)
    static let textColor = Color(red: 0x1F / 255, green: 0x29 / 255, blue: 0x37 / 255)

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                ZStack {
                    SNavRecenterArrow().fill(Self.color)
                    SNavRecenterArrow().stroke(Self.color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                }
                .frame(width: 32, height: 32)
                Text(texts.recenterShort)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Self.textColor)
                    .lineLimit(1)
            }
            .padding(.leading, 8)
            .padding(.trailing, 16)
            .frame(height: SNavRoundButton.size)
            .background(Capsule().fill(Color.white))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .shadow(color: Color.black.opacity(0.2), radius: 3, x: 0, y: 2)
        .accessibilityLabel(texts.recenter)
    }
}

/// The overview control (DESIGN N67): a round control with a route between two points; blue while the overview shows.
/// Its name is `SNavTexts.overview`.
public struct SNavOverviewButton: View {
    public let active: Bool
    public let texts: SNavTexts
    public let action: () -> Void

    public init(active: Bool = false, texts: SNavTexts = SNavTexts(), action: @escaping () -> Void) {
        self.active = active; self.texts = texts; self.action = action
    }

    /// The glyph: a route line between two pins.
    public static let symbol = "point.topleft.down.curvedto.point.bottomright.up"

    public var body: some View {
        SNavRoundButton(symbol: Self.symbol, label: texts.overview,
                        color: active ? SNavRecenterButton.color : Color(red: 0x1F / 255, green: 0x29 / 255, blue: 0x37 / 255), action: action)
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// The settings control (DESIGN N70): a round control with a gear; its name is `SNavTexts.settings`.
public struct SNavSettingsButton: View {
    public let texts: SNavTexts
    public let action: () -> Void

    public init(texts: SNavTexts = SNavTexts(), action: @escaping () -> Void) { self.texts = texts; self.action = action }

    public var body: some View { SNavRoundButton(symbol: "gearshape.fill", label: texts.settings, action: action) }
}

/// The driver's settings while driving (DESIGN N70), as the settings sheet shows them and `onSettingsChanged` tells
/// them: the voice, the speedometer, speed camera alerts, their voice and live traffic on the route.
public struct SNavSettings: Equatable, Sendable {
    public var voice: Bool
    public var speedometer: Bool
    public var speedCameras: Bool
    public var speedCameraVoice: Bool
    public var trafficOnRoute: Bool

    public init(voice: Bool, speedometer: Bool, speedCameras: Bool, speedCameraVoice: Bool, trafficOnRoute: Bool) {
        self.voice = voice; self.speedometer = speedometer; self.speedCameras = speedCameras
        self.speedCameraVoice = speedCameraVoice; self.trafficOnRoute = trafficOnRoute
    }
}

/// One switch of the settings sheet (N70).
enum SNavSettingsRow: String, CaseIterable {
    case voice, speedometer, speedCameras, speedCameraVoice, trafficOnRoute

    func label(_ t: SNavTexts) -> String {
        switch self {
        case .voice: return t.voiceGuidance
        case .speedometer: return t.speedometerSetting
        case .speedCameras: return t.speedCameraAlerts
        case .speedCameraVoice: return t.speedCameraVoiceSetting
        case .trafficOnRoute: return t.trafficOnRouteSetting
        }
    }

    /// The rows the sheet shows: the camera voice only while cameras are on, live traffic only when the route lets the
    /// driver see it and the app allows it.
    static func shown(_ s: SNavSettings, traffic: Bool) -> [SNavSettingsRow] {
        allCases.filter {
            switch $0 {
            case .speedCameraVoice: return s.speedCameras
            case .trafficOnRoute: return traffic
            default: return true
            }
        }
    }
}

extension SNavSettings {
    subscript(row: SNavSettingsRow) -> Bool {
        get {
            switch row {
            case .voice: return voice
            case .speedometer: return speedometer
            case .speedCameras: return speedCameras
            case .speedCameraVoice: return speedCameraVoice
            case .trafficOnRoute: return trafficOnRoute
            }
        }
        set {
            switch row {
            case .voice: voice = newValue
            case .speedometer: speedometer = newValue
            case .speedCameras: speedCameras = newValue
            case .speedCameraVoice: speedCameraVoice = newValue
            case .trafficOnRoute: trafficOnRoute = newValue
            }
        }
    }
}

/// The settings sheet (DESIGN N70): a white sheet at the bottom titled "Navigation settings" with its switches, each
/// applied at once (`onChange` gets the row and its new value); a tap outside or a swipe down closes it.
struct SNavSettingsSheet: View {
    let settings: SNavSettings
    let traffic: Bool
    /// The truck's profile (DESIGN N86), under the title; nil for none.
    var truck: String? = nil
    let texts: SNavTexts
    let onChange: (SNavSettingsRow, Bool) -> Void
    let close: () -> Void
    @State private var drag: CGFloat = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.25).ignoresSafeArea().onTapGesture(perform: close)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(Color.gray.opacity(0.4)).frame(width: 36, height: 5).frame(maxWidth: .infinity).padding(.bottom, 6)
                    .accessibilityHidden(true)
                Text(texts.settings).font(.system(size: 18, weight: .bold)).padding(.bottom, 6)
                    .accessibilityAddTraits(.isHeader)
                if let truck { SNavTruckChipView(text: truck).padding(.bottom, 6) }
                ForEach(SNavSettingsRow.shown(settings, traffic: traffic), id: \.self) { row in
                    Toggle(row.label(texts), isOn: Binding(get: { settings[row] }, set: { onChange(row, $0) }))
                        .font(.system(size: 16))
                        .toggleStyle(.switch)
                        .tint(SNavRecenterButton.color)
                        .padding(.vertical, 6)
                }
            }
            .foregroundColor(.black)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 20)
            .frame(maxWidth: 560)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color.white).ignoresSafeArea(edges: .bottom))
            .shadow(radius: 8)
            .offset(y: max(0, drag))
            .gesture(DragGesture()
                .onChanged { drag = $0.translation.height }
                .onEnded { e in
                    if e.translation.height > 80 { close() }
                    drag = 0
                })
        }
    }
}

/// The navigation arrow of the back-to-the-vehicle button: `M22 11.5L30.5 31.5L22 27L13.5 31.5Z` in a 44 × 44 box,
/// scaled to the frame (the Web SDK's glyph).
struct SNavRecenterArrow: Shape {
    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 44
        let ox = rect.minX + (rect.width - 44 * k) / 2, oy = rect.minY + (rect.height - 44 * k) / 2
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * k, y: oy + y * k) }
        var path = Path()
        path.move(to: p(22, 11.5))
        path.addLine(to: p(30.5, 31.5))
        path.addLine(to: p(22, 27))
        path.addLine(to: p(13.5, 31.5))
        path.closeSubpath()
        return path
    }
}

/// A short chime when the speeding starts (DESIGN N32, `speedingChime`, off by default).
enum SNavChime {
    static func play() {
        #if os(iOS)
        AudioServicesPlaySystemSound(1057)
        #elseif os(macOS)
        NSSound.beep()
        #endif
    }
}

