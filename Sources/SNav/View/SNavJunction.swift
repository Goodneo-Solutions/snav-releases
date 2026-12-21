import SwiftUI

// The side of the stop (DESIGN N80) and the junction card (N82), worked out without a view so they can be checked, and
// drawn as the guidance view's default parts.

/// The junction ahead as the card draws it (DESIGN N82), from what sPath gave — never from guessed geometry. Handed to
/// the app's `junctionCardBuilder`.
public struct SNavJunction: Equatable {
    /// The next maneuver (a ramp, exit, fork, merge, types 17–25, or a roundabout's entry, 26).
    public var maneuver: NavManeuver
    /// Its lanes and sign, as the progress carries them (nil when sPath gave none).
    public var lanes: [NavLane]?
    public var sign: NavSign?
    /// To the maneuver (m).
    public var distanceM: Double
    /// A roundabout's entry (type 26).
    public var roundabout: Bool { maneuver.type == 26 }
    /// The roundabout's exit as an ordinal in the label language ("2nd exit"), nil when sPath gave no count.
    public var exitLabel: String?
    /// The way out of a roundabout (degrees, clockwise from straight up, the way in at the bottom): the turn from
    /// `bearing_before` to `bearing_after`, in (−180, 180]; nil without both bearings.
    public var exitAngle: Double?

    public init(maneuver: NavManeuver, lanes: [NavLane]?, sign: NavSign?, distanceM: Double, exitLabel: String?, exitAngle: Double?) {
        self.maneuver = maneuver; self.lanes = lanes; self.sign = sign; self.distanceM = distanceM
        self.exitLabel = exitLabel; self.exitAngle = exitAngle
    }

    /// The card for the progress `p` on `route` (N82): nil unless the core marks a junction (`p.junction`) and sPath
    /// gave something to draw — lanes or a sign for an exit / fork / ramp / merge, bearings or the exit count for a
    /// roundabout.
    public init?(route: NavRoute, progress p: NavProgress, texts: SNavTexts) {
        guard p.junction, let m = SNavMapPlan.nextManeuver(route, p), m.isJunction else { return nil }
        maneuver = m
        distanceM = p.toNextManeuverM
        if m.type == 26 {
            lanes = nil
            sign = nil
            exitLabel = m.roundaboutExitCount.map { texts.roundaboutExit($0) }
            exitAngle = Self.exitAngle(before: m.bearingBefore, after: m.bearingAfter)
            if exitLabel == nil && exitAngle == nil { return nil }
        } else {
            let l = p.lanes.flatMap { $0.isEmpty ? nil : $0 }
            let s = p.sign.flatMap { $0.exitNumbers.isEmpty && $0.toward.isEmpty && $0.branches.isEmpty ? nil : $0 }
            if l == nil && s == nil { return nil }
            lanes = l
            sign = s
            exitLabel = nil
            exitAngle = nil
        }
    }

    /// The turn from `before` to `after` (degrees, clockwise), in (−180, 180]; nil without both.
    public static func exitAngle(before: Double?, after: Double?) -> Double? {
        guard let b = before, let a = after else { return nil }
        var d = (a - b).truncatingRemainder(dividingBy: 360)
        if d <= -180 { d += 360 }
        if d > 180 { d -= 360 }
        return d
    }

    /// The exit number plate ("12A"), nil when the sign has none.
    public var exitNumber: String? { sign?.exitNumber }
    /// The "toward" names, else the branches ("Laval / Montréal"), nil when none.
    public var toward: String? { sign?.towardText }
}

/// The side of the stop on screen (DESIGN N80).
public enum SNavArrivalSide {
    /// The side the chip shows with the banner: the progress's `arrivalSide` while the next maneuver is the leg's
    /// arrival (its last maneuver, a destination); nil otherwise or when unknown.
    public static func banner(route: NavRoute?, progress p: NavProgress?) -> String? {
        guard let p, let side = p.arrivalSide, let r = route, r.legs.indices.contains(p.leg) else { return nil }
        let ms = r.legs[p.leg].maneuvers
        let next = p.maneuver + 1
        guard next == ms.count - 1, ms[next].isDestination else { return nil }
        return side == "left" || side == "right" ? side : nil
    }

    /// The side the arrival panel shows: the progress's, else the leg's; nil when unknown.
    public static func arrival(route: NavRoute?, progress p: NavProgress?) -> String? {
        let s = p?.arrivalSide ?? p.flatMap { p in route.flatMap { r in r.legs.indices.contains(p.leg) ? r.legs[p.leg].arrivalSide : nil } }
        return s == "left" || s == "right" ? s : nil
    }
}

/// The side chip (DESIGN N80): an arrow and "On the left" / "On the right".
public struct SNavSideChip: View {
    public let side: String
    public let texts: SNavTexts
    /// Light: on the blue banner; else dark on white (the arrival panel).
    public var onBanner: Bool

