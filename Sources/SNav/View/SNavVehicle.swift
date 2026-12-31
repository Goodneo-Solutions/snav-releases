import SwiftUI

/// The vehicle's figures as the views write them (DESIGN N86, N87): heights, widths and lengths "4.1 m" (one decimal,
/// "4 m" when whole) or, with miles, feet and inches "13′ 5″"; weights "26 t" or, with miles, US tons "28.7 tn".
public enum SNavVehicleFigures {
    /// US tons in a tonne.
    public static let usTonsPerTonne = 1.102311

    /// `x` with at most one decimal ("4.1", "4"); `comma` writes "4,1".
    public static func number(_ x: Double, comma: Bool = false) -> String {
        let r = (x * 10).rounded() / 10
        let s = r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)
        return comma ? s.replacingOccurrences(of: ".", with: ",") : s
    }

    /// A height, width or length on a chip.
    public static func length(_ metres: Double, miles: Bool) -> String {
        guard miles else { return "\(number(metres)) m" }
        let inches = Int((metres / 0.0254).rounded())
        return "\(inches / 12)′ \(inches % 12)″"
    }

    /// A weight on a chip.
    public static func weight(_ tonnes: Double, miles: Bool) -> String {
        miles ? "\(number(tonnes * usTonsPerTonne)) tn" : "\(number(tonnes)) t"
    }
}

public extension SNavTexts {
    /// The truck's profile (DESIGN N86): "4.1 m · 26 t · Hazmat" from what the route was asked for — height, gross
    /// weight, dangerous goods; nil when the costing is not `truck` or none of them was sent.
    func truckProfile(_ vehicle: NavVehicle?, costing: String?, miles: Bool) -> String? {
        guard (costing ?? vehicle?.costing) == "truck", let v = vehicle else { return nil }
        var parts: [String] = []
        if let h = v.heightM, h > 0 { parts.append(SNavVehicleFigures.length(h, miles: miles)) }
        if let w = v.weightT, w > 0 { parts.append(SNavVehicleFigures.weight(w, miles: miles)) }
        if v.hazmat == true { parts.append(hazmat) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// A limit's sign (DESIGN N87): "3.8 m" for a height, width or length, "40 t" for a weight or axle load,
    /// "Hazmat" for dangerous goods; nil for trucks (`hgv`: the sign alone).
    func restrictionSign(_ r: NavRestrictionAhead, miles: Bool) -> String? {
        switch r.kind {
        case "height", "width", "length": return r.value.map { SNavVehicleFigures.length($0, miles: miles) }
        case "weight", "axle_load": return r.value.map { SNavVehicleFigures.weight($0, miles: miles) }
        case "hazmat": return hazmat
        default: return nil
        }
    }

    /// The line said for a stretch the vehicle exceeds (DESIGN N87): "Height limit 3.8 metres ahead. Your vehicle is
    /// higher." — the figure in words, in feet or US tons with miles, with the language's decimal mark; "Restricted
    /// road ahead. …" for dangerous goods, trucks, or a limit without a figure.
    func restrictionLine(_ r: NavRestrictionAhead, miles: Bool) -> String {
        guard let v = r.value, v > 0 else { return restrictionOther }
        let len = miles ? unitFeet(SNavVehicleFigures.number(v / 0.3048, comma: decimalComma))
            : unitMetres(SNavVehicleFigures.number(v, comma: decimalComma))
        let wt = miles ? unitTons(SNavVehicleFigures.number(v * SNavVehicleFigures.usTonsPerTonne, comma: decimalComma))
            : unitTonnes(SNavVehicleFigures.number(v, comma: decimalComma))
        switch r.kind {
        case "height": return restrictionHeight(len)
        case "width": return restrictionWidth(len)
        case "length": return restrictionLength(len)
        case "weight": return restrictionWeight(wt)
        case "axle_load": return restrictionAxleLoad(wt)
        default: return restrictionOther
        }
    }
}

/// The limit ahead as the view's chip shows it (DESIGN N87): from 1 km before the stretch, its sign; red when the
/// vehicle exceeds it.
public struct SNavRestrictionChip: Equatable, Sendable {
    /// The chip shows from this far before the stretch (m).
    public static let showWithinM = 1000.0

    public var kind: String
    /// The sign's text ("3.8 m", "40 t", "Hazmat"); nil for the no-trucks sign alone.
    public var sign: String?
    public var exceeds: Bool
    public var distanceM: Double

    public init?(progress p: NavProgress, miles: Bool, texts: SNavTexts) {
        guard let r = p.restrictionAhead, r.distanceM <= Self.showWithinM else { return nil }
        kind = r.kind
        sign = texts.restrictionSign(r, miles: miles)
        exceeds = r.exceeds
        distanceM = r.distanceM
    }
}

/// The limit chip (DESIGN N87): the sign — a height, width or length between arrows, a weight, dangerous goods, a
/// no-trucks sign — and the distance; red when the vehicle exceeds it.
struct SNavRestrictionChipView: View {
    let chip: SNavRestrictionChip
    let distance: String

    private var symbol: String {
        switch chip.kind {
        case "height": return "arrow.up.and.down"
        case "width": return "arrow.left.and.right"
        case "length": return "arrow.left.and.right.square"
        case "weight", "axle_load": return "scalemass.fill"
        case "hazmat": return "exclamationmark.triangle.fill"
        default: return "truck.box.fill"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Image(systemName: symbol).font(.system(size: 16, weight: .bold))
                if chip.kind == "hgv" { Image(systemName: "nosign").font(.system(size: 26, weight: .regular)) }
            }
            .frame(width: 28, height: 28)
            if let sign = chip.sign { Text(sign).font(.system(size: 17, weight: .bold)).lineLimit(1) }
            Text(distance).font(.system(size: 14, weight: .semibold)).lineLimit(1).opacity(0.85)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 12).fill(chip.exceeds ? SNavSpeedometerView.red : Color(red: 0x37 / 255, green: 0x41 / 255, blue: 0x51 / 255)))
        .shadow(radius: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([chip.sign, distance].compactMap { $0 }.joined(separator: ", "))
    }
}

/// The lane for full cars the route is on, as the view's chip shows it (DESIGN N101) when no limit is shown: "HOV 2+",
/// with a toll "HOT 3+", as on the road's signs.
public struct SNavHovLaneChip: Equatable, Sendable {
    public var text: String
    /// What the screen reader says.
    public var label: String

