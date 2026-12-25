#if canImport(CoreLocation)
import Combine
import CoreLocation
import Foundation

/// Why `SNavDevicePositions` gives no positions, or none in the background. `code` is the same on every platform.
public struct SNavPositionsError: Error, Equatable, LocalizedError {
    public enum Code: String, Sendable {
        /// The app has no location permission: no positions (they start by themselves once it is given).
        case denied = "location_denied"
        /// No position can be read now.
        case unavailable = "location_unavailable"
        /// Positions come while the app is in front only: `UIBackgroundModes` lacks `location`.
        case background = "background_unavailable"
    }

    public let code: Code
    public let message: String
    public var errorDescription: String? { message }
}

/// The device's positions for a navigation, with the screen locked and behind other apps too (DESIGN N100): Core
/// Location at navigation accuracy, given to `nav` by itself; no `nav.update` of the app's, and no `positions` for the
/// view.
///
/// ```swift
/// let positions = SNavDevicePositions(nav: nav)
/// positions.onError = { print($0.message) }
/// positions.start()     // before or after nav.start
/// …
/// positions.stop()      // leaving the navigation; disposing the controller does it too
/// ```
///
/// With `background` (the default) the updates go on in the background when the app declares it: `UIBackgroundModes`
/// with `location` (and `audio` for the voice). Without it `onError` gets `background_unavailable` once and positions
/// come while the app is in front. The permission is the app's to ask, sNav never does; "While using" is enough for a
/// navigation started in front, and for one started on the car screen.
///
/// Started, it follows the run: once a run ends (arrived, stopped, failed) the updates stop, and the next run of the
/// same controller starts them again. macOS has no background modes: positions go on while the app runs.
@MainActor
public final class SNavDevicePositions: NSObject, CLLocationManagerDelegate {
    public let nav: NavController
    public let background: Bool
    /// Every position, after the controller had it.
    public var onFix: ((NavFix) -> Void)?
    public var onError: ((SNavPositionsError) -> Void)?
    /// Between `start` and `stop`.
    public private(set) var started = false
    /// Positions are being read now (not between two runs, nor without the permission).
    public private(set) var isRunning = false
    /// The last position read: where a run may start.
    public private(set) var lastFix: NavFix?

    private var rule = SNavPositionsRule()
    private var manager: CLLocationManager?
    private var bag = Set<AnyCancellable>()
    private var backgroundTold = false

    public init(nav: NavController, background: Bool = true) {
        self.nav = nav
        self.background = background
        super.init()
    }

    public func start() {
        guard !started else { return }
        started = true
        rule = SNavPositionsRule()
        // The state itself, not only its changes: the run may be on already.
        nav.$state.sink { [weak self] s in
            MainActor.assumeIsolated {
                guard let self, self.started else { return }
                self.apply(self.rule.wanted(s))
            }
        }.store(in: &bag)
        // The controller was disposed.
        nav.onState.sink(receiveCompletion: { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }, receiveValue: { _ in }).store(in: &bag)
    }

    public func stop() {
        guard started else { return }
        started = false
        bag.removeAll()
        apply(false)
    }

    private func apply(_ on: Bool) {
        if on {
            if manager == nil { read() }
        } else {
            manager?.stopUpdatingLocation()
            manager?.delegate = nil
            manager = nil
            isRunning = false
        }
    }

    private func read() {
        let m = CLLocationManager()
        m.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        m.activityType = .automotiveNavigation
        #if os(iOS)
        m.pausesLocationUpdatesAutomatically = false
        if background {
            // Setting it without the declared mode ends the app.
            if Self.declared(Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes")) {
                m.allowsBackgroundLocationUpdates = true
            } else if !backgroundTold {
                backgroundTold = true
                onError?(SNavPositionsError(code: .background, message: "UIBackgroundModes (Info.plist) lacks location: no navigation in the background"))
            }
        }
        #endif
        manager = m
        // Tells the permission at once, and every change of it (locationManagerDidChangeAuthorization).
        m.delegate = self
    }

    static func declared(_ modes: Any?) -> Bool { (modes as? [String])?.contains("location") ?? false }

    nonisolated static func allowed(_ status: CLAuthorizationStatus) -> Bool? {
        switch status {
        case .denied, .restricted, .notDetermined: return false
        default: return true
        }
    }

    private func permission(_ status: CLAuthorizationStatus) {
        guard let m = manager else { return }
        if Self.allowed(status) == true {
            guard !isRunning else { return }
            isRunning = true
            m.startUpdatingLocation()
        } else {
            isRunning = false
            m.stopUpdatingLocation()
            onError?(SNavPositionsError(code: .denied, message: "The app has no location permission"))
        }
    }

    // Core Location calls on the thread the manager was made on: the main one.
    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated { permission(status) }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let fixes = locations.filter { $0.horizontalAccuracy >= 0 }.map { NavFix($0) }
        MainActor.assumeIsolated { fixes.forEach(read(_:)) }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let code = (error as? CLError)?.code
        let message = error.localizedDescription
        MainActor.assumeIsolated {
            // `denied` is told with the permission.
            if code != .denied { onError?(SNavPositionsError(code: .unavailable, message: message)) }
        }
    }

    func read(_ fix: NavFix) {
        guard started else { return }
        lastFix = fix
        nav.update(fix)
        onFix?(fix)
    }
}

/// When positions are read (N100): from the start until a run has ended, and again during the next one.
struct SNavPositionsRule {
    private var ran = false

    mutating func wanted(_ state: NavState) -> Bool {
        switch state {
        case .loading, .guiding, .rerouting, .freeDrive:
            ran = true
            return true
        // Before the first run: the position a run starts from.
        case .idle, .arrived, .failed:
            return !ran
        }
    }
}
#endif
