import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// How the guidance view shows continuous mode (DESIGN N27, N26): every switch on by default. Nothing of it shows
/// with the controller's continuous mode off.
public struct SNavContinuousOptions {
    /// The approach card under the maneuver banner (N24).
    public var showApproach = true
    /// The arrival panel with the app's action for each stop awaiting it (N25).
    public var showArrival = true
    /// Spoken lines, in the route's language, after any maneuver text being spoken.
    public var speakApproach = true
    public var speakArrival = true
    public var speakLeftUnfinished = true
    /// A prompt when the vehicle leaves a stop still awaiting the app (N26). Without it the stop simply stays the
    /// target and guidance leads back to it.
    public var promptLeftUnfinished = true
    /// The prompt's choices, left to right (confirm first); empty: "Go back" (the stop stays the target) and "Skip"
    /// (every stop of the place left unfinished skipped). A choice is called for each stop of that place.
    public var leftUnfinishedChoices: [SNavChoice] = []
    /// The arrival panel's height: dragged by the driver from half the screen (default), full screen, or fixed.
    public var arrivalHeight: SNavPanelHeight = .adjustable(.half)
    /// Where the arrival panel goes: at the bottom, at the side, or (default) at the side when the view is wide and
    /// at the bottom otherwise (a Mac window, an iPad in landscape).
    public var arrivalPlacement: SNavPanelPlacement = .automatic

    public init() {}
}

/// One choice of the left-unfinished prompt: its label and what it does with the stop. The prompt closes after it.
public struct SNavChoice {
    public var label: String
    public var action: (NavStop) -> Void
    public init(_ label: String, action: @escaping (NavStop) -> Void) { self.label = label; self.action = action }
}

/// The heights the driver drags the arrival panel to.
public enum SNavPanelDetent: Int, CaseIterable, Comparable, Sendable {
    /// Only its title row.
    case folded
    case small
    case half
    case large
    case full

    /// The share of the view's height (folded: the title row only).
    var share: CGFloat {
        switch self {
        case .folded: return 0
        case .small: return 0.3
        case .half: return 0.5
        case .large: return 0.75
        case .full: return 1
        }
    }

    public static func < (a: SNavPanelDetent, b: SNavPanelDetent) -> Bool { a.rawValue < b.rawValue }
}

/// The arrival panel's height (N27).
public enum SNavPanelHeight: Equatable, Sendable {
    /// Dragged by the driver, starting at this detent.
    case adjustable(SNavPanelDetent)
    /// The whole view; the driver may still fold it.
    case full
    /// This many points; the driver may still fold it.
    case fixed(CGFloat)
}

public enum SNavPanelPlacement: Equatable, Sendable { case automatic, bottom, side }

/// The arrival panel's geometry, worked out without a view (tests): the height of a detent in a view `height` tall,
/// and the detent a drag ends at.
enum SNavPanelMath {
    static let titleHeight: CGFloat = 56

    static func height(_ d: SNavPanelDetent, in height: CGFloat) -> CGFloat {
        d == .folded ? titleHeight : max(titleHeight, height * d.share)
    }

    /// The detent nearest to where the drag would come to rest (`predicted` height).
    static func detent(after predicted: CGFloat, in height: CGFloat) -> SNavPanelDetent {
        SNavPanelDetent.allCases.min { abs(Self.height($0, in: height) - predicted) < abs(Self.height($1, in: height) - predicted) } ?? .half
    }

    /// The panel's height at rest at `detent` with the app's `height`, in a view `viewHeight` tall.
    static func restHeight(_ detent: SNavPanelDetent, height: SNavPanelHeight, in viewHeight: CGFloat) -> CGFloat {
        if detent == .folded { return titleHeight }
        switch height {
        case .adjustable: return Self.height(detent, in: viewHeight)
        case .full: return viewHeight
        case .fixed(let h): return min(viewHeight, max(titleHeight, h))
        }
    }

    static func side(_ placement: SNavPanelPlacement, size: CGSize) -> Bool {
        switch placement {
        case .side: return true
        case .bottom: return false
        case .automatic: return size.width > size.height * 1.2 && size.width >= 700
        }
    }
}

