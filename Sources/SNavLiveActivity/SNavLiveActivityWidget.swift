#if canImport(ActivityKit) && os(iOS)
import ActivityKit
import SwiftUI
import WidgetKit

/// The Live Activity of sNav's lock screen (DESIGN N93, iOS 16.2+): the next stop, its distance and arrival time, the
/// next maneuver and the stops left. `SNavLiveActivityManager` (in SNav) starts, updates and ends it from the
/// controller's `onLockScreen`; the app's Widget Extension draws it with `SNavLiveActivityWidget`.
@available(iOS 16.2, *)
public struct SNavLiveActivityAttributes: ActivityAttributes {
    public typealias ContentState = SNavLiveActivityContent

    /// The run's title (the app's; may be empty).
    public var runTitle: String

    public init(runTitle: String = "") { self.runTitle = runTitle }
}

/// The ready Live Activity widget: add `SNavLiveActivityWidget()` to the Widget Extension's `WidgetBundle`.
/// `stopsLeft` words the stops left (default English, "3 stops left").
@available(iOS 16.2, *)
public struct SNavLiveActivityWidget: Widget {
    let stopsLeft: @Sendable (Int) -> String?
    let tint: Color

    public init() {
        self.init(tint: Color(red: 0x25 / 255, green: 0x63 / 255, blue: 0xEB / 255), stopsLeft: { SNavLockScreenFormat.stopsLeft($0) })
    }

    public init(tint: Color, stopsLeft: @escaping @Sendable (Int) -> String?) {
        self.tint = tint
        self.stopsLeft = stopsLeft
    }

    public var body: some WidgetConfiguration {
        ActivityConfiguration(for: SNavLiveActivityAttributes.self) { context in
            SNavLiveActivityLockView(state: context.state, stopsLeft: stopsLeft(context.state.stopsLeft), tint: tint)
                .activityBackgroundTint(Color.black.opacity(0.75))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: SNavLockScreenFormat.symbol(s.maneuverType))
                        .font(.system(size: 28, weight: .bold)).foregroundColor(tint)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(SNavLockScreenFormat.distance(s.distanceM, miles: s.miles)).font(.headline)
                        Text(s.arrival, style: .time).font(.caption).foregroundColor(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(s.stopLabel).font(.headline).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let line = SNavLockScreenFormat.maneuverLine(s.maneuverText, distanceM: s.maneuverDistanceM, miles: s.miles) {
                        Text(line).font(.subheadline).lineLimit(2)
                    }
                }
            } compactLeading: {
                Image(systemName: SNavLockScreenFormat.symbol(s.maneuverType)).foregroundColor(tint)
            } compactTrailing: {
                Text(SNavLockScreenFormat.distance(s.distanceM, miles: s.miles)).font(.caption2)
            } minimal: {
                Image(systemName: SNavLockScreenFormat.symbol(s.maneuverType)).foregroundColor(tint)
            }
        }
    }
}

/// The lock screen's banner: the stop and its arrival, the distance, the next maneuver, the stops left.
@available(iOS 16.2, *)
struct SNavLiveActivityLockView: View {
    let state: SNavLiveActivityContent
    let stopsLeft: String?
    let tint: Color

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: SNavLockScreenFormat.symbol(state.maneuverType))
                .font(.system(size: 30, weight: .bold))
                .foregroundColor(tint)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(state.stopLabel).font(.headline).lineLimit(1)
                    Spacer()
                    Text(state.arrival, style: .time).font(.headline)
                }
                Text(SNavLockScreenFormat.distance(state.distanceM, miles: state.miles)).font(.subheadline)
                if let line = SNavLockScreenFormat.maneuverLine(state.maneuverText, distanceM: state.maneuverDistanceM, miles: state.miles) {
                    Text(line).font(.footnote).lineLimit(2)
                }
                if let stopsLeft {
                    Text(stopsLeft).font(.caption).foregroundColor(.secondary)
                }
            }
        }
        .foregroundColor(.white)
        .padding(14)
    }
}
#endif
