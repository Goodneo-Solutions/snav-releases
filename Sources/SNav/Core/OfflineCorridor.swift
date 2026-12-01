import Combine
import Foundation

/// A box of the offline corridor, in degrees.
public struct SNavBox: Equatable, Sendable {
    public var west: Double
    public var south: Double
    public var east: Double
    public var north: Double

    public init(west: Double, south: Double, east: Double, north: Double) {
        self.west = west
        self.south = south
        self.east = east
        self.north = north
    }

    public func contains(_ p: LngLat) -> Bool { p.lng >= west && p.lng <= east && p.lat >= south && p.lat <= north }
}

/// What the map service says of one box before it is downloaded (sMap's estimate).
public struct SNavCorridorEstimate: Equatable, Sendable {
    /// The download's size.
    public var bytes: Int64
    /// The box fits in one region file at the zoom asked.
    public var fits: Bool
    /// The map key or token may download offline regions (MAP-SDK-DESIGN M46).
    public var allowed: Bool

    public init(bytes: Int64, fits: Bool, allowed: Bool) {
        self.bytes = bytes
        self.fits = fits
        self.allowed = allowed
    }
}

/// The offline regions the corridor uses (DESIGN N34). sMap's iOS offline API takes one box per region
/// (MAP-SDK-DESIGN M146), so each box of the corridor is a region of its own, `<corridor>-<box>`. On iOS
/// `SNavSMapOffline` implements it over an `SMapView`'s `offline` and `useOfflineRegion`; tests with a recorder.
@MainActor
public protocol SNavOfflineRegions: AnyObject {
    func estimate(id: String, box: SNavBox, maxZoom: Int) async throws -> SNavCorridorEstimate
    /// Downloads one box; `progress` gets the fraction of this box done (0–1), on any thread.
    func download(id: String, box: SNavBox, maxZoom: Int, progress: @escaping @Sendable (Double) -> Void) async throws
    /// The ids of the regions kept on this device.
    func list() async -> [String]
    func remove(id: String) async
    /// Shows the region instead of the map service; false when it is not ready.
    func use(id: String) -> Bool
    /// Reads the map service again.
    func useOnline()
    /// The region the map shows now; nil while it reads the map service.
    var inUse: String? { get }
}

/// Where the corridor is.
public enum SNavCorridorStatus: String, Sendable {
    /// Nothing asked yet (no route).
    case idle
    case estimating
    case downloading
    /// Kept on this device; shown when the connection is lost.
    case ready
    /// The map key may not download offline regions (a map token always may, M46); not asked again in the run.
    case notAllowed = "not_allowed"
    /// A box too large for one region file even at the lowest zoom tried.
    case tooLarge = "too_large"
    /// The download failed (no connection, refused); asked again at the next reroute.
    case failed
}

/// The corridor's state: its id (each box a region `<regionId>-<index>`), how many boxes, the zoom, the download's
/// fraction over every box together, why it failed or was refused.
public struct SNavCorridorState: Equatable, Sendable {
    public var status: SNavCorridorStatus
    public var regionId: String?
    public var boxes: Int
    public var maxZoom: Int
    public var fraction: Double
    public var reason: String?

    public init(status: SNavCorridorStatus, regionId: String? = nil, boxes: Int = 0, maxZoom: Int = 0, fraction: Double = 0,
                reason: String? = nil) {
        self.status = status
        self.regionId = regionId
        self.boxes = boxes
        self.maxZoom = maxZoom
        self.fraction = fraction
        self.reason = reason
    }
}

/// The map kept offline along the run (DESIGN N34, optional, `offlineCorridor`, off by default): the route's shape cut
/// into pieces of about `pieceM` metres, each piece's box widened by `bufferM`; the first `maxBoxes` boxes are one
/// corridor `snav-corridor-<run>-<n>`, kept as one sMap region per box `snav-corridor-<run>-<n>-<box>` (sMap's iOS
/// offline API takes one box per region, MAP-SDK-DESIGN M146), with one state and one progress for them all. Every box
/// is estimated first at zoom `maxZoom`, else 14, else 12 (the highest zoom every box fits), then downloaded in the
/// background. Built at the route's start and again when a reroute leaves the corridor or, on a run longer than the
/// boxes reach, once the vehicle is past half of them; a corridor replaced is removed once the new one is in, and the
/// corridors of earlier runs at the first download (never the region the map shows). While the connection is lost the
/// map shows the box the vehicle is in and changes box as it moves on, and reads the map service again once the
/// connection is back (only when sNav switched it). Downloads are billed as their tiles; only a map token or a map key
/// that may download offline regions can (M46).
@MainActor
public final class SNavOfflineCorridor: ObservableObject {
    /// The ids of the corridor's regions start with this.
    public nonisolated static let prefix = "snav-corridor-"
    /// The most boxes of one corridor (MAP-SDK-DESIGN M146, as on Windows and the web).
    public nonisolated static let maxBoxes = 32