    public init?(progress p: NavProgress, texts: SNavTexts) {
        guard let h = p.hovLane else { return nil }
        text = "\(h.toll ? "HOT" : "HOV") \(h.people)+"
        label = h.toll ? texts.carpoolLaneToll(h.people) : texts.carpoolLane(h.people)
    }
}

/// The chip of a lane for full cars (DESIGN N101): the lane's diamond and its sign.
struct SNavHovLaneChipView: View {
    let chip: SNavHovLaneChip

    private struct Diamond: Shape {
        func path(in r: CGRect) -> Path {
            Path { p in
                p.move(to: CGPoint(x: r.midX, y: r.minY))
                p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
                p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
                p.addLine(to: CGPoint(x: r.minX, y: r.midY))
                p.closeSubpath()
            }
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Diamond().stroke(style: StrokeStyle(lineWidth: 2.5, lineJoin: .round)).frame(width: 13, height: 22)
            Text(chip.text).font(.system(size: 17, weight: .bold)).lineLimit(1)
        }
        .foregroundColor(Color(red: 0x11 / 255, green: 0x18 / 255, blue: 0x27 / 255))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
        .shadow(radius: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chip.label)
    }
}

/// The truck's profile chip (DESIGN N86): in the overview and the settings sheet.
struct SNavTruckChipView: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "truck.box.fill").font(.system(size: 14, weight: .bold))
            Text(text).font(.system(size: 15, weight: .semibold)).lineLimit(1)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color(red: 0x1F / 255, green: 0x29 / 255, blue: 0x37 / 255)))
        .shadow(radius: 2)
        .accessibilityElement(children: .combine)
    }
}
