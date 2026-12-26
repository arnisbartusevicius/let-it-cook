import Foundation
import Testing
@testable import LetItCookCore

@Suite struct ReconcileTests {
    @Test func matchPolicyWithoutTakingOverAnExternalOverride() {
        #expect(Reconcile.action(keepAwake: true, actual: false, ownsSetting: false) == .disableSleep)
        #expect(Reconcile.action(keepAwake: true, actual: true, ownsSetting: true) == .none)
        #expect(Reconcile.action(keepAwake: false, actual: false, ownsSetting: false) == .none)
        #expect(Reconcile.action(keepAwake: false, actual: true, ownsSetting: true) == .restoreSleep)
        for wanted in [true, false] {
            #expect(Reconcile.action(keepAwake: wanted, actual: true, ownsSetting: false) == .leaveExternal)
        }
    }

    @Test func unavailableSettingOnlyAllowsRestoringOurOwnOverride() {
        #expect(Reconcile.action(keepAwake: false, actual: nil, ownsSetting: true) == .restoreSleep)
        #expect(Reconcile.action(keepAwake: false, actual: nil, ownsSetting: false) == .unavailable)
        #expect(Reconcile.action(keepAwake: true, actual: nil, ownsSetting: true) == .unavailable)
        #expect(Reconcile.action(keepAwake: true, actual: nil, ownsSetting: false) == .unavailable)
    }

    @Test func sleepNowOnlyWithLidClosedAndNoExternalDisplay() {
        #expect(Reconcile.shouldSleepNow(lidClosed: true, externalDisplayActive: false))
        #expect(!Reconcile.shouldSleepNow(lidClosed: true, externalDisplayActive: true))
        #expect(!Reconcile.shouldSleepNow(lidClosed: false, externalDisplayActive: false))
    }

    @Test func notificationsOnlyForTimerAndGuards() {
        #expect(Reconcile.restoredNotification(for: .expired) != nil)
        #expect(Reconcile.restoredNotification(for: .lowBattery(percent: 19))?.body.contains("19%") == true)
        #expect(Reconcile.restoredNotification(for: .thermal) != nil)
        #expect(Reconcile.restoredNotification(for: .agentsIdle) == nil)
        #expect(Reconcile.restoredNotification(for: .off) == nil)
    }
}
