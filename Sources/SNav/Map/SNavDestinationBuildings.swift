import Foundation

/// The destination's building (DESIGN N102): within `withinM` of the stop the map's 3D buildings come on and the stop's
/// building is highlighted, until the guidance turns to another stop or ends. Once per stop, so a person who turns the
/// buildings off keeps them off; buildings the person had on stay on.
@MainActor
final class SNavDestinationBuildings {
    /// From how near along the route the buildings show (m).
    static let withinM = 400.0

    private let surface: SNavMapSurface
    private var shown: (id: String, at: LngLat)?
    private var marked = false
    /// Whether the buildings on the map now were turned on here, not by the person.
    private(set) var showing = false

    init(_ surface: SNavMapSurface) { self.surface = surface }

    /// Whether the stop's own point is its building: not where a walk begins (N48), not an approximate address.
    static func marks(_ stop: NavStop) -> Bool { stop.approach == nil && stop.point != "approximate" }

    func update(_ stop: NavStop?, leftM: Double, estimated: Bool) {
        let same = stop.map { s in shown.map { $0.id == s.id && $0.at == s.at } ?? false } ?? (shown == nil)
        if !same { end() }
        if showing && !surface.buildings3DOn {
            // Turned off by the person: theirs from now on, the mark goes too.
            showing = false
            unmark()
        }
        guard let stop, !same || shown == nil, !estimated, leftM <= Self.withinM else { return }
        shown = (stop.id, stop.at)
        if !surface.buildings3DOn {
            showing = true
            surface.setBuildings3DOn(true)
        }
        if Self.marks(stop) {
            marked = true
            surface.markBuilding(stop.at)
        }
    }

    private func unmark() {
        if marked { surface.markBuilding(nil) }
        marked = false
    }

    /// Another stop, the guidance over, or the option off: the map as it was.
    func end() {
        shown = nil
        unmark()
        if showing && surface.buildings3DOn { surface.setBuildings3DOn(false) }
        showing = false
    }
}
