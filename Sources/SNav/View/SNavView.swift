import Combine
import SwiftUI
#if os(iOS)
import SMap
import UIKit
#elseif os(macOS)
import AppKit
import SMapMac
#endif

/// Keeps the guidance view's map binding, voice and subscriptions for as long as the view is shown.
@MainActor
final class SNavViewModel: ObservableObject {
    var binding: SNavMapBinding?
    var speaker: SNavSpeaker?
    var bag = Set<AnyCancellable>()
    @Published var muted = false {
        didSet { speaker?.muted = muted }
    }

    func appear(nav: NavController, voice: Bool, positions: AnyPublisher<NavFix, Never>?, onArrive: ((NavStop) -> Void)?) {
        guard bag.isEmpty else { return }
        positions?.receive(on: DispatchQueue.main).sink { [weak nav] f in nav?.update(f) }.store(in: &bag)
        nav.onArrive.sink { onArrive?($0) }.store(in: &bag)
        if voice, speaker == nil {
            let s = SNavSpeaker(nav: nav)
            s.muted = muted
            s.attach()
            speaker = s
        }
    }

    func bind(_ surface: SNavMapSurface, nav: NavController, bottomInset: Double) {
        guard binding == nil else { return }
        let b = SNavMapBinding(surface: surface, nav: nav)
        b.bottomInset = bottomInset
        binding = b
        Task { try? await b.attach() }
    }

    func disappear() {
        bag.removeAll()
        speaker?.detach()
        speaker = nil
        if let b = binding { Task { await b.detach() } }
        binding = nil
    }
}

/// The guidance screen (DESIGN N10, N15): the map following the driver, the next maneuver with its distance on top,
/// the ETA, time and distance left and the stops at the bottom, the faster-route offer, and the voice. The app gives
/// it a started `NavController`, the positions (`positions`, from its own location service, background included,
/// N12 — or it calls `nav.update` itself) and the map options (key, style: `.navigation` / `.navigationNight`).
///
/// What arrival means is the app's: `onArrive` gets the stop (with its orders) and guidance goes on to the next.
public struct SNavView: View {
    @ObservedObject public var nav: NavController
    public let mapOptions: SMapOptions
    public let texts: SNavTexts
    public let voice: Bool
    public let positions: AnyPublisher<NavFix, Never>?
    public let onArrive: ((NavStop) -> Void)?
    private let bottom: ((NavProgress?) -> AnyView)?
    @StateObject private var model = SNavViewModel()

    /// Room the bottom card takes: the map keeps the position in the middle of what is left.
    static let cardInset = 140.0

    public init(nav: NavController, mapOptions: SMapOptions, texts: SNavTexts = SNavTexts(), voice: Bool = true,
                positions: AnyPublisher<NavFix, Never>? = nil, onArrive: ((NavStop) -> Void)? = nil) {
        self.nav = nav; self.mapOptions = mapOptions; self.texts = texts; self.voice = voice
        self.positions = positions; self.onArrive = onArrive; self.bottom = nil
    }

    /// With the app's own bottom area instead of the default card.
    public init<Bottom: View>(nav: NavController, mapOptions: SMapOptions, texts: SNavTexts = SNavTexts(), voice: Bool = true,
                              positions: AnyPublisher<NavFix, Never>? = nil, onArrive: ((NavStop) -> Void)? = nil,
                              @ViewBuilder bottom: @escaping (NavProgress?) -> Bottom) {
        self.nav = nav; self.mapOptions = mapOptions; self.texts = texts; self.voice = voice
        self.positions = positions; self.onArrive = onArrive; self.bottom = { AnyView(bottom($0)) }
    }

    private var miles: Bool { nav.units == "miles" }

    private var next: NavManeuver? {
        guard let p = nav.progress, let r = nav.route else { return nil }
        return SNavMapPlan.nextManeuver(r, p)
    }

    /// The banner's text: the state while there is no guidance, else the next maneuver (sPath's text).
    var banner: String {
        switch nav.state {
        case .loading: return texts.loading
        case .rerouting: return texts.rerouting
        case .failed: return texts.failed
        default:
            if let n = next { return n.instruction }
            return nav.progress == nil ? "" : texts.arriving
        }
    }

