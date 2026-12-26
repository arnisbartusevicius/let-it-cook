import Foundation
import Testing
import LetItCookCore
@testable import LetItCook

@MainActor
private final class FakePower {
    var disabled = false
    var ruleInstalled = true
    var unreadable = false
    var ignoreWrites = false
    var writes: [Bool] = []
    var messages: [String] = []
    var critical = false
    var closed = false
    var external = false
    var slept = 0
    var locks = 0
    var scans = 0
    var signals: [Int32: Activity.Signal] = [:]
    var onScan: (() -> Void)?
    var onWrite: (() -> Void)?
    var onUninstall: ((Bool) -> CommandResult)?
    let ok = CommandResult(status: 0, output: "")
    let cancel = CommandResult(status: 1, output: "cancelled (-128)")

    func client() -> PowerClient {
        PowerClient(
            ruleInstalled: { self.ruleInstalled }, read: { self.unreadable ? nil : self.disabled },
            write: { value in
                self.writes.append(value)
                self.onWrite?()
                await Task.yield()
                if !self.ignoreWrites { self.disabled = value }
                return self.ok
            },
            writeWithPrompt: { _ in self.cancel },
            sleepNow: { self.slept += 1; return self.ok },
            install: { self.cancel }, uninstall: { self.onUninstall?($0) ?? self.cancel },
            battery: { .init(percent: 90, onBattery: false) }, critical: { self.critical },
            lidClosed: { self.closed }, externalDisplay: { self.external }, locked: { self.locks > 0 },
            lock: { self.locks += 1 }, notify: { title, _ in self.messages.append(title) })
    }

    func run(_ body: @MainActor (Controller, UserDefaults) async -> Void) async {
        let suite = "app.letitcook.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = Controller(defaults: defaults, power: client()) { monitor, _ in
            self.scans += 1
            self.onScan?()
            await Task.yield()
            return (monitor, Detection(activity: Activity.Summary(signals: self.signals), processCount: 1, time: Date() - 3))
        }
        controller.start(automatic: false)
        await controller.waitForUpdates()
        await body(controller, defaults)
    }
}

@MainActor
@Suite struct ControllerTests {
    @Test func unexpectedRuleShowsRemovalErrorAndStopsAutomation() async {
        let system = FakePower()
        await system.run { controller, _ in
            controller.setMode(.auto)
            await controller.waitForUpdates()
            system.onUninstall = { [unowned system] restore in
                #expect(!restore)
                system.ruleInstalled = false
                return CommandResult(status: 1, output: "Unexpected file")
            }
            controller.removePasswordlessRule()
            await controller.waitForUpdates()
            #expect(controller.mode == .off)
            #expect(!controller.passwordlessReady)
            #expect(controller.settingsError?.contains("Unexpected file") == true)
            #expect(system.writes.isEmpty)
        }
    }

    @Test func offDuringWriteWins() async {
        let system = FakePower()
        await system.run { controller, defaults in
            system.onWrite = { [weak controller] in controller?.setMode(.off) }
            controller.setMode(.on)
            await controller.waitForUpdates()
            #expect(controller.mode == .off)
            #expect(system.writes == [true, false])
            #expect(controller.sleepDisabled == false)
            #expect(!defaults.bool(forKey: "ownsSetting"))
        }
    }

    @Test func quitDuringWriteWaitsAndRestores() async {
        let system = FakePower()
        await system.run { controller, defaults in
            controller.setMode(.on)
            while system.writes.isEmpty { await Task.yield() }
            let quit = await controller.prepareForQuit()
            #expect(quit && !system.disabled)
            #expect(system.writes == [true, false])
            #expect(!defaults.bool(forKey: "ownsSetting"))
        }
    }

    @Test func noOwnershipTransferFromExternalCommand() async {
        let system = FakePower()
        system.disabled = true
        await system.run { controller, defaults in
            controller.setMode(.on)
            await controller.waitForUpdates()
            #expect(controller.externallyDisabled)
            #expect(!defaults.bool(forKey: "ownsSetting"))
            _ = await controller.prepareForQuit()
            #expect(system.writes.isEmpty)
        }
    }

