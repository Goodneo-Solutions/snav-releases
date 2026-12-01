#if os(iOS)
import Foundation
import SMap

/// `SNavOfflineRegions` over an `SMapView`'s offline regions (`offline`, `useOfflineRegion`, `useOnline`, sMap 1.6.18;
/// offline regions since 1.1.1): each box of the corridor a region in the map's style and label language (or the
/// ones given), zooms 0 to the zoom the corridor chose (DESIGN N34, MAP-SDK-DESIGN M41–M48, M146).
@MainActor
public final class SNavSMapOffline: SNavOfflineRegions {
    public let map: SMapView
    private let style: () -> SMapStyleName
    private let language: () -> String?

    public init(map: SMapView, style: (() -> SMapStyleName)? = nil, language: (() -> String?)? = nil) {
        self.map = map
        self.style = style ?? { [weak map] in map?.styleName ?? .scheme(.light) }
        self.language = language ?? { [weak map] in map?.language }
    }

    private func region(_ id: String, _ b: SNavBox, _ maxZoom: Int) throws -> SMapOfflineRegion {
        try SMapOfflineRegion(id: id, west: b.west, south: b.south, east: b.east, north: b.north, minZoom: 0, maxZoom: maxZoom,
                              style: style(), language: language())
    }

    public func estimate(id: String, box: SNavBox, maxZoom: Int) async throws -> SNavCorridorEstimate {
        let e = try await map.offline.estimate(try region(id, box, maxZoom))
        return SNavCorridorEstimate(bytes: e.bytes, fits: e.fits, allowed: e.allowed)
    }

    public func download(id: String, box: SNavBox, maxZoom: Int, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await map.offline.download(try region(id, box, maxZoom)) { done, total in
            if total > 0 { progress(Double(done) / Double(total)) }
        }
    }

    public func list() async -> [String] { map.offline.list().map(\.id) }

    public func remove(id: String) async { map.offline.remove(id) }

    public func use(id: String) -> Bool { map.useOfflineRegion(id) }

    public func useOnline() { map.useOnline() }

    public var inUse: String? { map.offlineRegionInUse }
}
#endif
