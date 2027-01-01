#if os(iOS) && canImport(CarPlay)
import CarPlay
import Combine
import MapKit
import SMap
import SwiftUI
import UIKit

/// sNav on the car screen (DESIGN N38): a `CPMapTemplate` with a `CPNavigationSession` — the maneuver cards
/// (`CPManeuver`: sPath's instruction, a symbol, the exit, lane guidance), the travel estimates, a trip preview with the
/// alternatives of the first leg (N35) — and the map of sMap's iOS SDK in the CarPlay window (the vehicle followed, the
/// route, the speed limit badge, N32). In continuous mode (N23–N27) a stop reached asks **Done / Skip** in a
/// `CPAlertTemplate` and driving away from it asks **Go back / Skip** in a `CPActionSheetTemplate`; the app's own
/// content per stop stays on the phone.
///
/// The same `NavController` drives the phone's `SNavView` and the car: make one `SNavCarPlay` in the CarPlay scene
/// delegate's `templateApplicationScene(_:didConnect:to:)` and `disconnect()` it in `…didDisconnect…` (apple/README.md).
/// The app needs Apple's CarPlay navigation entitlement (`com.apple.developer.carplay-maps`).
///
/// Order information (N44), as the driver chose (`display`, live): level 1 as above; level 2 adds the current stop's
/// line as the trip's destination (`CPTrip` destination name, and its name variants from iOS 17.4), a navigation alert
/// with the stop at its approach (the guidance stays on screen) and at the arrival the stop card
/// (`CPInformationTemplate`: the fields turned on, Done / Skip) instead of the arrival alert; level 3 adds a "Stops"
/// button on the map's bar opening the list of stops (`CPListTemplate`) while parked or below 8 km/h. The app gives
/// each stop's fields through `stopInfo` (sNav knows no orders, N29). A phone field shows Call while parked only when
/// the app gives the CarPlay `scene` (the call opens the phone app through it).
@MainActor
public final class SNavCarPlay: NSObject {
    public let nav: NavController
    public let interfaceController: CPInterfaceController
    public let window: CPWindow
    public let mapOptions: SMapOptions
    public let mapTemplate: CPMapTemplate
    public var texts: SNavTexts
    /// Continuous mode: ask Done / Skip on arrival, Go back / Skip when the driver leaves a stop unfinished (N38).
    public var askOnArrival = true
    public var askOnLeftUnfinished = true
    /// The current stop's line (N44: number, title, address, items, as the driver turned them on) kept on the map at the
    /// bottom trailing corner while guiding, at level 2 and 3. Off by default: CarPlay itself shows the destination's
    /// name only on some screens.
    public var stopOnMap = false { didSet { showStopOnMap() } }
    /// Offer the alternatives in a trip preview before the navigation session starts (N35). Guidance already follows
    /// the route held meanwhile; the preview closes when they can no longer be chosen.
    public var previewAlternatives = true
    /// Each stop's information for the car screen by stop id (N44); nil: only the stop's number.
    public var stopInfo: ((String) -> SNavCarStopInfo?)? { didSet { displayChanged() } }
    /// The driver's choice of what the car screen shows (N44).
    public let display: SNavCarDisplaySettings
    /// The CarPlay scene, for the stop card's Call (it opens `tel:` through the scene); nil: no Call button.
    public weak var scene: CPTemplateApplicationScene?

    public private(set) var session: CPNavigationSession?
    public private(set) var trip: CPTrip?
    /// The map's view controller in the CarPlay window.
    public let mapController: SNavCarPlayMapController

    private var bag = Set<AnyCancellable>()
    private var choices: SNavTripChoices?
    private var routeVersion = 0
    private var shown: [SNavCarPlayManeuver] = []
    private var cards: [CPManeuver] = []
    /// The lane guidances of the cards shown (CarPlay holds a card's `linkedLaneGuidance` weakly).
    private var laneGuidances: [SNavManeuverRef: AnyObject] = [:]
    private var presented: Presented?
    /// The stop card shown (N44) and the stops it is for; `arrival` closes it once they no longer await.
    private var card: (template: CPInformationTemplate, ids: [String], arrival: Bool)?
    private var stopList: CPListTemplate?
    private var listShown = false
    private var parked = false
    /// The destination's names the trip carries.
    private var namesShown: [String] = []
    private enum Presented { case arrival([String]), left(String) }

    private var miles: Bool { nav.units == "miles" }