    @Test func guardRequiresRealConfirmationAndRetries() async {
        let system = FakePower()
        await system.run { controller, defaults in
            controller.setMode(.on)
            await controller.waitForUpdates()
            system.closed = true
            controller.checkLid()
            #expect(system.locks == 1)
            system.critical = true
            system.ignoreWrites = true
            for _ in 0..<2 {
                controller.requestTick()
                await controller.waitForUpdates()
                #expect(controller.restoreFailed)
                #expect(system.slept == 0)
                #expect(defaults.bool(forKey: "ownsSetting"))
            }
            #expect(system.messages.count == 1)
            system.ignoreWrites = false
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(!controller.restoreFailed && !system.disabled)
            #expect(system.slept == 1)
            #expect(system.messages.count == 2)
        }
    }

    @Test func verificationFailureKeepsRecoveryState() async {
        let system = FakePower()
        await system.run { controller, defaults in
            system.onWrite = { [weak system] in system?.unreadable = true }
            controller.setMode(.on)
            await controller.waitForUpdates()
            #expect(controller.sleepDisabled == nil && controller.powerError != nil)
            #expect(defaults.bool(forKey: "ownsSetting"))
            system.onWrite = nil
            system.unreadable = false
            controller.setMode(.off)
            await controller.waitForUpdates()
            #expect(system.writes == [true, false])
            #expect(controller.powerError == nil)
        }
    }

    @Test func cancelledSetupLeavesModeAlone() async {
        let system = FakePower()
        system.ruleInstalled = false
        await system.run { controller, _ in
            controller.setMode(.auto)
            await controller.waitForUpdates()
            #expect(controller.mode == .off)
            #expect(system.writes.isEmpty && controller.settingsError == nil)
        }
    }

    @Test func unreadableSettingDoesNotBlockEmergencyRestore() async {
        let system = FakePower()
        await system.run { controller, defaults in
            controller.setMode(.on)
            await controller.waitForUpdates()
            system.closed = true
            system.unreadable = true
            system.critical = true
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(system.writes == [true, false])
            #expect(system.slept == 0 && controller.restoreFailed)
            #expect(defaults.bool(forKey: "ownsSetting"))
            system.unreadable = false
            for _ in 0..<2 {
                controller.requestTick()
                await controller.waitForUpdates()
            }
            #expect(system.slept == 1)
            #expect(!controller.restoreFailed && !defaults.bool(forKey: "ownsSetting"))
        }
    }

    @Test func leavingAutoStopsScanningAndClearsGrace() async {
        let system = FakePower()
        await system.run { controller, _ in
            #expect(system.scans == 0)
            controller.setMode(.auto)
            await controller.waitForUpdates()
            #expect(system.scans == 1 && system.writes.isEmpty)
            system.signals = [22: .codexTurn]
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(system.writes == [true])
            system.signals = [:]
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(controller.decision.keepAwake)
            controller.setMode(.off)
            await controller.waitForUpdates()
            #expect(system.scans == 3 && system.writes == [true, false])
            controller.setMode(.auto)
            await controller.waitForUpdates()
            #expect(controller.decision.reason == .agentsIdle)
            #expect(system.writes == [true, false])
        }
    }

    @Test func staleScanIsDiscarded() async {
        let system = FakePower()
        system.signals = [22: .claudeHook]
        await system.run { controller, _ in
            system.onScan = { [weak controller] in controller?.setMode(.off) }
            controller.setMode(.auto)
            await controller.waitForUpdates()
            #expect(system.writes.isEmpty)
            #expect(controller.mode == .off && controller.detection.activity.activeCount == 0)
        }
    }

    @Test func zeroGraceRestoresOnFirstIdleSample() async {
        let system = FakePower()
        await system.run { controller, _ in
            controller.idleGraceMinutes = 0
            system.signals = [22: .cpu]
            controller.setMode(.auto)
            await controller.waitForUpdates()
            system.signals = [:]
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(system.writes == [true, false])
        }
    }

    @Test(arguments: [true, false])
    func quitWithLidClosedChecksExternalDisplay(external: Bool) async {
        let system = FakePower()
        await system.run { controller, _ in
            controller.setMode(.on)
            await controller.waitForUpdates()
            system.closed = true
            system.external = external
            let quit = await controller.prepareForQuit()
            #expect(quit && !system.disabled)
            #expect(system.slept == (external ? 0 : 1))
        }
    }

    @Test func leaveOverrideWhenRestoreIsDisabled() async {
        let system = FakePower()
        await system.run { controller, defaults in
            controller.restoreOnQuit = false
            controller.setMode(.on)
            await controller.waitForUpdates()
            let quit = await controller.prepareForQuit()
            #expect(quit && system.disabled && defaults.bool(forKey: "ownsSetting"))
            #expect(system.slept == 0)
        }
    }
}
