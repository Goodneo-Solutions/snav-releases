import Foundation

/// The guidance view's own labels and number formats (DESIGN N15). The instructions come from sPath already in the
/// route's language; only these few are sNav's, in 14 languages (`Resources/<lang>.lproj/Localizable.strings`). An
/// app may replace any of them.
public struct SNavTexts {
    public var arriving: String
    public var rerouting: String
    public var loading: String
    public var failed: String
    /// "Stops left: %d".
    public var stopsLeft: (Int) -> String
    public var end: String
    /// "Stop %@" with the stop's number.
    public var stopNumber: (String) -> String
    /// "Faster route available: %@ less" with the time saved.
    public var fasterRoute: (String) -> String
    public var take: String
    public var keep: String
    /// The voice button's name, what a tap does: "Mute" while the voice is on, "Unmute" while it is off.
    public var mute: String
    public var unmute: String
    /// The close control's name and the button of the default end-of-run panel: "Close".
    public var exit: String
    /// The back-to-the-vehicle button's name (DESIGN N53): "Back to my position".
    public var recenter: String
    /// The re-center pill's text (DESIGN N66, N68): "Re-center" (`recenter` stays its accessibility label).
    public var recenterShort: String
    /// The overview control's name (DESIGN N67, N68): "Overview".
    public var overview: String
    /// Settings while driving (DESIGN N70): the gear control's name and the sheet's title ("Navigation settings"), and
    /// its switches.
    public var settings: String
    public var voiceGuidance: String
    public var speedometerSetting: String
    public var speedCameraAlerts: String
    public var speedCameraVoiceSetting: String
    public var trafficOnRouteSetting: String
    /// Continuous mode (DESIGN N24–N27). "Approaching %@" with the stop's name (`stopName`).
    public var approaching: (String) -> String
    /// "Arrived: %@" with the stop's name.
    public var arrivedAt: (String) -> String
    /// "Orders: %d".
    public var orders: (Int) -> String
    public var done: String
    public var skip: String
    public var goBack: String
    /// "%@ is not finished" with the stop's name: shown and spoken when the vehicle leaves it (N26).
    public var leftUnfinished: (String) -> String
    /// The approach card's and the arrival panel's show / hide control.
    public var show: String
    public var hide: String
    /// Spoken: "Approaching %1$@ in %2$@" with the stop's name and the distance in words.
    public var sayApproaching: (String, String) -> String
    /// Spoken: "You have arrived at %@".
    public var sayArrived: (String) -> String
    /// Commercial round (DESIGN N31–N36, N41). "Offline" on the banner while requests fail (N34).
    public var offline: String
    /// "Return to the route": shown with the arrow and spoken once while off the route with no connection (N34).
    public var returnToRoute: String
    /// The speed limit badge's spoken label (N32), and the miles sign's own words ("SPEED LIMIT").
    public var speedLimit: String
    public var speedLimitSign: String
    /// Free drive's banner when the road has no name (N41).
    public var freeDrive: String
    /// The roads to avoid (N36): "Tolls", "Highways", "Ferries", "Unpaved roads".
    public var avoidTolls: String
    public var avoidHighways: String
    public var avoidFerries: String
    public var avoidUnpaved: String
    /// An alternative's time against the route held (N35): "+%d min" and "−%d min".
    public var minutesMore: (Int) -> String
    public var minutesLess: (Int) -> String
    /// Speed cameras (DESIGN N58): spoken and the chip's label. "Speed camera ahead", "Speed camera ahead, limit %d",
    /// "Average speed check", "End of average speed check".
    public var speedCameraAhead: String
    public var speedCameraAheadLimit: (Int) -> String
    public var averageSpeedCheck: String
    public var averageSpeedCheckEnd: String
    /// "Red light camera ahead" (spoken for a red-light camera, no limit).
    public var redLightCameraAhead: String
    /// Live traffic (DESIGN N63, N64): the lines spoken for a traffic event ahead — "Accident ahead", "Road closed
    /// ahead", "Road works ahead", "Slow traffic ahead" — and the note after a reroute for traffic, "Faster route:
    /// traffic ahead".
    public var trafficAccidentAhead: String
    public var trafficClosedAhead: String
    public var trafficWorksAhead: String
    public var trafficSlowAhead: String
    public var trafficReroute: String
    /// The side of the stop (DESIGN N80): "On the left", "On the right".
    public var arrivalLeft: String
    public var arrivalRight: String
    /// A roundabout's exit (DESIGN N82): "2nd exit", the number given as an ordinal in the labels' language.
    public var roundaboutExit: (Int) -> String
    /// The vehicle (DESIGN N86–N88): "Hazmat" on the truck's chip and a dangerous-goods sign; the lines said for a
    /// stretch the vehicle exceeds, each with the figure in words ("Height limit %@ ahead. Your vehicle is higher.");
    /// "Restricted road ahead. …" for dangerous goods and trucks; the line of a route that uses such a road.
    public var hazmat: String
    public var restrictionHeight: (String) -> String
    public var restrictionWidth: (String) -> String
    public var restrictionLength: (String) -> String
    public var restrictionWeight: (String) -> String
    public var restrictionAxleLoad: (String) -> String
    public var restrictionOther: String
    public var routeRestricted: String
    /// A lane for full cars (DESIGN N101), for the screen reader: "Carpool lane, 2 or more people".
    public var carpoolLane: (Int) -> String
    public var carpoolLaneToll: (Int) -> String
    /// The figures in words: "%@ metres", "%@ feet", "%@ tonnes", "%@ tons" (US tons).
    public var unitMetres: (String) -> String
    public var unitFeet: (String) -> String
    public var unitTonnes: (String) -> String
    public var unitTons: (String) -> String
    /// The figures spoken with a decimal comma (every label language but English and Chinese).
    public var decimalComma: Bool
    public var locale: Locale
    /// The car screen's labels (DESIGN N44): its settings, the stop card, the list of stops.
    public var car: SNavCarTexts

