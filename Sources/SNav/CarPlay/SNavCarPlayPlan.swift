import Foundation

/// What the car screen shows of a run (DESIGN N38), worked out without CarPlay so it can be checked on every platform:
/// the maneuver card's content, the travel estimates, the trip preview's choices and which alternative a choice drives.
/// `SNavCarPlay` turns it into CarPlay's templates.
public struct SNavCarPlayManeuver: Equatable {
    /// The maneuver's place in the route held (a new card when it changes).
    public var ref: SNavManeuverRef
    /// From most to least verbose; the toward names after the instruction when the sign has them (N31).
    public var instructionVariants: [String]
    /// SF Symbol of the maneuver (`SNavSymbols.maneuver`).
    public var symbol: String
    /// The exit number (CarPlay's `highwayExitLabel`).
    public var exitLabel: String?
    /// The lanes as CarPlay's lanes (N31): the angles of each lane's arrows, the one to highlight, preferred or only
    /// good. Empty when the maneuver has no lanes.
    public var lanes: [Lane]
    /// The maneuver's own length and time (its first estimates).
    public var lengthM: Double
    public var timeS: Double

    public struct Lane: Equatable {
        /// Degrees from straight ahead, negative to the left; the highlighted one not among them.
        public var angles: [Double]
        public var highlighted: Double?
        public var preferred: Bool
    }

    public init(ref: SNavManeuverRef, maneuver m: NavManeuver) {
        self.ref = ref
        var variants = [m.instruction]
        if let toward = m.sign?.towardText, !m.instruction.contains(toward) { variants.insert("\(m.instruction) · \(toward)", at: 0) }
        instructionVariants = variants.filter { !$0.isEmpty }
        symbol = SNavSymbols.maneuver(m.type)
        exitLabel = m.sign?.exitNumber
        lanes = (m.lanes ?? []).map { l in
            let h = l.highlighted
            return Lane(angles: l.arrows.filter { $0 != h }.map(\.angle), highlighted: h?.angle, preferred: l.isPreferred)
        }
        if lanes.allSatisfy({ $0.highlighted == nil }) { lanes = [] }
        lengthM = m.lengthM
        timeS = m.timeS
    }
}

/// The car screen's sums and choices.
public enum SNavCarPlayPlan {
    /// The next maneuver and the one after it (CarPlay shows up to two), from the progress.
    public static func upcoming(_ route: NavRoute, _ p: NavProgress) -> [SNavCarPlayManeuver] {
        guard p.leg < route.legs.count else { return [] }
        let ms = route.legs[p.leg].maneuvers
        var out: [SNavCarPlayManeuver] = []
        var i = p.maneuver + 1
        while i < ms.count && out.count < 2 {
            out.append(SNavCarPlayManeuver(ref: SNavManeuverRef(leg: p.leg, maneuver: i), maneuver: ms[i]))
            i += 1
        }
        return out
    }

    /// The time left to the next maneuver (s): its share of the current maneuver's time.
    public static func secondsToNext(_ route: NavRoute, _ p: NavProgress) -> Double {
        guard p.leg < route.legs.count, p.maneuver < route.legs[p.leg].maneuvers.count else { return 0 }
        let m = route.legs[p.leg].maneuvers[p.maneuver]
        guard m.lengthM > 0 else { return 0 }
        return max(0, m.timeS * min(1, p.toNextManeuverM / m.lengthM))
    }

    /// A distance as the car screen shows it: metres / kilometres, or feet / miles.
    public static func measurement(_ metres: Double, miles: Bool) -> Measurement<UnitLength> {
        if miles {
            let mi = metres / 1609.344
            if mi < 0.1 { return Measurement(value: ((metres * 3.28084) / 50).rounded() * 50, unit: .feet) }
            return Measurement(value: (mi * 10).rounded() / 10, unit: .miles)
        }
        if metres < 1000 { return Measurement(value: (metres / 10).rounded() * 10, unit: .meters) }
        return Measurement(value: (metres / 100).rounded() / 10, unit: .kilometers)
    }

    /// The lane guidance shows on the car screen from 1 km (0.6 mi) before the maneuver (N31).
    public static func lanesShown(_ p: NavProgress, miles: Bool) -> Bool {
        p.toNextManeuverM <= SNavGuidanceState.laneDistance(miles: miles)
    }
}

/// The trip preview's choices (DESIGN N35, N38): the route held first, then the alternatives, as offered when the
/// preview opened. Choosing one swaps it with the leg driven in the core (`choose_alternative`), so the core's index of
/// each choice is kept here.
public struct SNavTripChoices: Equatable {
    /// Each choice's time and length (the driven one's from the route, the others' from their alternatives) and its
    /// time against the first route held.
    public struct Choice: Equatable {
        public var timeS: Double
        public var lengthM: Double
        public var deltaTimeS: Double
        public var toll: Bool
        public var highway: Bool
        public var ferry: Bool
    }

    public private(set) var choices: [Choice]
    /// The choice driven now.
    public private(set) var driven = 0
    /// The core's alternative index holding each choice; nil for the one driven.
    private var slots: [Int?]

    /// The choices of `route`'s first leg and its alternatives.
    public init(firstLeg: NavLeg, alternatives: [AlternativeRoute]) {
        choices = [Choice(timeS: firstLeg.timeS, lengthM: firstLeg.lengthM, deltaTimeS: 0, toll: false, highway: false, ferry: false)]
            + alternatives.map { Choice(timeS: $0.timeS, lengthM: $0.lengthM, deltaTimeS: $0.deltaTimeS, toll: $0.toll, highway: $0.highway, ferry: $0.ferry) }
        slots = [nil] + alternatives.map { Optional($0.index) }
    }

    /// The core's alternative index to drive for choice `k` (nil: it is driven already, or no such choice); afterwards
    /// the choice is the driven one.
    public mutating func choose(_ k: Int) -> Int? {
        guard k >= 0, k < slots.count, k != driven, let core = slots[k] else { return nil }
        slots[driven] = core
        slots[k] = nil
        driven = k
        return core
    }
}