    public var body: some View {
        ZStack {
            map.ignoresSafeArea()
            VStack(spacing: 8) {
                if !banner.isEmpty { bannerView }
                if let f = nav.offeredFaster { fasterView(f) }
                Spacer()
                if let bottom { bottom(nav.progress) } else { card }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .onAppear { model.appear(nav: nav, voice: voice, positions: positions, onArrive: onArrive) }
        .onDisappear { model.disappear() }
    }

    @ViewBuilder private var map: some View {
        #if os(iOS)
        SMapSwiftUIView(options: mapOptions) { m in model.bind(SNavSMapSurface(map: m), nav: nav, bottomInset: Self.cardInset) }
        #elseif os(macOS)
        SMapMacSwiftUIView(options: mapOptions) { m in model.bind(SNavSMapMacSurface(map: m), nav: nav, bottomInset: Self.cardInset) }
        #endif
    }

    private var bannerView: some View {
        HStack(alignment: .center, spacing: 12) {
            if let p = nav.progress, next != nil, nav.state == .guiding {
                Text(texts.distance(p.toNextManeuverM, miles: miles))
                    .font(.system(size: 22, weight: .bold))
            }
            Text(banner)
                .font(.system(size: 18, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundColor(.white)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(red: 0x1E / 255, green: 0x3A / 255, blue: 0x8A / 255)))
        .shadow(radius: 4)
        .accessibilityElement(children: .combine)
    }

    private func fasterView(_ f: FasterRoute) -> some View {
        HStack(spacing: 8) {
            Text(texts.fasterRoute(texts.duration(f.savesS)))
                .frame(maxWidth: .infinity, alignment: .leading)
            // Confirm left, cancel right.
            Button(texts.take) { nav.acceptFaster() }
            Button(texts.keep) { nav.dismissFaster() }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
        .foregroundColor(.black)
        .shadow(radius: 4)
    }

    @ViewBuilder private var card: some View {
        if let p = nav.progress {
            let stops = nav.stopsLeft
            let nextStop = stops.first
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(texts.clock(Date().addingTimeInterval(p.stopEtasS.first ?? p.legLeftS)))
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(Color(red: 0x15 / 255, green: 0x80 / 255, blue: 0x3D / 255))
                    Text("\(texts.duration(p.legLeftS)) · \(texts.distance(p.legLeftM, miles: miles))")
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if let s = nextStop {
                        Text(s.isEnd ? texts.end : texts.stopNumber(s.stopNumber.map(String.init) ?? s.id)).fontWeight(.semibold)
                    }
                    Text(texts.stopsLeft(stops.filter { !$0.isEnd }.count))
                }
                if voice {
                    Button {
                        model.muted.toggle()
                    } label: {
                        Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 20))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.muted ? texts.unmute : texts.mute)
                }
            }
            .foregroundColor(.black)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
            .shadow(radius: 8)
        }
    }
}

#if os(iOS)
/// The guidance screen for UIKit apps.
public final class SNavViewController: UIHostingController<SNavView> {
    public init(nav: NavController, mapOptions: SMapOptions, texts: SNavTexts = SNavTexts(), voice: Bool = true,
                positions: AnyPublisher<NavFix, Never>? = nil, onArrive: ((NavStop) -> Void)? = nil) {
        super.init(rootView: SNavView(nav: nav, mapOptions: mapOptions, texts: texts, voice: voice, positions: positions, onArrive: onArrive))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
#elseif os(macOS)
/// The guidance screen for AppKit apps (a view).
public final class SNavNSView: NSHostingView<SNavView> {
    public init(nav: NavController, mapOptions: SMapOptions, texts: SNavTexts = SNavTexts(), voice: Bool = true,
                positions: AnyPublisher<NavFix, Never>? = nil, onArrive: ((NavStop) -> Void)? = nil) {
        super.init(rootView: SNavView(nav: nav, mapOptions: mapOptions, texts: texts, voice: voice, positions: positions, onArrive: onArrive))
    }

    @available(*, unavailable)
    required init(rootView: SNavView) { super.init(rootView: rootView) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// The guidance screen for AppKit apps (a view controller).
public final class SNavViewController: NSHostingController<SNavView> {
    public init(nav: NavController, mapOptions: SMapOptions, texts: SNavTexts = SNavTexts(), voice: Bool = true,
                positions: AnyPublisher<NavFix, Never>? = nil, onArrive: ((NavStop) -> Void)? = nil) {
        super.init(rootView: SNavView(nav: nav, mapOptions: mapOptions, texts: texts, voice: voice, positions: positions, onArrive: onArrive))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
#endif