    public init(side: String, texts: SNavTexts = SNavTexts(), onBanner: Bool = true) {
        self.side = side; self.texts = texts; self.onBanner = onBanner
    }

    public var body: some View {
        if let label = texts.arrivalSide(side) {
            HStack(spacing: 4) {
                Image(systemName: side == "left" ? "arrow.left" : "arrow.right").font(.system(size: 13, weight: .bold))
                Text(label).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundColor(onBanner ? Color(red: 0x1E / 255, green: 0x3A / 255, blue: 0x8A / 255) : .white)
            .background(Capsule().fill(onBanner ? Color.white : Color(red: 0x1E / 255, green: 0x3A / 255, blue: 0x8A / 255)))
            .accessibilityElement(children: .combine)
        }
    }
}

/// The junction card (DESIGN N82), under the banner while the junction view shows.
public struct SNavJunctionCard: View {
    public let junction: SNavJunction
    public let texts: SNavTexts

    public init(junction: SNavJunction, texts: SNavTexts = SNavTexts()) { self.junction = junction; self.texts = texts }

    static let background = Color(red: 0x17 / 255, green: 0x2B / 255, blue: 0x6B / 255)

    public var body: some View {
        VStack(spacing: 10) {
            if junction.roundabout {
                SNavRoundaboutArt(exitAngle: junction.exitAngle)
                    .frame(width: 120, height: 120)
                if let l = junction.exitLabel {
                    Text(l).font(.system(size: 18, weight: .bold))
                }
            } else {
                if junction.exitNumber != nil || junction.toward != nil {
                    HStack(spacing: 8) {
                        if let n = junction.exitNumber {
                            Text(n)
                                .font(.system(size: 18, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color(red: 0xFA / 255, green: 0xCC / 255, blue: 0x15 / 255)))
                        }
                        if let t = junction.toward {
                            Text(t).font(.system(size: 17, weight: .semibold)).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                }
                if let lanes = junction.lanes {
                    SNavLargeLanes(lanes: lanes)
                }
            }
        }
        .foregroundColor(.white)
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Self.background))
        .shadow(radius: 4)
        .accessibilityElement(children: .combine)
    }
}

/// The lanes large (N82): the lane strip's art at twice its size, the lanes to take white.
struct SNavLargeLanes: View {
    let lanes: [NavLane]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(lanes.enumerated()), id: \.offset) { i, lane in
                if i > 0 { Rectangle().fill(Color.white.opacity(0.35)).frame(width: 2, height: 56) }
                ZStack {
                    ForEach(lane.arrows, id: \.rawValue) { a in
                        Image(systemName: SNavSymbols.lane(a))
                            .font(.system(size: 40, weight: .bold))
                            .foregroundColor(lane.highlighted == a ? .white : Color.white.opacity(0.3))
                    }
                }
                .frame(width: 64, height: 64)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A roundabout (N82): the ring, the way in from the bottom, the way out at `exitAngle` (clockwise from straight up)
/// highlighted with its arrow head; no arm out when the angle is unknown. The other exits are not drawn.
struct SNavRoundaboutArt: View {
    let exitAngle: Double?

    /// The end of the arm out in a unit square (centre 0.5, 0.5): the ring's radius 0.25, the arm to 0.47.
    static func armEnd(_ angle: Double, length: Double = 0.47) -> CGPoint {
        let r = angle * .pi / 180
        return CGPoint(x: 0.5 + length * sin(r), y: 0.5 - length * cos(r))
    }

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            let c = CGPoint(x: s / 2, y: s / 2)
            let ring = s * 0.25
            ZStack {
                Circle().stroke(Color.white.opacity(0.45), lineWidth: s * 0.09)
                    .frame(width: ring * 2, height: ring * 2)
                    .position(c)
                // The way in, from the bottom edge to the ring.
                Path { p in
                    p.move(to: CGPoint(x: c.x, y: s))
                    p.addLine(to: CGPoint(x: c.x, y: c.y + ring))
                }
                .stroke(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: s * 0.09, lineCap: .butt))
                if let a = exitAngle {
                    let start = Self.armEnd(a, length: 0.25), end = Self.armEnd(a, length: 0.44)
                    let tip = Self.armEnd(a, length: 0.5)
                    Path { p in
                        p.move(to: CGPoint(x: start.x * s, y: start.y * s))
                        p.addLine(to: CGPoint(x: end.x * s, y: end.y * s))
                    }
                    .stroke(Color.white, style: StrokeStyle(lineWidth: s * 0.1, lineCap: .butt))
                    // The arrow head.
                    let r = a * .pi / 180, w = s * 0.09
                    Path { p in
                        p.move(to: CGPoint(x: tip.x * s, y: tip.y * s))
                        p.addLine(to: CGPoint(x: end.x * s + w * cos(r), y: end.y * s + w * sin(r)))
                        p.addLine(to: CGPoint(x: end.x * s - w * cos(r), y: end.y * s - w * sin(r)))
                        p.closeSubpath()
                    }
                    .fill(Color.white)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