    public init(nav: NavController, interfaceController: CPInterfaceController, window: CPWindow, mapOptions: SMapOptions,
                texts: SNavTexts = SNavTexts(), display: SNavCarDisplaySettings = .shared,
                houseNumbers: Bool = false, houseNumberFor: ((NavStop) -> String?)? = nil) {
        self.nav = nav
        self.interfaceController = interfaceController
        self.window = window
        self.mapOptions = mapOptions
        self.texts = texts
        self.display = display
        mapTemplate = CPMapTemplate()
        mapController = SNavCarPlayMapController(nav: nav, mapOptions: Self.carOptions(mapOptions), texts: texts)
        super.init()
        mapController.houseNumberFor = houseNumberFor
        mapController.houseNumbers = houseNumbers
        mapTemplate.mapDelegate = self
        mapTemplate.automaticallyHidesNavigationBar = true
    }

    /// The app's map options for the car: without the map's own buttons and cards. CarPlay gives an app's window no
    /// touches, so they could not be used there.
    static func carOptions(_ options: SMapOptions) -> SMapOptions {
        var o = options
        o.tools.control = nil
        o.roadAttributes?.control = false
        o.roadAttributes?.info = false
        o.traffic?.control = false
        o.traffic?.info = false
        o.transit?.control = false
        o.transit?.info = false
        o.places?.control = false
        o.places?.info = false
        return o
    }

