import Foundation

public struct LidLock: Sendable {
    /// Minimum time between lock attempts while the screen still reports unlocked.
    public static let retryInterval: TimeInterval = 3

    // A deliberate unlock during the same closure (e.g. Screen Sharing) should stick.
    public private(set) var confirmedThisClosure = false
    private var lastAttempt: Date?

    public init() {}

    /// Call on every lid, display, lock-state or power change, and on each tick.
    /// Returns true when the caller should lock now.
    public mutating func update(
        enabled: Bool, lidClosed: Bool, keepingAwake: Bool, externalDisplayActive: Bool,
        screenLocked: Bool, now: Date
    ) -> Bool {
        // Lid open, or clamshell mode with a monitor: someone is using the Mac. Start over, so that
        // closing the lid or unplugging the monitor later locks again.
        guard lidClosed, !externalDisplayActive else {
            confirmedThisClosure = false
            lastAttempt = nil
            return false
        }
        if screenLocked {
            confirmedThisClosure = true
            return false
        }
        guard enabled, keepingAwake, !confirmedThisClosure else { return false }
        if let last = lastAttempt, now >= last, now.timeIntervalSince(last) < Self.retryInterval { return false }
        lastAttempt = now
        return true
    }
}