/// The approach card under the banner (N27): the stop, its distance, and the app's content; folds to one line.
struct SNavApproachCard: View {
    let approach: StopApproach
    let distance: String
    let texts: SNavTexts
    let content: AnyView?
    @Binding var folded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "mappin.circle.fill").foregroundColor(Color(red: 0x25 / 255, green: 0x63 / 255, blue: 0xEB / 255))
                Text(texts.approaching(texts.stopName(approach.stop))).fontWeight(.semibold)
                Spacer(minLength: 4)
                Text(distance).foregroundColor(.secondary)
                if content != nil {
                    Button { folded.toggle() } label: {
                        Image(systemName: folded ? "chevron.down" : "chevron.up")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(folded ? texts.show : texts.hide)
                }
            }
            if !folded, let content { content }
        }
        .foregroundColor(.black)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
        .shadow(radius: 4)
    }
}

/// The left-unfinished prompt (N26), one for the place: its stops, the distance from them and the app's choices, each
/// called for every stop of the place.
struct SNavLeftPrompt: View {
    let left: StopLeftUnfinished
    /// Every stop of the place still awaiting when the prompt came; empty: the stop of `left`.
    let stops: [NavStop]
    let distance: String
    let texts: SNavTexts
    let choices: [SNavChoice]
    let close: () -> Void

    private var place: [NavStop] { stops.isEmpty ? [left.stop] : stops }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(texts.leftUnfinished(place.map { texts.stopName($0) }.joined(separator: ", "))).fontWeight(.semibold)
                Spacer(minLength: 4)
                Text(distance).foregroundColor(.secondary)
            }
            HStack(spacing: 8) {
                ForEach(choices.indices, id: \.self) { i in
                    Button(choices[i].label) {
                        for s in place { choices[i].action(s) }
                        close()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(i == 0 ? Color(red: 0x25 / 255, green: 0x63 / 255, blue: 0xEB / 255) : Color(white: 0.92)))
                    .foregroundColor(i == 0 ? .white : .black)
                    .buttonStyle(.plain)
                }
            }
        }
        .foregroundColor(.black)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(red: 0xFD / 255, green: 0x7E / 255, blue: 0x14 / 255), lineWidth: 2))
        .shadow(radius: 4)
    }
}

/// The arrival panel (N27): a sheet over the map with a title row and, for each stop awaiting the app, the app's
/// content — or, without it, sNav's own once for the place: its stops, their orders, Done (every stop completed) and
/// Skip (every stop skipped). The driver drags it between its detents or folds it; a side panel on a wide view.
struct SNavArrivalPanel: View {
    let stops: [NavStop]
    let texts: SNavTexts
    let height: SNavPanelHeight
    let side: Bool
    let size: CGSize
    let content: ((NavStop) -> AnyView)?
    /// The side of the road the stop lies on (DESIGN N80), shown as a chip under the title; nil unknown.
    var arrivalSide: String? = nil
    /// Done / Skip of sNav's own content: every stop of the place.
    let complete: ([NavStop]) -> Void
    let skip: ([NavStop]) -> Void
    @Binding var detent: SNavPanelDetent
    @State private var drag: CGFloat = 0

    private var title: String { texts.arrivedAt(stops.map { texts.stopName($0) }.joined(separator: ", ")) }

    /// The panel's height at rest.
    private var restHeight: CGFloat { SNavPanelMath.restHeight(detent, height: height, in: size.height) }

    var body: some View {
        if side { sidePanel } else { bottomSheet }
    }

    private var bottomSheet: some View {
        let h = min(size.height, max(SNavPanelMath.titleHeight, restHeight - drag))
        return VStack(spacing: 0) {
            titleRow
                .contentShape(Rectangle())
                .gesture(dragGesture)
            if h > SNavPanelMath.titleHeight + 8 { stopList }
            Spacer(minLength: 0)
        }
        .frame(height: h, alignment: .top)
        .frame(maxWidth: .infinity)
        .background(RoundedCornersShape(radius: 16).fill(Color.white))
        .shadow(radius: 10)
    }