    /// Puts the map into the CarPlay window and the map template on the car screen, and follows the controller.
    public func connect() {
        window.rootViewController = mapController
        interfaceController.setRootTemplate(mapTemplate, animated: false, completion: nil)
        nav.onRoute.sink { [weak self] _ in self?.routeTaken() }.store(in: &bag)
        nav.onProgress.sink { [weak self] p in self?.progressed(p) }.store(in: &bag)
        nav.onState.sink { [weak self] s in self?.stateChanged(s) }.store(in: &bag)
        nav.onAlternatives.sink { [weak self] a in self?.alternativesChanged(a) }.store(in: &bag)
        nav.$awaiting.sink { [weak self] a in self?.awaitingChanged(a) }.store(in: &bag)
        nav.onLeftUnfinished.sink { [weak self] l in self?.leftUnfinished(l) }.store(in: &bag)
        nav.onApproach.sink { [weak self] a in self?.approached(a.stop) }.store(in: &bag)
        nav.$stopStatuses.sink { [weak self] _ in DispatchQueue.main.async { self?.statusesChanged() } }.store(in: &bag)
        display.$display.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.displayChanged() } }.store(in: &bag)
        if nav.route != nil { routeTaken() }
    }

    /// Ends the session on the car screen and lets go of the map (the phone's guidance goes on).
    public func disconnect() {
        bag.removeAll()
        session?.cancelTrip()
        session = nil
        trip = nil
        mapController.detach()
        window.rootViewController = nil
    }

    // MARK: the controller's events

    private func routeTaken() {
        routeVersion += 1
        shown = []
        cards = []
        laneGuidances = [:]
        if session == nil && choices == nil && nav.alternatives.isEmpty && nav.state == .guiding { startSession() }
        if let p = nav.progress { progressed(p) }
    }

    private func stateChanged(_ s: NavState) {
        switch s {
        case .guiding:
            if session == nil && choices == nil && nav.alternatives.isEmpty { startSession() }
        case .rerouting:
            session?.pauseTrip(for: .rerouting, description: texts.rerouting)
        case .arrived:
            showStopOnMap()
            session?.finishTrip()
            session = nil
            trip = nil
        case .idle, .failed, .freeDrive:
            showStopOnMap()
            mapTemplate.hideTripPreviews()
            choices = nil
            session?.cancelTrip()
            session = nil
            trip = nil
        case .loading:
            break
        @unknown default:
            break
        }
    }

    private func alternativesChanged(_ alts: [AlternativeRoute]) {
        if alts.isEmpty {
            // The window closed (N35): the route held is driven.
            if choices != nil {
                choices = nil
                mapTemplate.hideTripPreviews()
                if session == nil && nav.state == .guiding { startSession() }
            }
            return
        }
        guard previewAlternatives, session == nil, choices == nil, let r = nav.route, let first = r.legs.first else {
            if session == nil && choices == nil && nav.state == .guiding { startSession() }
            return
        }
        let c = SNavTripChoices(firstLeg: first, alternatives: alts)
        choices = c
        let t = makeTrip(c)
        trip = t
        mapTemplate.showTripPreviews([t], textConfiguration: nil)
    }

    private func progressed(_ p: NavProgress) {
        guard let s = session, let r = nav.route, let t = trip else { return }
        let up = SNavCarPlayPlan.upcoming(r, p)
        if up.map(\.ref) != shown.map(\.ref) || cards.isEmpty {
            shown = up
            cards = up.map { makeManeuver($0) }
            if #available(iOS 18.0, *) {
                let guidances = up.compactMap { laneGuidances[$0.ref] as? CPLaneGuidance }
                if !guidances.isEmpty { s.add(guidances) }
            }
            if #available(iOS 17.4, *) { s.add(cards) }
            s.upcomingManeuvers = cards
        }
        if let first = cards.first {
            s.updateEstimates(CPTravelEstimates(distanceRemaining: SNavCarPlayPlan.measurement(p.toNextManeuverM, miles: miles),
                                                      timeRemaining: SNavCarPlayPlan.secondsToNext(r, p)), for: first)
            if #available(iOS 18.0, *), let ref = shown.first?.ref {
                s.currentLaneGuidance = SNavCarPlayPlan.lanesShown(p, miles: miles) ? laneGuidances[ref] as? CPLaneGuidance : nil
            }
            if #available(iOS 17.4, *) {
                if let road = p.roadName ?? r.legs[safe: p.leg]?.maneuvers[safe: p.maneuver]?.streetNames.first {
                    s.currentRoadNameVariants = [road]
                }
            }
        }
        mapTemplate.update(CPTravelEstimates(distanceRemaining: SNavCarPlayPlan.measurement(p.legLeftM, miles: miles),
                                             timeRemaining: p.legLeftS), for: t, with: .default)
        updateLine(t)
        speedChanged()
    }

    // MARK: session and trip

    private func startSession() {
        guard session == nil, nav.route != nil else { return }
        let t = trip ?? makeTrip(nil)
        trip = t
        session = mapTemplate.startNavigationSession(for: t)
        shown = []
        cards = []
        if let p = nav.progress { progressed(p) }
    }

    /// The trip to the next stop: the route held, and the alternatives when offered.
    private func makeTrip(_ c: SNavTripChoices?) -> CPTrip {
        let p = nav.progress
        let from = p?.snapped.point ?? nav.route?.legs.first?.shape.first ?? LngLat(0, 0)
        let stop = nav.stopsLeft.first
        let to = stop?.at ?? nav.route?.legs.first?.shape.last ?? from
        let origin = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: from.lat, longitude: from.lng)))
        let destination = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: to.lat, longitude: to.lng)))
        let names = stop.map { destinationNames($0) } ?? []
        var routeChoices: [CPRouteChoice] = []
        if let c {
            for (k, ch) in c.choices.enumerated() {
                let summary = "\(texts.duration(ch.timeS)) · \(texts.distance(ch.lengthM, miles: miles))"
                var extra: [String] = []
                if k > 0 { extra.append(ch.deltaTimeS < 0 ? texts.minutesLess(Int((-ch.deltaTimeS / 60).rounded())) : texts.minutesMore(Int((ch.deltaTimeS / 60).rounded()))) }
                if ch.toll { extra.append(texts.avoidTolls) }
                if ch.ferry { extra.append(texts.avoidFerries) }
                let rc = CPRouteChoice(summaryVariants: [summary], additionalInformationVariants: [extra.joined(separator: " · ")],
                                       selectionSummaryVariants: [summary])
                rc.userInfo = k
                routeChoices.append(rc)
            }
        } else if let leg = nav.route?.legs.first {
            let summary = "\(texts.duration(leg.timeS)) · \(texts.distance(leg.lengthM, miles: miles))"
            routeChoices = [CPRouteChoice(summaryVariants: [summary], additionalInformationVariants: [], selectionSummaryVariants: [summary])]
        }
        namesShown = names
        return Self.trip(from: origin, to: destination, names: names, routeChoices: routeChoices)
    }

    private func makeManeuver(_ m: SNavCarPlayManeuver) -> CPManeuver {
        let (c, g) = Self.card(m, miles: miles)
        if let g { laneGuidances[m.ref] = g }
        return c
    }

    /// A maneuver card (`CPManeuver`): the instruction, the symbol, the first estimates, the exit and the lanes —
    /// CarPlay's lane guidance from iOS 18 (returned, to be added to the session and kept), before it the lane strip as
    /// the card's junction image.
    static func card(_ m: SNavCarPlayManeuver, miles: Bool) -> (CPManeuver, AnyObject?) {
        let c = CPManeuver()
        var guidance: AnyObject?
        c.instructionVariants = m.instructionVariants
        if let image = SNavCarPlayImages.symbol(m.symbol) { c.symbolImage = image }
        c.initialTravelEstimates = CPTravelEstimates(distanceRemaining: SNavCarPlayPlan.measurement(m.lengthM, miles: miles), timeRemaining: m.timeS)
        if #available(iOS 17.4, *) {
            if let exit = m.exitLabel { c.highwayExitLabel = exit }
        }
        if !m.lanes.isEmpty {
            if #available(iOS 18.0, *) {
                let g = CPLaneGuidance()
                g.instructionVariants = m.instructionVariants
                g.lanes = m.lanes.map { l in
                    let angles = l.angles.map { Measurement(value: $0, unit: UnitAngle.degrees) }
                    if let h = l.highlighted {
                        return CPLane(angles: angles, highlightedAngle: Measurement(value: h, unit: UnitAngle.degrees), isPreferred: l.preferred)
                    }
                    return CPLane(angles: angles)
                }
                c.linkedLaneGuidance = g
                guidance = g
            } else {
                // Before iOS 18 CarPlay has no lanes of its own: the strip as the card's junction image.
                c.junctionImage = SNavCarPlayImages.laneStrip(m.lanes)
            }
        }
        c.userInfo = m.ref
        return (c, guidance)
    }

    // MARK: continuous mode (N38)

    private func awaitingChanged(_ waiting: [NavStop]) {
        guard nav.options.continuous else { return }
        if waiting.isEmpty {
            if presented != nil { dismissPresented() }
            return
        }
        guard askOnArrival else { return }
        let ids = waiting.map(\.id)
        if display.display.showsStop {
            // N44: the stop card instead of the alert.
            if case .arrival = presented { dismissPresented() }
            if let c = card, c.arrival, c.ids == ids { return }
            showCard(ids, arrival: true)
            return
        }
        if case .arrival(let shownIds) = presented, shownIds == ids { return }
        if case .left = presented { return }
        let names = waiting.map { texts.stopName($0) }.joined(separator: ", ")
        let alert = CPAlertTemplate(titleVariants: [texts.arrivedAt(names)], actions: [
            CPAlertAction(title: texts.done, style: .default) { [weak self] _ in
                guard let self else { return }
                self.nav.completeStops(self.nav.awaiting.map(\.id))
                self.dismissPresented()
            },
            CPAlertAction(title: texts.skip, style: .destructive) { [weak self] _ in
                guard let self else { return }
                for s in self.nav.awaiting { self.nav.skipStop(s.id) }
                self.dismissPresented()
            },
        ])
        present(alert, .arrival(ids))
    }

    private func leftUnfinished(_ l: StopLeftUnfinished) {
        guard nav.options.continuous, askOnLeftUnfinished else { return }
        let sheet = CPActionSheetTemplate(title: texts.leftUnfinished(texts.stopName(l.stop)), message: nil, actions: [
            CPAlertAction(title: texts.goBack, style: .default) { [weak self] _ in self?.dismissPresented() },
            CPAlertAction(title: texts.skip, style: .destructive) { [weak self] _ in
                guard let self else { return }
                let place = self.nav.awaiting.isEmpty ? [l.stop] : self.nav.awaiting
                for s in place { self.nav.skipStop(s.id) }
                self.dismissPresented()
            },
        ])
        present(sheet, .left(l.stop.id))
    }

    // MARK: order information (N44)

    private var stopLabel: (String) -> String { { [texts] n in texts.stopNumber(n) } }

    /// The current stop's line under the maneuver, or nil (level 1, nothing to say).
    private func stopLine(_ stop: NavStop) -> String? {
        SNavCarInfoPlan.line(SNavCarInfoPlan.info(stop, stopInfo), display.display, stopLabel: stopLabel)
    }

    /// The destination's names on the car screen: the stop's line with its short form, or the stop's name.
    private func destinationNames(_ stop: NavStop) -> [String] {
        guard let line = stopLine(stop) else { return [texts.stopName(stop)] }
        let short = SNavCarInfoPlan.cut(line, 30)
        return short == line ? [line] : [line, short]
    }

    /// A trip whose destination has `names`. From iOS 26.4 a trip's names are its waypoint's, given when it is made:
    /// setting `destinationNameVariants` there ends the app with an exception (seen on iOS 27.3).
    static func trip(from origin: MKMapItem, to destination: MKMapItem, names: [String], routeChoices: [CPRouteChoice]) -> CPTrip {
        destination.name = names.first
        let trip = CPTrip(origin: origin, destination: destination, routeChoices: routeChoices)
        if !names.isEmpty { _ = rename(trip, names) }
        return trip
    }

    /// Gives a trip under way other names; false where CarPlay cannot (iOS 26.4 and later): a new trip is needed.
    static func rename(_ trip: CPTrip, _ names: [String]) -> Bool {
        if #available(iOS 26.4, *) { return false }
        if #available(iOS 17.4, *) { trip.destinationNameVariants = names }
        return true
    }

    /// The line on the map (`stopOnMap`): the current stop's while guiding, else none.
    private func showStopOnMap() {
        let guiding = nav.state == .guiding || nav.state == .rerouting
        let line = stopOnMap && guiding ? nav.stopsLeft.first.flatMap { stopLine($0) } : nil
        if mapController.stop.line != line { mapController.stop.line = line }
    }

    /// The next stop or what is shown of it changed: the trip's names follow.
    private func updateLine(_ trip: CPTrip) {
        showStopOnMap()
        guard let stop = nav.stopsLeft.first else { return }
        let names = destinationNames(stop)
        guard names != namesShown else { return }
        namesShown = names
        guard !Self.rename(trip, names), let s = session else { return }
        s.finishTrip()
        session = nil
        self.trip = nil
        startSession()
    }

    private func displayChanged() {
        if let t = trip { updateLine(t) } else { showStopOnMap() }
        let d = display.display
        if !d.showsStop, let c = card { closeCard(c.template) }
        if !d.showsList, let l = stopList { stopList = nil; pop(l) }
        speedChanged(force: true)
        refreshCard()
        // The arrival's card or alert as the level now says.
        if nav.options.continuous, !nav.awaiting.isEmpty, card == nil { awaitingChanged(nav.awaiting) }
    }

    private func statusesChanged() {
        if let c = card, c.arrival, Set(c.ids).isDisjoint(with: Set(nav.awaiting.map(\.id))) { closeCard(c.template) }
        refreshCard()
        refreshList()
    }

    /// The list's button and the Call button follow the speed.
    private func speedChanged(force: Bool = false) {
        let allowed = SNavCarInfoPlan.listAllowed(display.display, speed: nav.lastSpeed)
        if allowed != listShown || force {
            listShown = allowed
            mapTemplate.leadingNavigationBarButtons = allowed ? [CPBarButton(title: texts.car.stops) { [weak self] _ in self?.showList() }] : []
            if !allowed, let l = stopList { stopList = nil; pop(l) }
        }
        let p = SNavCarInfoPlan.parked(nav.lastSpeed)
        if p != parked {
            parked = p
            refreshCard()
        }
    }

    /// The stop at its approach: a navigation alert over the guidance (level 2 and 3).
    private func approached(_ stop: NavStop) {
        let d = display.display
        guard d.showsStop else { return }
        let alert = Self.approachAlert(SNavCarInfoPlan.info(stop, stopInfo), d, texts: texts, fallback: texts.stopName(stop)) { [weak self] in
            self?.mapTemplate.dismissNavigationAlert(animated: true) { _ in }
        }
        mapTemplate.present(navigationAlert: alert, animated: true)
    }

    /// The approach alert (N44): the stop's name, its address / items / time window, "Close"; ten seconds.
    static func approachAlert(_ info: SNavCarStopInfo, _ d: SNavCarDisplay, texts: SNavTexts, fallback: String,
                              close: @escaping () -> Void) -> CPNavigationAlert {
        let title = SNavCarInfoPlan.title(info, d, stopLabel: texts.stopNumber, fallback: fallback)
        let rows = SNavCarInfoPlan.rows(info, d).filter { $0.field != .recipient && $0.field != .phone }
        let subtitle = rows.isEmpty ? [] : [SNavCarInfoPlan.cut(rows.prefix(3).map(\.text).joined(separator: " · "), SNavCarInfoPlan.rowMax)]
        return CPNavigationAlert(titleVariants: [title], subtitleVariants: subtitle, image: nil,
                                 primaryAction: CPAlertAction(title: texts.car.close, style: .cancel) { _ in close() },
                                 secondaryAction: nil, duration: 10)
    }

    /// The stop card's title, items and actions (N44) for `stops`: one stop — its fields as items; several at one
    /// place — one item per stop. Done / Skip while they await, Call (`call`) when given.
    static func cardContent(_ stops: [NavStop], provider: ((String) -> SNavCarStopInfo?)?, _ d: SNavCarDisplay, texts: SNavTexts,
                            awaiting: Bool, done: @escaping () -> Void, skip: @escaping () -> Void,
                            call: (() -> Void)?) -> (title: String, items: [CPInformationItem], actions: [CPTextButton]) {
        var items: [CPInformationItem] = []
        let title: String
        if stops.count == 1 {
            let info = SNavCarInfoPlan.info(stops[0], provider)
            title = SNavCarInfoPlan.title(info, d, stopLabel: texts.stopNumber, fallback: texts.stopName(stops[0]))
            for r in SNavCarInfoPlan.rows(info, d) {
                items.append(CPInformationItem(title: r.field.map { texts.car.label($0) }, detail: r.text))
            }
        } else {
            title = SNavCarInfoPlan.cut(stops.map { SNavCarInfoPlan.title(SNavCarInfoPlan.info($0, provider), d, stopLabel: texts.stopNumber, fallback: texts.stopName($0)) }.joined(separator: ", "), SNavCarInfoPlan.titleMax)
            for s in stops {
                let info = SNavCarInfoPlan.info(s, provider)
                items.append(CPInformationItem(title: SNavCarInfoPlan.title(info, d, stopLabel: texts.stopNumber, fallback: texts.stopName(s)),
                                               detail: SNavCarInfoPlan.rows(info, d).prefix(2).map(\.text).joined(separator: " · ")))
            }
        }
        var actions: [CPTextButton] = []
        if awaiting {
            actions.append(CPTextButton(title: texts.done, textStyle: .confirm) { _ in done() })
            actions.append(CPTextButton(title: texts.skip, textStyle: .normal) { _ in skip() })
        }
        if let call { actions.append(CPTextButton(title: texts.car.call, textStyle: .normal) { _ in call() }) }
        // CarPlay shows at most 10 items and 3 actions.
        return (title, Array(items.prefix(10)), Array(actions.prefix(3)))
    }

    private func cardParts(_ ids: [String]) -> (title: String, items: [CPInformationItem], actions: [CPTextButton]) {
        let stops = stops(ids)
        let waiting = nav.awaiting.map(\.id).filter { ids.contains($0) }
        let d = display.display
        var call: (() -> Void)?
        if stops.count == 1, scene != nil, let number = SNavCarInfoPlan.callNumber(SNavCarInfoPlan.info(stops[0], stopInfo), d, speed: nav.lastSpeed),
           let url = URL(string: "tel:\(number)") {
            call = { [weak self] in self?.scene?.open(url, options: nil, completionHandler: nil) }
        }
        return Self.cardContent(stops, provider: stopInfo, d, texts: texts, awaiting: nav.options.continuous && !waiting.isEmpty,
                                done: { [weak self] in
                                    guard let self else { return }
                                    let ids = self.nav.awaiting.map(\.id).filter { ids.contains($0) }
                                    if !ids.isEmpty { self.nav.completeStops(ids) }
                                },
                                skip: { [weak self] in
                                    guard let self else { return }
                                    for s in self.nav.awaiting where ids.contains(s.id) { self.nav.skipStop(s.id) }
                                },
                                call: call)
    }

    private func stops(_ ids: [String]) -> [NavStop] {
        var known: [String: NavStop] = [:]
        for s in nav.runStops + nav.stopsLeft { known[s.id] = s }
        return ids.compactMap { known[$0] }
    }

    private func showCard(_ ids: [String], arrival: Bool) {
        let parts = cardParts(ids)
        let t = CPInformationTemplate(title: parts.title, layout: .leading, items: parts.items, actions: parts.actions)
        if let c = card, c.arrival { closeCard(c.template) }
        card = (t, ids, arrival)
        interfaceController.pushTemplate(t, animated: true, completion: nil)
    }

    private func refreshCard() {
        guard let c = card else { return }
        let parts = cardParts(c.ids)
        c.template.title = parts.title
        c.template.items = parts.items
        c.template.actions = parts.actions
    }

    private func closeCard(_ t: CPInformationTemplate) {
        if card?.template === t { card = nil }
        pop(t)
    }

    private func pop(_ t: CPTemplate) {
        if interfaceController.topTemplate === t {
            interfaceController.popTemplate(animated: true, completion: nil)
        } else if interfaceController.templates.contains(where: { $0 === t }) {
            interfaceController.pop(to: mapTemplate, animated: true, completion: nil)
            card = nil
            stopList = nil
        }
    }

    /// The list's rows (N44 level 3) as CarPlay list items, cut to CarPlay's maximum.
    static func listItems(_ rows: [SNavCarInfoPlan.ListRow], texts: SNavTexts, open: @escaping (String) -> Void) -> [CPListItem] {
        rows.map { r in
            let detail: String?
            switch r.state {
            case .completed: detail = texts.car.completed
            case .skipped: detail = texts.car.skipped
            case .atStop: detail = texts.car.atStop
            case .next, .pending: detail = r.eta.map { texts.duration($0) }
            }
            let item = CPListItem(text: r.title, detailText: detail)
            let id = r.stopId
            item.handler = { _, completion in
                open(id)
                completion()
            }
            return item
        }
    }

    private func listSection() -> CPListSection {
        let left = nav.stopsLeft
        let rows = SNavCarInfoPlan.listRows(stops: nav.runStops.isEmpty ? left : nav.runStops, states: nav.stopStatuses, stopsLeft: left,
                                            etas: nav.progress?.stopEtasS ?? [], provider: stopInfo, display: display.display,
                                            stopLabel: stopLabel, fallback: { [texts] s in texts.stopName(s) },
                                            max: Int(CPListTemplate.maximumItemCount))
        return CPListSection(items: Self.listItems(rows, texts: texts) { [weak self] id in self?.showCard([id], arrival: false) })
    }

    private func showList() {
        guard SNavCarInfoPlan.listAllowed(display.display, speed: nav.lastSpeed), stopList == nil else { return }
        let l = CPListTemplate(title: texts.car.stops, sections: [listSection()])
        stopList = l
        interfaceController.pushTemplate(l, animated: true, completion: nil)
    }

    private func refreshList() {
        stopList?.updateSections([listSection()])
    }

    private func present(_ t: CPTemplate, _ what: Presented) {
        let show = { [weak self] in
            guard let self else { return }
            self.presented = what
            self.interfaceController.presentTemplate(t, animated: true, completion: nil)
        }
        if presented != nil || interfaceController.presentedTemplate != nil {
            interfaceController.dismissTemplate(animated: false) { _, _ in Task { @MainActor in show() } }
        } else {
            show()
        }
    }

    private func dismissPresented() {
        presented = nil
        if interfaceController.presentedTemplate != nil { interfaceController.dismissTemplate(animated: true, completion: nil) }
    }
}