    /// The labels in `language` (a locale tag such as `de-DE`, `zh-Hans-CN`, `pt-PT`); English when sNav has none
    /// for it.
    public init(language: String = Locale.preferredLanguages.first ?? "en") {
        let b = SNavTexts.bundle(for: language)
        func t(_ k: String) -> String { b.localizedString(forKey: k, value: nil, table: nil) }
        arriving = t("snav.arriving")
        rerouting = t("snav.rerouting")
        loading = t("snav.loading")
        failed = t("snav.failed")
        let stops = t("snav.stops_left"), number = t("snav.stop_number"), faster = t("snav.faster_route")
        stopsLeft = { String(format: stops, $0) }
        end = t("snav.end")
        stopNumber = { String(format: number, $0) }
        fasterRoute = { String(format: faster, $0) }
        take = t("snav.take")
        keep = t("snav.keep")
        mute = t("snav.mute")
        unmute = t("snav.unmute")
        exit = t("snav.exit")
        recenter = t("snav.recenter")
        recenterShort = t("snav.recenter_short")
        overview = t("snav.overview")
        settings = t("snav.settings")
        voiceGuidance = t("snav.voice_guidance")
        speedometerSetting = t("snav.speedometer_setting")
        speedCameraAlerts = t("snav.speed_camera_alerts")
        speedCameraVoiceSetting = t("snav.speed_camera_voice_setting")
        trafficOnRouteSetting = t("snav.traffic_on_route_setting")
        let appr = t("snav.approaching"), arr = t("snav.arrived_at"), ord = t("snav.orders"), left = t("snav.left_unfinished")
        let sayAppr = t("snav.say_approaching"), sayArr = t("snav.say_arrived")
        approaching = { String(format: appr, $0) }
        arrivedAt = { String(format: arr, $0) }
        orders = { String(format: ord, $0) }
        done = t("snav.done")
        skip = t("snav.skip")
        goBack = t("snav.go_back")
        leftUnfinished = { String(format: left, $0) }
        show = t("snav.show")
        hide = t("snav.hide")
        sayApproaching = { String(format: sayAppr, $0, $1) }
        sayArrived = { String(format: sayArr, $0) }
        offline = t("snav.offline")
        returnToRoute = t("snav.return_to_route")
        speedLimit = t("snav.speed_limit")
        speedLimitSign = t("snav.speed_limit_sign")
        freeDrive = t("snav.free_drive")
        avoidTolls = t("snav.avoid_tolls")
        avoidHighways = t("snav.avoid_highways")
        avoidFerries = t("snav.avoid_ferries")
        avoidUnpaved = t("snav.avoid_unpaved")
        let more = t("snav.minutes_more"), less = t("snav.minutes_less")
        minutesMore = { String(format: more, $0) }
        minutesLess = { String(format: less, $0) }
        speedCameraAhead = t("snav.speed_camera_ahead")
        let camLimit = t("snav.speed_camera_ahead_limit")
        speedCameraAheadLimit = { String(format: camLimit, $0) }
        averageSpeedCheck = t("snav.average_speed_check")
        averageSpeedCheckEnd = t("snav.average_speed_check_end")
        redLightCameraAhead = t("snav.red_light_camera_ahead")
        trafficAccidentAhead = t("snav.traffic_accident_ahead")
        trafficClosedAhead = t("snav.traffic_closed_ahead")
        trafficWorksAhead = t("snav.traffic_works_ahead")
        trafficSlowAhead = t("snav.traffic_slow_ahead")
        trafficReroute = t("snav.traffic_reroute")
        arrivalLeft = t("snav.arrival_left")
        arrivalRight = t("snav.arrival_right")
        let exitFormat = t("snav.roundabout_exit")
        let lang = (b.bundlePath as NSString).lastPathComponent.replacingOccurrences(of: ".lproj", with: "")
        roundaboutExit = { String(format: exitFormat, SNavTexts.ordinal($0, language: lang)) }
        hazmat = t("snav.hazmat")
        func f(_ k: String) -> (String) -> String { let format = t(k); return { String(format: format, $0) } }
        restrictionHeight = f("snav.restriction_height")
        restrictionWidth = f("snav.restriction_width")
        restrictionLength = f("snav.restriction_length")
        restrictionWeight = f("snav.restriction_weight")
        restrictionAxleLoad = f("snav.restriction_axle_load")
        restrictionOther = t("snav.restriction_other")
        routeRestricted = t("snav.route_restricted")
        let carpool = t("snav.carpool_lane"), carpoolToll = t("snav.carpool_lane_toll")
        carpoolLane = { String(format: carpool, $0) }
        carpoolLaneToll = { String(format: carpoolToll, $0) }
        unitMetres = f("snav.unit_metres")
        unitFeet = f("snav.unit_feet")
        unitTonnes = f("snav.unit_tonnes")
        unitTons = f("snav.unit_tons")
        let l = lang.lowercased()
        decimalComma = !(l.hasPrefix("en") || l.hasPrefix("zh") || l == "base")
        locale = Locale(identifier: language)
        car = SNavCarTexts(t)
    }

