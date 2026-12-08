import Foundation

/// AyuGram badges, decided on the device: the member badge marks the account currently signed in.
/// Nothing leaves the device.
public final class AyuGramClientBadges {
    public static let shared = AyuGramClientBadges()
    public static let didChange = Notification.Name("AyuGram.ClientBadges.didChange")

    /// Peer ids fit in 52 bits; anything else is not a peer and never gets a badge.
    private static let maxPeerId: Int64 = 4503599627370495

    private let lock = NSLock()
    private var activeAccount: Int64?
    private var generations: [Int64: Int64] = [:]

    public init() {}

    public func badge(peerId: Int64) -> String? {
        guard peerId > 0, peerId <= Self.maxPeerId else {
            return nil
        }
        lock.lock()
        defer { lock.unlock() }
        return activeAccount == peerId ? "member" : nil
    }

    /// Bumped whenever a peer's badge changes, so cached user models re-render.
    public func generation(peerId: Int64) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return generations[peerId] ?? 0
    }

    /// Callers register interest while rendering a peer. The generation map already covers
    /// every peer that ever held a badge, so nothing has to be stored here.
    public func observe(peerId: Int64, accountId: Int64) {}

    /// The badge does not depend on the app being in the foreground; kept for the call site.
    public func setForeground(_ value: Bool) {}

    /// Badges are computed on demand, so there is nothing to reload; kept for the call site.
    public func refresh() {}

    public func setActiveAccount(_ id: Int64?) {
        let valid = id.flatMap { $0 > 0 && $0 <= Self.maxPeerId ? $0 : nil }
        lock.lock()
        guard activeAccount != valid else {
            lock.unlock()
            return
        }
        let changed = [activeAccount, valid].compactMap { $0 }
        activeAccount = valid
        for peerId in changed {
            generations[peerId, default: 0] += 1
        }
        lock.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["peerIds": changed])
        }
    }
}
