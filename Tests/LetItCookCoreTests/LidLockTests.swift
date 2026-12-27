import Foundation
import Testing
@testable import LetItCookCore

@Suite struct LidLockTests {
    let t0 = Date(timeIntervalSince1970: 1_000)

    final class Box { var lock = LidLock() }

    /// Runs one update and returns whether to lock.
    func step(
        _ box: Box, at t: TimeInterval = 0, enabled: Bool = true, lid: Bool = true,
        awake: Bool = true, external: Bool = false, locked: Bool = false
    ) -> Bool {
        box.lock.update(enabled: enabled, lidClosed: lid, keepingAwake: awake, externalDisplayActive: external,
                    screenLocked: locked, now: t0 + t)
    }

    @Test func locksWhenLidClosesWhileAwake() {
        let lock = Box()
        #expect(step(lock))
    }

    @Test func doesNotSpamWhileLockTakesEffect() {
        let lock = Box()
        #expect(step(lock, at: 0))
        #expect(!step(lock, at: 1))           // still reports unlocked a moment later: wait
        #expect(!step(lock, at: 2, locked: true))
        #expect(!step(lock, at: 10, locked: true))
    }

    @Test func retriesWhenLockSilentlyFails() {
        let lock = Box()
        #expect(step(lock, at: 0))
        #expect(step(lock, at: LidLock.retryInterval + 0.1)) // never saw it locked
    }

    @Test func clockRollbackCannotBlockLockAttempts() {
        let lock = Box()
        #expect(step(lock, at: 3600))
        #expect(step(lock, at: 1))
        #expect(!step(lock, at: 2))
    }

    @Test func locksAgainAfterLidReopens() {
        let lock = Box()
        _ = step(lock, at: 0)
        _ = step(lock, at: 1, locked: true)
        _ = step(lock, at: 2, lid: false)
        #expect(step(lock, at: 3))
    }

    @Test func undockingWithLidClosedLocksAgain() {
        // Regression: lock, dock, unlock and work on the monitor, undock with the lid still shut.
        let lock = Box()
        _ = step(lock, at: 0)
        _ = step(lock, at: 1, locked: true)
        _ = step(lock, at: 60, external: true)            // docked and unlocked
        #expect(step(lock, at: 120, external: false))     // undocked: must lock
    }

    @Test func ownerUnlockingRemotelyIsLeftAlone() {
        // Unlocked with the lid shut and no monitor (Screen Sharing): only someone with the password can do that.
        let lock = Box()
        _ = step(lock, at: 0)
        _ = step(lock, at: 1, locked: true)
        #expect(!step(lock, at: 30, locked: false))
    }

    @Test func alreadyLockedByMacOSNeedsNothing() {
        let lock = Box()
        #expect(!step(lock, locked: true))
    }

    @Test func noLockWhenSleepIsAllowed() {
        let lock = Box()
        #expect(!step(lock, awake: false))
    }

    @Test func locksWhenStayAwakeStartsWithLidAlreadyClosed() {
        let lock = Box()
        #expect(!step(lock, at: 0, awake: false))
        #expect(step(lock, at: 1, awake: true))
    }

    @Test func noLockInClamshellModeWithMonitor() {
        let lock = Box()
        #expect(!step(lock, at: 0, external: true))
        #expect(step(lock, at: 1, external: false))
    }

    @Test func respectsSetting() {
        let lock = Box()
        #expect(!step(lock, enabled: false))
    }

    @Test func lidOpenNeverLocks() {
        let lock = Box()
        #expect(!step(lock, lid: false))
    }
}