extension SNavCarPlay: CPMapTemplateDelegate {
    public nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, selectedPreviewFor trip: CPTrip, using routeChoice: CPRouteChoice) {
        let k = routeChoice.userInfo as? Int
        MainActor.assumeIsolated {
            guard let k, var c = choices, let core = c.choose(k) else { return }
            choices = c
            nav.chooseAlternative(core)
        }
    }

    public nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, startedTrip trip: CPTrip, using routeChoice: CPRouteChoice) {
        let k = routeChoice.userInfo as? Int
        MainActor.assumeIsolated {
            if let k, var c = choices, let core = c.choose(k) { nav.chooseAlternative(core) }
            choices = nil
            mapTemplate.hideTripPreviews()
            self.trip = trip
            startSession()
        }
    }

    public nonisolated func mapTemplateDidCancelNavigation(_ mapTemplate: CPMapTemplate) {
        MainActor.assumeIsolated { session = nil }
    }
}

/// The map in the CarPlay window: sMap's `SMapView` with sNav's binding (the vehicle followed, the route, the next
/// turn's arrow) and the speed limit badge or, in free drive, the road's name over it (N32, N41).
@MainActor
public final class SNavCarPlayMapController: UIViewController {
    public let nav: NavController
    public let mapOptions: SMapOptions
    public let texts: SNavTexts
    public private(set) var map: SMapView?
    public var houseNumbers = false { didSet { binding?.houseNumbers = houseNumbers } }
    public var houseNumberFor: ((NavStop) -> String?)? { didSet { binding?.houseNumberFor = houseNumberFor } }
    private var binding: SNavMapBinding?
    private var overlay: UIHostingController<SNavCarPlayOverlay>?
    let stop = SNavCarPlayStop()