    /// The side chip's label (N80) for `side` ("left" / "right"); nil for anything else.
    public func arrivalSide(_ side: String?) -> String? {
        switch side {
        case "left": return arrivalLeft
        case "right": return arrivalRight
        default: return nil
        }
    }

    /// `n` as the ordinal `roundaboutExit` takes (N82): English 1st 2nd 3rd 4th … 11th 12th 13th … 21st; French 1re,
    /// then 2e 3e …; every other language the bare number (its label carries the rest: "2. Ausfahrt", "第2个出口").
    public static func ordinal(_ n: Int, language: String) -> String {
        let l = language.lowercased()
        if l.hasPrefix("fr") { return n == 1 ? "1re" : "\(n)e" }
        if l.hasPrefix("en") || l == "base" {
            let teen = (11...13).contains(n % 100)
            let suffix = teen ? "th" : (n % 10 == 1 ? "st" : n % 10 == 2 ? "nd" : n % 10 == 3 ? "rd" : "th")
            return "\(n)\(suffix)"
        }
        return "\(n)"
    }

    /// A stop as the labels name it: "Stop 4" (its number, else its id), or the run's end.
    public func stopName(_ stop: NavStop) -> String {
        stop.isEnd ? end : stopNumber(stop.stopNumber.map(String.init) ?? stop.id)
    }

    /// The label of a road kind to avoid (N36).
    public func avoidLabel(_ a: NavAvoid) -> String {
        switch a {
        case .tolls: return avoidTolls
        case .highways: return avoidHighways
        case .ferries: return avoidFerries
        case .unpaved: return avoidUnpaved
        }
    }