    private var sidePanel: some View {
        VStack(spacing: 0) {
            titleRow
            if detent != .folded { stopList }
            Spacer(minLength: 0)
        }
        .frame(width: min(420, max(300, size.width * 0.36)))
        .frame(maxHeight: detent == .folded ? SNavPanelMath.titleHeight : .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.white))
        .shadow(radius: 10)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { drag = $0.translation.height }
            .onEnded { v in
                let predicted = restHeight - v.predictedEndTranslation.height
                drag = 0
                switch height {
                case .adjustable:
                    withAnimation(.easeOut(duration: 0.2)) { detent = SNavPanelMath.detent(after: predicted, in: size.height) }
                case .full, .fixed:
                    // Only open or folded.
                    withAnimation(.easeOut(duration: 0.2)) { detent = predicted < restHeight / 2 ? .folded : .half }
                }
            }
    }

    private var titleRow: some View {
        VStack(spacing: 4) {
            if !side {
                Capsule().fill(Color(white: 0.8)).frame(width: 40, height: 5).padding(.top, 6)
            }
            HStack {
                Text(title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                if let s = arrivalSide { SNavSideChip(side: s, texts: texts, onBanner: false).layoutPriority(1) }
                Spacer()
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { detent = detent == .folded ? openDetent : .folded }
                } label: {
                    Image(systemName: detent == .folded ? (side ? "chevron.down" : "chevron.up") : (side ? "chevron.up" : "chevron.down"))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(detent == .folded ? texts.show : texts.hide)
            }
            .padding(.horizontal, 16)
            .padding(.top, side ? 14 : 0)
        }
        .foregroundColor(.black)
        .frame(height: SNavPanelMath.titleHeight, alignment: .top)
    }

    private var openDetent: SNavPanelDetent {
        if case .adjustable(let d) = height, d != .folded { return d }
        return .half
    }

    private var stopList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let content {
                    ForEach(stops, id: \.id) { s in
                        content(s)
                        if s.id != stops.last?.id { Divider() }
                    }
                } else {
                    defaultContent
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .foregroundColor(.black)
    }

    /// sNav's own content while the app gives none, once for the place: its stops with their orders, Done (left:
    /// every stop completed) and Skip (right: every stop skipped).
    private var defaultContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(stops, id: \.id) { s in
                HStack {
                    Text(texts.stopName(s)).fontWeight(.semibold)
                    Spacer()
                    if !s.orderIds.isEmpty { Text(texts.orders(s.orderIds.count)).foregroundColor(.secondary) }
                }
            }
            HStack(spacing: 8) {
                Button(texts.done) { complete(stops) }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0x15 / 255, green: 0x80 / 255, blue: 0x3D / 255)))
                    .foregroundColor(.white)
                    .buttonStyle(.plain)
                Button(texts.skip) { skip(stops) }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.92)))
                    .foregroundColor(.black)
                    .buttonStyle(.plain)
            }
        }
    }
}

/// Top corners rounded (the bottom sheet).
struct RoundedCornersShape: Shape {
    let radius: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + radius))
        p.addArc(center: CGPoint(x: r.minX + radius, y: r.minY + radius), radius: radius, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.addLine(to: CGPoint(x: r.maxX - radius, y: r.minY))
        p.addArc(center: CGPoint(x: r.maxX - radius, y: r.minY + radius), radius: radius, startAngle: .degrees(270), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

#if os(iOS)
/// An app's UIKit view in a slot (`SNavView.arrivalSlotUIView`, `approachSlotUIView`).
struct SNavHostedView: UIViewRepresentable {
    let make: () -> UIView
    func makeUIView(context: Context) -> UIView { make() }
    func updateUIView(_ view: UIView, context: Context) {}
}
#elseif os(macOS)
/// An app's AppKit view in a slot (`SNavView.arrivalSlotNSView`, `approachSlotNSView`).
struct SNavHostedView: NSViewRepresentable {
    let make: () -> NSView
    func makeNSView(context: Context) -> NSView { make() }
    func updateNSView(_ view: NSView, context: Context) {}
}
#endif