    public let nav: NavController
    public let regions: SNavOfflineRegions
    /// A piece's length along the shape (metres).
    public let pieceM: Double
    /// How far each piece's box reaches beyond the shape (metres).
    public let bufferM: Double
    /// The highest zoom downloaded; 14 and 12 are tried when a box would not fit.
    public let maxZoom: Int

    /// The corridor's state.
    @Published public private(set) var state = SNavCorridorState(status: .idle)
    /// Every change of `state`.
    public var onChange: ((SNavCorridorState) -> Void)?
    /// The boxes of the corridor asked last (downloading or ready).
    public private(set) var boxes: [SNavBox] = []
    /// The corridor downloaded and kept (its boxes are `<regionId>-<index>`); nil before.
    public private(set) var regionId: String?
    /// The sMap regions of the corridor kept, one per box.
    public var regionIds: [String] { regionId.map { id in kept.indices.map { Self.boxId(id, $0) } } ?? [] }

    /// Whether the connection is up (the controller's, tests may set their own).
    var isOnline: () -> Bool
    private let run = String(Int64(Date().timeIntervalSince1970 * 1000))
    private var kept: [SNavBox] = []
    private var truncated = false
    private var cleaned = false
    private var switched = false
    private var seq = 0
    private var position: LngLat?
    private var build: Task<Void, Never>?
    private var pending: [Task<Void, Never>] = []
    private var bag = Set<AnyCancellable>()

    public init(nav: NavController, regions: SNavOfflineRegions, pieceM: Double = 15_000, bufferM: Double = 1000, maxZoom: Int = 15) {
        self.nav = nav
        self.regions = regions
        self.pieceM = pieceM
        self.bufferM = bufferM
        self.maxZoom = maxZoom
        isOnline = { [weak nav] in nav?.online ?? true }
    }

    /// Starts following the controller; a route held already is taken at once.
    @discardableResult
    public func attach() -> SNavOfflineCorridor {
        guard bag.isEmpty else { return self }
        // A new route starts where the vehicle is: all of it lies ahead.
        nav.onRoute.sink { [weak self] r in self?.plan(r.legs.flatMap(\.shape)) }.store(in: &bag)
        nav.onProgress.sink { [weak self] p in
            guard let self, let r = self.nav.route else { return }
            self.moved(p.snapped.point) { Self.ahead(r, p) }
        }.store(in: &bag)
        nav.onConnection.sink { [weak self] online in self?.connection(online) }.store(in: &bag)
        nav.onState.sink { [weak self] s in
            if s == .idle { self?.build?.cancel(); self?.build = nil }
        }.store(in: &bag)
        if let r = nav.route { plan(r.legs.flatMap(\.shape)) }
        return self
    }

    /// Stops following the controller and any download; the regions stay (removed by the next run's corridor).
    public func detach() {
        bag.removeAll()
        build?.cancel()
        build = nil
    }

    /// Waits for the work under way (tests and apps that wait for it).
    public func settle() async {
        while !pending.isEmpty {
            let open = pending.removeFirst()
            await open.value
        }
    }

    private func set(_ s: SNavCorridorState) {
        state = s
        onChange?(s)
    }

    // MARK: pure rules

    /// The region of box `index` of corridor `id`.
    public nonisolated static func boxId(_ id: String, _ index: Int) -> String { "\(id)-\(index)" }

    /// The boxes covering `shape`: pieces of about `pieceM` metres, each widened by `bufferM` (every piece).
    public nonisolated static func pieces(_ shape: [LngLat], bufferM: Double = 1000, pieceM: Double = 15_000) -> [SNavBox] {
        guard let first = shape.first else { return [] }
        var out: [SNavBox] = []
        var piece = [first]
        var len = 0.0
        for i in shape.indices.dropFirst() {
            len += metres(shape[i - 1], shape[i])
            piece.append(shape[i])
            if len >= pieceM {
                out.append(box(piece, bufferM))
                piece = [shape[i]]
                len = 0
            }
        }
        if piece.count > 1 || out.isEmpty { out.append(box(piece, bufferM)) }
        return out
    }