    /// An alternative's label (N35): "+N min" slower, "−N min" faster, "+0 min" the same.
    public func alternativeDelta(_ a: AlternativeRoute) -> String {
        let m = a.deltaMinutes
        return m < 0 ? minutesLess(-m) : minutesMore(m)
    }

    /// The line spoken for a camera ahead (DESIGN N58): the average check's start or end, else "Speed camera ahead"
    /// with the limit when known, in km/h or (`miles`) in mph rounded to 5.
    public func speedCameraLine(_ camera: NavCamera, miles: Bool) -> String {
        switch camera.kind {
        case .averageStart: return averageSpeedCheck
        case .averageEnd: return averageSpeedCheckEnd
        case .redLight: return redLightCameraAhead
        case .speed:
            guard let kph = camera.limitKph, kph > 0 else { return speedCameraAhead }
            return speedCameraAheadLimit(SNavTexts.spokenLimit(kph, miles: miles))
        }
    }

    /// The line spoken for a traffic event ahead (DESIGN N63), by its kind: a closure "Road closed ahead", an incident
    /// or accident "Accident ahead", works "Road works ahead", anything else "Slow traffic ahead".
    public func trafficLine(kind: String) -> String {
        switch kind.lowercased() {
        case "closure", "closed", "road_closed": return trafficClosedAhead
        case "incident", "accident": return trafficAccidentAhead
        case "works", "roadworks", "road_works", "construction": return trafficWorksAhead
        default: return trafficSlowAhead
        }
    }

    /// A traffic event's time on its card (DESIGN N62): "start – end" in local time (`HH:mm`, with the date when it
    /// is not today); either may be missing; nil with neither (or neither readable).
    public func trafficTime(startsAt: String?, endsAt: String?, now: Date = Date(), timeZone: TimeZone = .current) -> String? {
        let a = startsAt.flatMap(SNavTexts.parseTime), b = endsAt.flatMap(SNavTexts.parseTime)
        func show(_ d: Date) -> String {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            let f = DateFormatter()
            f.locale = locale
            f.timeZone = timeZone
            f.setLocalizedDateFormatFromTemplate(cal.isDate(d, inSameDayAs: now) ? "Hm" : "MMMdHm")
            return f.string(from: d)
        }
        switch (a, b) {
        case let (a?, b?): return "\(show(a)) – \(show(b))"
        case let (a?, nil): return "\(show(a)) –"
        case let (nil, b?): return "– \(show(b))"
        default: return nil
        }
    }

    /// A traffic event's delay on its card (DESIGN N62): "+N min" (the alternatives' label), nil when unknown or none.
    public func trafficDelay(_ delayS: Double?) -> String? {
        guard let s = delayS, s.isFinite, s > 0 else { return nil }
        return minutesMore(max(1, Int((s / 60).rounded())))
    }