    init(nav: NavController, mapOptions: SMapOptions, texts: SNavTexts) {
        self.nav = nav
        self.mapOptions = mapOptions
        self.texts = texts
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        let m = SMapView(frame: view.bounds, options: mapOptions)
        m.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(m)
        map = m
        let o = UIHostingController(rootView: SNavCarPlayOverlay(nav: nav, stop: stop, texts: texts))
        o.view.backgroundColor = .clear
        o.view.isUserInteractionEnabled = false
        o.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(o)
        view.addSubview(o.view)
        NSLayoutConstraint.activate([
            // The whole safe area: a hosting view made while there is nothing to show keeps no size of its own.
            o.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            o.view.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            o.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            o.view.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
        o.didMove(toParent: self)
        overlay = o
        let nav = self.nav
        m.onReady = { [weak self] map in
            guard let self, self.binding == nil else { return }
            let b = SNavMapBinding(map: map, nav: nav)
            b.texts = self.texts
            b.houseNumberFor = self.houseNumberFor
            b.houseNumbers = self.houseNumbers
            // The car's map stays plain (N102).
            b.destinationBuildings = false
            self.binding = b
            Task { try? await b.attach() }
        }
    }

    func detach() {
        if let b = binding { Task { await b.detach() } }
        binding = nil
    }
}

/// The current stop's line on the car's map (`SNavCarPlay.stopOnMap`).
@MainActor
final class SNavCarPlayStop: ObservableObject {
    @Published var line: String?
}

/// The speed limit badge, the current stop's line and, in free drive, the road's name, drawn over the car's map.
struct SNavCarPlayOverlay: View {
    @ObservedObject var nav: NavController
    @ObservedObject var stop: SNavCarPlayStop
    let texts: SNavTexts

    var body: some View {
        let g = SNavGuidanceState(state: nav.state, progress: nav.progress, online: nav.online, speeding: nav.speeding,
                                  alternatives: [], miles: nav.units == "miles")
        VStack(alignment: .trailing, spacing: 6) {
            if g.offline {
                Text(texts.offline).font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Color(red: 0xFD / 255, green: 0x7E / 255, blue: 0x14 / 255)))
            }
            if g.freeDrive {
                Text(g.roadName ?? texts.freeDrive).font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0x1E / 255, green: 0x3A / 255, blue: 0x8A / 255)))
            }
            if let limit = g.speedLimit { SNavSpeedBadge(limit: limit, texts: texts).scaleEffect(0.8) }
            if let line = stop.line, !g.freeDrive {
                Text(line).font(.system(size: 14, weight: .semibold)).foregroundColor(.white)
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0x1E / 255, green: 0x3A / 255, blue: 0x8A / 255)))
                    .frame(maxWidth: 260, alignment: .trailing)
            }
        }
        .padding(.trailing, 8)
        // Above the map's logo.
        .padding(.bottom, 34)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }
}