    /// The shape still ahead: the current leg from the snapped segment on, then the legs after it.
    public nonisolated static func ahead(_ route: NavRoute, _ progress: NavProgress?) -> [LngLat] {
        let leg = progress.map { min(max($0.leg, 0), max(route.legs.count - 1, 0)) } ?? 0
        var out: [LngLat] = []
        for l in leg..<max(route.legs.count, leg) {
            let shape = route.legs[l].shape
            if l == leg, let p = progress {
                out.append(p.snapped.point)
                let from = max(p.snapped.seg, 0) + 1
                if from < shape.count { out.append(contentsOf: shape[from...]) }
            } else {
                out.append(contentsOf: shape)
            }
        }
        return out
    }

    /// True when every point of `shape` lies in one of `boxes`.
    public nonisolated static func covers(_ boxes: [SNavBox], _ shape: [LngLat]) -> Bool {
        !boxes.isEmpty && shape.allSatisfy { p in boxes.contains { $0.contains(p) } }
    }

    /// The box to show at `at`: `current` while it holds the vehicle, else the first box after it that does, else any
    /// that does; nil when none does.
    public nonisolated static func pick(_ boxes: [SNavBox], at: LngLat, current: Int?) -> Int? {
        if let c = current, boxes.indices.contains(c), boxes[c].contains(at) { return c }
        let from = min(max(current ?? 0, 0), boxes.count)
        if let i = boxes[from...].firstIndex(where: { $0.contains(at) }) { return i }
        return boxes[..<from].firstIndex { $0.contains(at) }
    }

    private nonisolated static func box(_ points: [LngLat], _ bufferM: Double) -> SNavBox {
        let south = points.map(\.lat).min()!, north = points.map(\.lat).max()!
        let dLat = bufferM / 110_540
        let dLng = bufferM / (111_320 * max(cos((south + north) / 2 * .pi / 180), 0.01))
        return SNavBox(west: points.map(\.lng).min()! - dLng, south: south - dLat, east: points.map(\.lng).max()! + dLng, north: north + dLat)
    }

    private nonisolated static func metres(_ a: LngLat, _ b: LngLat) -> Double {
        let x = (b.lng - a.lng) * 111_320 * cos((a.lat + b.lat) / 2 * .pi / 180)
        let y = (b.lat - a.lat) * 110_540
        return (x * x + y * y).squareRoot()
    }

    // MARK: the run

    /// The vehicle at `at`: while the map shows the corridor, the box it is in; on a run longer than the boxes reach,
    /// once it is in the second half of them (and no longer in the first), the corridor moves on from `ahead`.
    func moved(_ at: LngLat, ahead: () -> [LngLat]) {
        position = at
        if switched, let id = regionId, let inUse = regions.inUse, inUse.hasPrefix("\(id)-") {
            let now = Int(inUse.dropFirst(id.count + 1))
            if let next = Self.pick(kept, at: at, current: now), next != now { _ = regions.use(id: Self.boxId(id, next)) }
        }
        guard truncated, state.status != .estimating, state.status != .downloading else { return }
        let half = boxes.count / 2
        if boxes[half...].contains(where: { $0.contains(at) }) && !boxes[..<half].contains(where: { $0.contains(at) }) {
            plan(ahead(), force: true)
        }
    }

    /// The connection lost (the corridor shown, the box the vehicle is in) or back (the map service again).
    func connection(_ online: Bool) {
        if !online {
            if regionId != nil, regions.inUse == nil, show() { switched = true }
        } else if switched {
            switched = false
            regions.useOnline()
        }
    }

    private func show() -> Bool {
        guard let id = regionId, !kept.isEmpty else { return false }
        let i = position.flatMap { Self.pick(kept, at: $0, current: nil) } ?? 0
        return regions.use(id: Self.boxId(id, i))
    }

