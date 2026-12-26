import Foundation
import Testing
@testable import LetItCookCore

@Suite struct PolicyTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func offNeverKeepsAwake() {
        let d = Policy.evaluate(PolicyInput(mode: .off, now: now, activeAgentCount: 3, lastAgentActivity: now))
        #expect(d == Decision(keepAwake: false, reason: .off))
    }

    @Test func onWithoutTimer() {
        let d = Policy.evaluate(PolicyInput(mode: .on, now: now))
        #expect(d == Decision(keepAwake: true, reason: .manual(until: nil)))
    }

    @Test func onWithFutureTimer() {
        let until = now.addingTimeInterval(60)
        let d = Policy.evaluate(PolicyInput(mode: .on, onUntil: until, now: now))
        #expect(d == Decision(keepAwake: true, reason: .manual(until: until)))
    }

    @Test(arguments: [0.0, -1.0, -3600.0])
    func onWithExpiredTimer(offset: TimeInterval) {
        let d = Policy.evaluate(PolicyInput(mode: .on, onUntil: now.addingTimeInterval(offset), now: now))
        #expect(d == Decision(keepAwake: false, reason: .expired, timerExpired: true))
    }

    @Test func autoWithActiveAgents() {
        let d = Policy.evaluate(PolicyInput(mode: .auto, now: now, activeAgentCount: 2, lastAgentActivity: now))
        #expect(d == Decision(keepAwake: true, reason: .agentsActive(count: 2)))
    }

    @Test func autoWithinGrace() {
        let last = now.addingTimeInterval(-120)
        let d = Policy.evaluate(PolicyInput(mode: .auto, now: now, lastAgentActivity: last, idleGrace: 600))
        #expect(d == Decision(keepAwake: true, reason: .agentsGrace(until: last.addingTimeInterval(600))))
    }

    @Test func autoAfterGrace() {
        let d = Policy.evaluate(PolicyInput(mode: .auto, now: now, lastAgentActivity: now.addingTimeInterval(-600), idleGrace: 600))
        #expect(d == Decision(keepAwake: false, reason: .agentsIdle))
    }

    @Test func autoNeverSeen() {
        let d = Policy.evaluate(PolicyInput(mode: .auto, now: now))
        #expect(d == Decision(keepAwake: false, reason: .agentsIdle))
    }

    @Test func lowBatteryOverridesOnAndAuto() {
        let battery = BatteryState(percent: 15, onBattery: true)
        for mode in [Mode.on, .auto] {
            let d = Policy.evaluate(PolicyInput(mode: mode, now: now, activeAgentCount: 1, lastAgentActivity: now, battery: battery))
            #expect(d == Decision(keepAwake: false, reason: .lowBattery(percent: 15)))
        }
    }

    @Test func batteryAtThresholdTriggersGuard() {
        let d = Policy.evaluate(PolicyInput(mode: .on, now: now, battery: BatteryState(percent: 20, onBattery: true), batteryThreshold: 20))
        #expect(d.keepAwake == false)
    }

    @Test func lowBatteryWhileChargingIsFine() {
        let d = Policy.evaluate(PolicyInput(mode: .on, now: now, battery: BatteryState(percent: 5, onBattery: false)))
        #expect(d.keepAwake)
    }

    @Test func batteryGuardCanBeDisabled() {
        let d = Policy.evaluate(PolicyInput(
            mode: .on, now: now, battery: BatteryState(percent: 5, onBattery: true), batteryGuardEnabled: false
        ))
        #expect(d.keepAwake)
    }

    @Test func thermalOverrides() {
        let d = Policy.evaluate(PolicyInput(mode: .on, now: now, thermalCritical: true))
        #expect(d == Decision(keepAwake: false, reason: .thermal))
    }

    @Test func expiryWinsOverGuards() {
        // An expired timer must still report expiry so the mode gets reset, even when a guard would also apply.
        let d = Policy.evaluate(PolicyInput(
            mode: .on, onUntil: now, now: now, battery: BatteryState(percent: 1, onBattery: true), thermalCritical: true
        ))
        #expect(d.timerExpired)
    }
}