/// Images for the car screen: maneuver symbols and, before iOS 18, the lane strip.
enum SNavCarPlayImages {
    /// An SF Symbol by name (replaced in tests: a test host without a screen can wait forever on the symbol service).
    nonisolated(unsafe) static var system: (String, UIImage.SymbolConfiguration) -> UIImage? = { UIImage(systemName: $0, withConfiguration: $1) }

    static func symbol(_ name: String) -> UIImage? {
        let config = UIImage.SymbolConfiguration(pointSize: 40, weight: .bold)
        return system(name, config)?.withRenderingMode(.alwaysTemplate)
    }

    /// One arrow per lane, the lanes to take solid, the others faint (the junction image's room, 140 × 40 points).
    static func laneStrip(_ lanes: [SNavCarPlayManeuver.Lane]) -> UIImage {
        let w: CGFloat = 28
        let size = CGSize(width: max(1, CGFloat(lanes.count)) * w, height: 36)
        return UIGraphicsImageRenderer(size: size).image { _ in
            for (i, l) in lanes.enumerated() {
                let angle = l.highlighted ?? l.angles.first ?? 0
                let arrow = NavLaneArrow.allCases.first { $0.angle == angle } ?? .through
                let config = UIImage.SymbolConfiguration(pointSize: 20, weight: .bold)
                guard let img = system(SNavSymbols.lane(arrow), config) else { continue }
                let tinted = img.withTintColor(l.highlighted == nil ? UIColor.white.withAlphaComponent(0.35) : .white, renderingMode: .alwaysOriginal)
                let r = CGRect(x: CGFloat(i) * w + (w - img.size.width) / 2, y: (size.height - img.size.height) / 2, width: img.size.width, height: img.size.height)
                tinted.draw(in: r)
            }
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
#endif