    /// The corridor for the shape ahead: kept when the one asked still covers it, else a new one.
    func plan(_ shape: [LngLat], force: Bool = false) {
        guard !shape.isEmpty, state.status != .notAllowed else { return }
        let pieces = Self.pieces(shape, bufferM: bufferM, pieceM: pieceM)
        let first = Array(pieces.prefix(Self.maxBoxes))
        if !force, ![.failed, .idle, .tooLarge].contains(state.status) {
            // The corridor asked still holds the route as far as it reaches: nothing to do.
            var reach = shape
            if pieces.count > Self.maxBoxes {
                reach = Array(shape.prefix { p in first.contains { $0.contains(p) } })
            }
            if Self.covers(boxes, reach) { return }
        }
        truncated = pieces.count > Self.maxBoxes
        boxes = first
        build?.cancel()
        let task = Task { [weak self] in guard let self else { return }; await self.build(first) }
        build = task
        pending.append(task)
    }

    private struct Refused: Error {}

    private func build(_ boxes: [SNavBox]) async {
        seq += 1
        let id = "\(Self.prefix)\(run)-\(seq)"
        do {
            if !cleaned {
                // The corridors of earlier runs (never the region the map shows, never the one kept).
                cleaned = true
                let keep = regionId
                for old in await regions.list()
                where old.hasPrefix(Self.prefix) && old != regions.inUse && !(keep.map { old.hasPrefix("\($0)-") } ?? false) {
                    await regions.remove(id: old)
                }
            }
            try Task.checkCancellation()
            set(SNavCorridorState(status: .estimating, regionId: id, boxes: boxes.count))
            var zoom: Int?
            var sizes: [Int64] = []
            var seen = Set<Int>()
            for z in [maxZoom, 14, 12] where z <= maxZoom && seen.insert(z).inserted {
                var got: [Int64] = []
                var fits = true
                for (i, b) in boxes.enumerated() {
                    let e = try await regions.estimate(id: Self.boxId(id, i), box: b, maxZoom: z)
                    try Task.checkCancellation()
                    if !e.allowed {
                        set(SNavCorridorState(status: .notAllowed, regionId: id, boxes: boxes.count, reason: "not_allowed"))
                        return
                    }
                    if !e.fits { fits = false; break }
                    got.append(e.bytes)
                }
                if fits { zoom = z; sizes = got; break }
            }
            guard let z = zoom else {
                set(SNavCorridorState(status: .tooLarge, regionId: id, boxes: boxes.count, reason: "too_large"))
                return
            }
            set(SNavCorridorState(status: .downloading, regionId: id, boxes: boxes.count, maxZoom: z))
            let total = sizes.reduce(0, +)
            let weights = sizes.map { total > 0 ? Double($0) / Double(total) : 1 / Double(sizes.count) }
            var done = 0.0
            do {
                for (i, b) in boxes.enumerated() {
                    let before = done, w = weights[i]
                    try await regions.download(id: Self.boxId(id, i), box: b, maxZoom: z) { [weak self] f in
                        Task { @MainActor [weak self] in
                            guard let self, self.state.status == .downloading, self.state.regionId == id else { return }
                            var s = self.state
                            s.fraction = min(before + w * min(max(f, 0), 1), 1)
                            self.set(s)
                        }
                    }
                    try Task.checkCancellation()
                    done += w
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The boxes of this corridor downloaded so far go; the corridor kept before stays.
                for i in boxes.indices where Self.boxId(id, i) != regions.inUse { await regions.remove(id: Self.boxId(id, i)) }
                throw error
            }
            let previous = regionId
            let inUse = regions.inUse
            regionId = id
            kept = boxes
            // The map shows the earlier corridor (offline): the new one takes its place before it goes.
            if let previous, let inUse, inUse.hasPrefix("\(previous)-") {
                if show() { switched = true }
            } else if !isOnline(), inUse == nil {
                if show() { switched = true }
            }
            for old in await regions.list() where old.hasPrefix(Self.prefix) && !old.hasPrefix("\(id)-") && old != regions.inUse {
                await regions.remove(id: old)
            }
            set(SNavCorridorState(status: .ready, regionId: id, boxes: boxes.count, maxZoom: z, fraction: 1))
        } catch is CancellationError {
            // A newer corridor (or the run's end) took over.
        } catch {
            if Task.isCancelled { return }
            set(SNavCorridorState(status: .failed, regionId: id, boxes: boxes.count, reason: (error as? LocalizedError)?.errorDescription ?? "\(error)"))
        }
    }
}
