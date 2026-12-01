import SwiftUI

/// The car screen's labels (DESIGN N44) in the 14 languages, the same words on every platform
/// (`Localizable.strings` `snav.car.*`); `SNavTexts(language:).car`.
public struct SNavCarTexts {
    public var screen: String
    /// "Navigation only", "Navigation and the current stop", "Navigation, the current stop and the list of stops".
    public var levels: [String]
    /// The stop card's section in the settings.
    public var card: String
    public var number: String
    public var address: String
    public var items: String
    public var timeWindow: String
    public var notes: String
    public var recipient: String
    public var phone: String
    /// "Passengers can see the car screen."
    public var privacy: String
    public var stops: String
    public var call: String
    public var completed: String
    public var skipped: String
    public var atStop: String
    public var close: String

    init(_ t: (String) -> String) {
        screen = t("snav.car.screen")
        levels = [t("snav.car.level_1"), t("snav.car.level_2"), t("snav.car.level_3")]
        card = t("snav.car.card")
        number = t("snav.car.number")
        address = t("snav.car.address")
        items = t("snav.car.items")
        timeWindow = t("snav.car.time_window")
        notes = t("snav.car.notes")
        recipient = t("snav.car.recipient")
        phone = t("snav.car.phone")
        privacy = t("snav.car.privacy")
        stops = t("snav.car.stops")
        call = t("snav.car.call")
        completed = t("snav.car.completed")
        skipped = t("snav.car.skipped")
        atStop = t("snav.car.at_stop")
        close = t("snav.car.close")
    }

    /// A field's label: "Stop number", "Address", …
    public func label(_ f: SNavCarField) -> String {
        switch f {
        case .number: return number
        case .address: return address
        case .items: return items
        case .timeWindow: return timeWindow
        case .notes: return notes
        case .recipient: return recipient
        case .phone: return phone
        }
    }
}

/// The phone's ready settings screen for the car screen (N44): the three levels and a switch per field of the stop
/// card, written at once into `SNavCarDisplaySettings` (the car screen follows live). Put it in a `Form` or a
/// `NavigationView` of the app's settings, or build your own on `SNavCarDisplaySettings`.
public struct SNavCarSettingsView: View {
    @ObservedObject var settings: SNavCarDisplaySettings
    let texts: SNavCarTexts

    /// `settings`: nil is the app's one (`SNavCarDisplaySettings.shared`).
    @MainActor
    public init(settings: SNavCarDisplaySettings? = nil, texts: SNavTexts = SNavTexts()) {
        self.settings = settings ?? .shared
        self.texts = texts.car
    }

    public var body: some View {
        Form {
            Section(header: Text(texts.screen)) {
                Picker(texts.screen, selection: Binding(get: { settings.level }, set: { settings.level = $0 })) {
                    ForEach(1...3, id: \.self) { l in Text(texts.levels[l - 1]).tag(l) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Section(header: Text(texts.card), footer: Text(texts.privacy)) {
                ForEach(SNavCarField.allCases, id: \.self) { f in
                    Toggle(texts.label(f), isOn: Binding(get: { settings.isOn(f) }, set: { settings.set(f, $0) }))
                        .disabled(!settings.display.showsStop)
                }
            }
        }
    }
}
