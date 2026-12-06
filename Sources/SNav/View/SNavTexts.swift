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
        locale = Locale(identifier: language)
        car = SNavCarTexts(t)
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
