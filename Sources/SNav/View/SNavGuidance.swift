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

    /// The lane strip shows from this far before the maneuver (m): 1 km, or 0.6 mi in miles.
    public static func laneDistance(miles: Bool) -> Double { miles ? 0.6 * 1609.344 : 1000 }

    public init() {}

    /// `alerted`: the maneuver (leg, index) whose alert was spoken last.
    public init(state: NavState, progress: NavProgress?, online: Bool, speeding: Speeding?, alternatives: [AlternativeRoute],
                miles: Bool, alerted: SNavManeuverRef? = nil) {
        freeDrive = state == .freeDrive
        offline = !online
        self.alternatives = (state == .guiding || state == .rerouting) ? alternatives : []
        guard let p = progress else { return }
        if let kph = p.speedLimitKph, kph > 0 { speedLimit = SNavSpeedLimit(kph: kph, miles: miles, speeding: speeding != nil) }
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

/// The back-to-the-vehicle button of the guidance view (DESIGN N53): round as the voice button, with a navigation arrow
/// pointing up in the route's dark blue; its name is `SNavTexts.recenter`. Shown while the map does not follow.
public struct SNavRecenterButton: View {
    public let texts: SNavTexts
    public let action: () -> Void

    public init(texts: SNavTexts = SNavTexts(), action: @escaping () -> Void) { self.texts = texts; self.action = action }

    /// The glyph's colour, fill and outline (#1e3a8a).
    static let color = Color(red: 0x1E / 255, green: 0x3A / 255, blue: 0x8A / 255)

    public var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color.white)
                SNavRecenterArrow().fill(Self.color)
                SNavRecenterArrow().stroke(Self.color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
            .frame(width: SNavRoundButton.size, height: SNavRoundButton.size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .shadow(color: Color.black.opacity(0.2), radius: 3, x: 0, y: 2)
        .accessibilityLabel(texts.recenter)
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