    /// An ISO 8601 time, with or without fractional seconds.
    static func parseTime(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    /// A limit to speak (DESIGN N58): km/h rounded, or mph rounded to 5 (an OSM "30 mph" is 48 km/h).
    public static func spokenLimit(_ kph: Double, miles: Bool) -> Int {
        miles ? Int((kph / 1.609344 / 5).rounded() * 5) : Int(kph.rounded())
    }

    /// The localizations sNav has, as BCP 47 tags (`pt-PT`, `sr-Latn`, `zh-Hant`).
    public static var languages: [String] { Bundle.module.localizations.filter { $0 != "Base" }.map(tagCase).sorted() }

    /// Some SwiftPM versions (Xcode 16) write the `.lproj` folders in lower case (`zh-hant.lproj`): a tag in its
    /// usual case (language lower, script title, region upper).
    static func tagCase(_ tag: String) -> String {
        tag.split(separator: "-").enumerated().map { i, part in
            let p = String(part)
            if i == 0 { return p.lowercased() }
            if p.count == 4 { return p.prefix(1).uppercased() + p.dropFirst().lowercased() }
            if p.count == 2 { return p.uppercased() }
            return p
        }.joined(separator: "-")
    }

    /// The `.lproj` folder of a localization, whatever case the build wrote it in.
    private static func lproj(_ name: String) -> Bundle? {
        let actual = Bundle.module.localizations.first { $0.caseInsensitiveCompare(name) == .orderedSame } ?? name
        guard let path = Bundle.module.path(forResource: actual, ofType: "lproj") else { return nil }
        return Bundle(path: path)
    }

    /// The `.lproj` bundle that best fits `language`.
    static func bundle(for language: String) -> Bundle {
        let tag = language.replacingOccurrences(of: "_", with: "-")
        let have = Bundle.module.localizations
        var pick = Bundle.preferredLocalizations(from: have, forPreferences: [tag]).first
        // Without a script, Chinese of Taiwan, Hong Kong and Macao is Traditional; Serbian is written in Latin here.
        let lower = tag.lowercased()
        if lower.hasPrefix("zh") && !lower.contains("hans") && (lower.hasSuffix("-tw") || lower.hasSuffix("-hk") || lower.hasSuffix("-mo")) { pick = "zh-Hant" }
        if lower.hasPrefix("zh") && pick == nil { pick = "zh-Hans" }
        if lower.hasPrefix("sr") { pick = "sr-Latn" }
        if lower.hasPrefix("pt") { pick = "pt-PT" }
        if let p = pick, let b = lproj(p) { return b }
        if let b = lproj("en") { return b }
        return Bundle.module
    }

    // MARK: numbers (the system's own words for units and time)

    /// A distance as a driver reads it: metres in tens, then kilometres; or feet in fifties, then miles.
    public func distance(_ metres: Double, miles: Bool) -> String {
        let f = MeasurementFormatter()
        f.locale = locale
        f.unitOptions = .providedUnit
        f.unitStyle = .medium
        f.numberFormatter.locale = locale
        if miles {
            let mi = metres / 1609.344
            if mi < 0.1 {
                f.numberFormatter.maximumFractionDigits = 0
                return f.string(from: Measurement(value: ((metres * 3.28084) / 50).rounded() * 50, unit: UnitLength.feet))
            }
            f.numberFormatter.maximumFractionDigits = mi < 10 ? 1 : 0
            f.numberFormatter.minimumFractionDigits = mi < 10 ? 1 : 0
            return f.string(from: Measurement(value: mi, unit: UnitLength.miles))
        }
        if metres < 1000 {
            f.numberFormatter.maximumFractionDigits = 0
            return f.string(from: Measurement(value: (metres / 10).rounded() * 10, unit: UnitLength.meters))
        }
        f.numberFormatter.maximumFractionDigits = metres < 10000 ? 1 : 0
        f.numberFormatter.minimumFractionDigits = metres < 10000 ? 1 : 0
        return f.string(from: Measurement(value: metres / 1000, unit: UnitLength.kilometers))
    }

    /// A distance to speak: as `distance`, with the units written out ("300 metres").
    public func spokenDistance(_ metres: Double, miles: Bool) -> String {
        let f = MeasurementFormatter()
        f.locale = locale
        f.unitOptions = .providedUnit
        f.unitStyle = .long
        f.numberFormatter.locale = locale
        f.numberFormatter.maximumFractionDigits = 0
        if miles {
            let mi = metres / 1609.344
            if mi < 0.1 { return f.string(from: Measurement(value: ((metres * 3.28084) / 50).rounded() * 50, unit: UnitLength.feet)) }
            f.numberFormatter.maximumFractionDigits = mi < 10 ? 1 : 0
            return f.string(from: Measurement(value: mi, unit: UnitLength.miles))
        }
        if metres < 1000 { return f.string(from: Measurement(value: (metres / 10).rounded() * 10, unit: UnitLength.meters)) }
        f.numberFormatter.maximumFractionDigits = metres < 10000 ? 1 : 0
        return f.string(from: Measurement(value: metres / 1000, unit: UnitLength.kilometers))
    }

    /// A time left: hours and minutes, or minutes.
    public func duration(_ seconds: Double) -> String {
        let f = DateComponentsFormatter()
        var cal = Calendar.current
        cal.locale = locale
        f.calendar = cal
        f.unitsStyle = .abbreviated
        f.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
        f.zeroFormattingBehavior = .dropLeading
        return f.string(from: max(0, (seconds / 60).rounded() * 60)) ?? ""
    }

    /// A time of day (an arrival).
    public func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.dateStyle = .none
        f.timeStyle = .short
        return f.string(from: date)
    }
}
