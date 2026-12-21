import Combine
import SwiftUI

/// The guidance view's own answer to a command of Superroute's back office (sNav Connect, DESIGN N78): `say` and
/// `restart` with a text show it in a banner at the top for `showS` seconds (the driver may close it; a newer command
/// replaces it); `end` shows its text the same way and then leaves through the view's `onExit` once the line has been
/// said — at most `exitMostS` seconds, or `exitFallbackS` when nothing is said (no text, the voice off, no voice for
/// the language). The texts are the server's, already in the driver's language. The timing lives here, apart from the
/// drawing, so it is tested without a screen.
@MainActor
final class SNavCommandBannerModel: ObservableObject {
    /// How long a `say` / `restart` banner stays (s).
    static let showS = 8.0
    /// `end` with nothing said: the view leaves after this (s).
    static let exitFallbackS = 5.0
    /// `end`: the view leaves after this at the latest, said or not (s).
    static let exitMostS = 15.0

    /// The command whose banner shows; nil: none.
    @Published private(set) var shown: NavConnectCommand?
    /// The view's `commandBanner` (false: no built-in banner; `end` still leaves).
    var enabled = true
    /// The view's `exitOnEnd`.
    var exitOnEnd = true
    /// The view's `onExit`.
    var exit: (() -> Void)?
    /// Returns once `text` has been said (true), or false at once when it is not being said (the view's speaker,
    /// `SNavSpeaker.whenSaid`); nil while the voice is off.
    var waitSaid: ((String) async -> Bool)?
    /// The clock (tests give their own).
    var sleep: (Double) async -> Void = { s in try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    private var hide: Task<Void, Never>?
    private var leave: Task<Void, Never>?
    private var bag = Set<AnyCancellable>()
    /// Counts the banners shown, so an older one's timer never hides a newer one.
    private var generation = 0

    /// Follows `nav`'s Connect commands from now on (once).
    func attach(_ nav: NavController) {
        guard bag.isEmpty else { return }
        nav.onConnectCommand.sink { [weak self] c in self?.take(c) }.store(in: &bag)
        nav.onRouteRestricted.sink { [weak self] _ in self?.routeRestricted() }.store(in: &bag)
    }

    /// The line shown when the route uses a road the vehicle may not take (DESIGN N88): the view's `routeRestricted`.
    var routeRestrictedText: String?
    /// The id of the banner a restricted route shows (a command of its own, kind `say`, never given to
    /// `onConnectCommand`).
    static let routeRestrictedId = "snav.route_restricted"

    /// The route uses a road the vehicle may not take (DESIGN N88): its line in the banner for `showS` seconds.
    func routeRestricted() {
        guard enabled, let text = routeRestrictedText, !text.isEmpty else { return }
        show(NavConnectCommand(id: Self.routeRestrictedId, kind: "say", text: text))
    }

    func detach() {
        bag.removeAll()
        hide?.cancel()
        leave?.cancel()
        hide = nil
        leave = nil
        shown = nil
    }

    /// A command applied by the core (`NavController.onConnectCommand`).
    func take(_ c: NavConnectCommand) {
        guard ["say", "restart", "end"].contains(c.kind) else { return }
        if enabled, let text = c.text, !text.isEmpty { show(c) }
        if c.kind == "end", exitOnEnd, exit != nil { scheduleExit(c.text) }
    }

    /// The driver closed the banner.
    func dismiss() {
        hide?.cancel()
        hide = nil
        shown = nil
    }

    /// Both timers done (tests).
    func settle() async {
        await hide?.value
        await leave?.value
    }

    private func show(_ c: NavConnectCommand) {
        generation += 1
        let mine = generation
        shown = c
        hide?.cancel()
        // `end`'s banner stays until the view leaves.
        guard c.kind != "end" else { hide = nil; return }
        let sleep = self.sleep
        hide = Task { [weak self] in
            await sleep(Self.showS)
            guard !Task.isCancelled, let self, self.generation == mine else { return }
            self.shown = nil
        }
    }

    private func scheduleExit(_ text: String?) {
        leave?.cancel()
        let sleep = self.sleep, wait = text.flatMap { t in waitSaid.map { w in { await w(t) } } }
        leave = Task { [weak self] in
            var said = false
            if let wait {
                // The line said, or `exitMostS`: whichever comes first (the speaker's wait cannot be cancelled).
                said = await Self.first(wait, orAfter: Self.exitMostS, sleep: sleep)
            }
            if !said { await sleep(Self.exitFallbackS) }
            guard !Task.isCancelled, let self, self.exitOnEnd, let exit = self.exit else { return }
            exit()
        }
    }

    /// `wait`'s value, or true once `seconds` passed, whichever comes first.
    private static func first(_ wait: @escaping () async -> Bool, orAfter seconds: Double,
                              sleep: @escaping (Double) async -> Void) async -> Bool {
        final class Once: @unchecked Sendable {
            let lock = NSLock()
            var c: CheckedContinuation<Bool, Never>?
            func resume(_ v: Bool) { lock.withLock { let k = c; c = nil; return k }?.resume(returning: v) }
        }
        let once = Once()
        return await withCheckedContinuation { c in
            once.lock.withLock { once.c = c }
            Task { @MainActor in once.resume(await wait()) }
            Task { @MainActor in await sleep(seconds); once.resume(true) }
        }
    }
}

/// The built-in banner of a Connect command (DESIGN N78): the server's text, a close control, in the colours of the
/// view's other cards.
struct SNavCommandBannerView: View {
    let text: String
    let texts: SNavTexts
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "megaphone.fill").font(.system(size: 15, weight: .bold)).padding(.top, 2)
            Text(text).font(.system(size: 16, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).padding(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(texts.exit)
        }
        .foregroundColor(.black)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
        .shadow(radius: 4)
        .accessibilityElement(children: .contain)
    }
}
