import Foundation

/// The languages sPath speaks its instructions in: the platform's 14 (DESIGN N14).
public let navLanguages: [String] = [
    "en-US", "zh-CN", "zh-TW", "de-DE", "es-ES", "fr-FR", "it-IT", "nl-NL", "pt-PT", "sr-Latn", "hu-HU", "pl-PL", "sk-SK", "cs-CZ",
]

/// The navigation language for a device locale tag such as `zh-Hans-CN` (DESIGN N14; the core's rule).
public func navLanguageFor(_ localeTag: String) -> String { SNavNative.languageFor(localeTag) }

/// The navigation language of the device's preferred language.
public func navLanguageForDevice() -> String { navLanguageFor(Locale.preferredLanguages.first ?? "en-US") }

/// sNav's version (every platform shares it, DESIGN N15) and the core's.
public enum SNavVersion {
    public static let current = "0.2.10"
    /// The Rust core's own version.
    public static var core: String { SNavNative.version }
}

/// A route answer read as the core reads it (Superroute's with its `stops`, the Open Platform's, or sPath's); for
/// tools and tests.
public func parseRouteAnswer(_ body: Data) throws -> NavRoute {
    let out = SNavNative.routeParse(body)
    if let v = try? JSONDecoder().decode(JSONValue.self, from: out), let e = v["error"] {
        throw NavRouteError(e.stringValue ?? "\(e)")
    }
    return try JSONDecoder().decode(NavRoute.self, from: out)
}
