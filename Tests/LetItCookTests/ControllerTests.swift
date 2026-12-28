import Foundation
import SwiftUI
import Testing
import LetItCookCore
@testable import LetItCook

// A UserDefaults suite leaves an empty preference file behind even after removal.
private final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func integer(forKey key: String) -> Int { values[key] as? Int ?? 0 }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func set(_ value: Int, forKey key: String) { values[key] = value }
}

@MainActor
private final class FakePower {
    var disabled = false
    var ruleInstalled = true
    var unreadable = false
    var ignoreWrites = false
    var writes: [Bool] = []
    var messages: [String] = []
    var critical = false
    var battery: BatteryState? = .init(percent: 90, onBattery: false)
    var denyWrites = false
    var sampleAge: TimeInterval = 3
    var closed = false
    var external = false
    var slept = 0
    var locks = 0
    var scans = 0
    var signals: [Int32: Activity.Signal] = [:]
    var onScan: (() -> Void)?
    var onRead: (() -> Void)?
    var onWrite: (() -> Void)?
    var onUninstall: ((Bool) -> CommandResult)?
    let ok = CommandResult(status: 0, output: "")
    let cancel = CommandResult(status: 1, output: "cancelled (-128)")

    func client() -> PowerClient {
        PowerClient(
            ruleInstalled: { self.ruleInstalled }, read: {
                self.onRead?()
                return self.unreadable ? nil : self.disabled
            },
            write: { value in
                self.writes.append(value)
                self.onWrite?()
                await Task.yield()
                if self.denyWrites { return CommandResult(status: 1, output: "sudo: a password is required") }
                if !self.ignoreWrites { self.disabled = value }
                return self.ok
            },
            writeWithPrompt: { _ in self.cancel },
            sleepNow: { self.slept += 1; return self.ok },
            install: { self.cancel }, uninstall: { self.onUninstall?($0) ?? self.cancel },
            battery: { self.battery }, critical: { self.critical },
            lidClosed: { self.closed }, externalDisplay: { self.external }, locked: { self.locks > 0 },
            lock: { self.locks += 1 }, notify: { title, _ in self.messages.append(title) })
    }

    func run(_ body: @MainActor (Controller, UserDefaults) async -> Void) async {
        let defaults = MemoryDefaults()
        let controller = Controller(defaults: defaults, power: client()) { monitor, _ in
            self.scans += 1
            self.onScan?()
            await Task.yield()
            let agents = self.signals.keys.sorted().map {
                AgentActivity(pid: $0, name: "codex", cpuFraction: nil, isBusy: true)
            }
            return (monitor, Detection(report: AgentReport(agents: agents, hasBaseline: true),
                                       activity: Activity.Summary(signals: self.signals),
                                       processCount: 1, time: Date() - self.sampleAge))
        }
        controller.start(automatic: false)
        await controller.waitForUpdates()
        await body(controller, defaults)
    }
}

@MainActor
@Suite struct ControllerTests {
    @Test func manualTimerCanBeChangedOrRemovedWithoutSwitchingOff() async {
        let system = FakePower()
        await system.run { controller, _ in
            controller.setMode(.on)
            await controller.waitForUpdates()
            #expect(controller.onUntil == nil)
            for minutes in MenuView.timerMinutes {
                controller.setMode(.on, for: TimeInterval(minutes * 60))
                await controller.waitForUpdates()
                #expect(controller.onUntil != nil)
                #expect(controller.onDuration == TimeInterval(minutes * 60))
            }
            controller.setMode(.on)
            await controller.waitForUpdates()
            #expect(controller.mode == .on && controller.onDuration == nil && controller.onUntil == nil)
            #expect(system.writes == [true])
        }
    }

    @Test func autoKeepsThePreviousListUntilTheNewScanIsReady() async {
        let system = FakePower()
        await system.run { controller, _ in
            for count in [1, 3, 2, 0] {
                let previous = controller.menuAgents
                controller.setMode(.on)
                await controller.waitForUpdates()
                system.signals = Dictionary(uniqueKeysWithValues: (0..<count).map { (Int32($0 + 10), .codexTurn) })
                controller.setMode(.auto)
                #expect(controller.menuAgents == previous)
                #expect(controller.detection.activity.activeCount == 0)
                #expect(controller.status.style == .checking)
                system.onRead = { [weak controller] in
                    #expect(controller?.menuAgents == previous)
                    system.onRead = nil
                }
                await controller.waitForUpdates()
                #expect(controller.menuAgents.reduce(0) { $0 + $1.count } == count)
            }
            #expect(controller.decision.reason == .agentsIdle)
            #expect(!system.disabled)
        }
    }

    @Test func thePreviousListCannotKeepTheMacAwakeOrSurviveAWatchListChange() async {
        let system = FakePower()
        await system.run { controller, _ in
            system.signals = [10: .codexTurn]
            controller.setMode(.auto)
            await controller.waitForUpdates()
            controller.setMode(.off)
            await controller.waitForUpdates()
            system.signals = [:]
            controller.setMode(.auto)
            #expect(controller.menuAgents.map(\.id) == ["codex"])
            await controller.waitForUpdates()
            #expect(controller.menuAgents.isEmpty)
            #expect(system.writes == [true, false])
            system.signals = [11: .codexTurn]
            controller.requestTick()
            await controller.waitForUpdates()
            controller.setMode(.off)
            await controller.waitForUpdates()
            controller.agentNamesDraft = "claude"
            controller.commitAgentNames()
            #expect(controller.menuAgents.isEmpty)
            await controller.waitForUpdates()
        }
    }

    @Test func menuBarIconsKeepOneCompactSlot() throws {
        _ = NSApplication.shared
        let rect = NSRect(x: 0, y: 0, width: MenuBarIcon.size.width, height: NSStatusBar.system.thickness)
        let button = NSStatusBarButton(frame: rect)
        button.toolTip = "Old status"
        MenuBarIcon.configure(button)
        #expect(button.toolTip == nil)
        #expect(rect.width <= 16)
        #expect(button.imagePosition == .imageOnly)
        #expect(button.imageScaling == .scaleNone)
        // A detached button keeps its assigned frame even if AppKit would
        // resize the live status item and move an attached popover.
        var anchorSize: NSSize?
        for style in Status.Style.allCases {
            let status = Status(style: style, title: "", detail: "")
            let image = try #require(status.barIcon.image)
            #expect(image.isTemplate)
            #expect(image.size == MenuBarIcon.size)
            #expect(image.alignmentRect == NSRect(origin: .zero, size: image.size))
            button.image = image
            if anchorSize == nil { anchorSize = button.fittingSize }
            #expect(button.fittingSize == anchorSize, "Anchor changed for \(status.barIcon)")
        }
    }

    @Test(arguments: [1, 2])
    func menuFlamesStayDistinctAtMenuBarScale(_ scale: Int) throws {
        _ = NSApplication.shared
        func ink(_ style: Status.Style) throws -> Int {
            let image = try #require(Status(style: style, title: "", detail: "").barIcon.image)
            let bitmap = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 16 * scale, pixelsHigh: 18 * scale,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            bitmap.size = image.size
            let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            let rect = NSRect(origin: .zero, size: image.size)
            context.cgContext.clear(rect)
            image.draw(in: rect)
            var count = 0
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    if (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) >= 0.5 { count += 1 }
                }
            }
            return count
        }
        let outline = try ink(.monitoring)
        let filled = try ink(.awake)
        #expect(outline > 0)
        #expect(filled > outline)
    }

    @Test func settingsPanesFitOneWindow() async {
        _ = NSApplication.shared
        await FakePower().run { controller, _ in
            let window = SettingsWindow(controller: controller)
            #expect(window.styleMask.contains(.fullSizeContentView))
            #expect(window.appearance?.name == .darkAqua)
            let size = window.frame.size
            for pane in SettingsView.Pane.allCases {
                let host = NSHostingController(rootView: SettingsView(controller: controller, pane: pane))
                for proposed in [size, NSSize(width: size.width, height: 300)] {
                    let layout = host.sizeThatFits(in: proposed)
                    #expect(layout.width <= proposed.width, "Pane \(pane) size \(layout)")
                    #expect(layout.height <= proposed.height, "Pane \(pane) size \(layout)")
                }
            }
        }
    }

    @Test func activityAndDecisionChangeTogether() async {
        let system = FakePower()
        await system.run { controller, _ in
            system.signals = [10: .codexTurn]
            controller.setMode(.auto)
            await controller.waitForUpdates()
            #expect(controller.status.style == .awake)
            system.signals = [:]
            var countDuringRead: Int?
            system.onRead = { [weak controller] in
                countDuringRead = controller?.detection.activity.activeCount
            }
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(countDuringRead == 1)
            #expect(controller.detection.activity.activeCount == 0)
            #expect(controller.status.style == .grace)
        }
    }

    @Test func rearrangingTheSameAgentsKeepsTheCurrentSleepDelay() async {
        let system = FakePower()
        await system.run { controller, _ in
            system.signals = [11: .codexTurn]
            controller.setMode(.auto)
            await controller.waitForUpdates()
            system.signals = [:]
            controller.requestTick()
            await controller.waitForUpdates()
            let deadline = controller.decision.reason
            #expect(controller.status.style == .grace)
            let scans = system.scans

            controller.agentNamesDraft = AgentMatcher.defaultNames.reversed().joined(separator: " ") + ", codex"
            #expect(controller.watchesDefaultAgents)
            controller.commitAgentNames()
            await controller.waitForUpdates()
            #expect(controller.decision.reason == deadline)
            #expect(system.scans == scans)
            #expect(system.disabled)

            controller.agentNamesDraft = "claude"
            #expect(!controller.watchesDefaultAgents)
            controller.commitAgentNames()
            await controller.waitForUpdates()
            #expect(system.scans > scans)
            #expect(!system.disabled)
        }
    }

    @Test func panelFollowsTheIconOnASecondaryDisplay() {
        let visible = NSRect(x: -1728, y: -168, width: 1728, height: 1100)
        func frame(at x: CGFloat) -> NSRect {
            let item = NSRect(x: x, y: visible.maxY, width: 32, height: 33)
            return MenuPanel.placement(for: item, size: MenuView.size, visible: visible, scale: 2)
        }
        let centered = frame(at: -849.4)
        #expect(centered.midX == -833.5)
        #expect(centered.maxY == visible.maxY - 5)
        #expect(centered.size == MenuView.size)
        #expect(frame(at: visible.minX).minX == visible.minX + 6)
        #expect(frame(at: visible.maxX - 32).maxX == visible.maxX - 6)
    }

    @Test func panelClearsTheMenuBarWhenItOverlaysFullScreenContent() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let item = NSRect(x: 800, y: 876, width: 32, height: 24)
        let frame = MenuPanel.placement(for: item, size: MenuView.size, visible: screen, scale: 1)
        #expect(frame.midX == item.midX)
        #expect(frame.maxY == item.minY - 5)
    }

    @Test func popoverKeepsItsSizeDuringChecksAndRecovery() async {
        let system = FakePower()
        await system.run { controller, _ in
            _ = NSApplication.shared
            let menu = NSHostingView(rootView: MenuView(controller: controller, openSettings: {}))
            let initial = menu.fittingSize
            #expect(initial == MenuView.size)
            for mode in [Mode.auto, .on, .off] {
                controller.setMode(mode, for: mode == .on ? 900 : nil)
                #expect(menu.fittingSize == initial)
                await controller.waitForUpdates()
                #expect(menu.fittingSize == initial)
            }
            system.disabled = true
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(controller.status.style == .warning)
            #expect(menu.fittingSize == initial)
        }
    }

    @Test func rapidModeChangesResolveOnlyTheLastRequest() async {
        let system = FakePower()
        await system.run { controller, _ in
            controller.setMode(.on, for: 900)
            let starting = controller.status
            controller.setMode(.auto)
            let scanning = controller.status
            controller.setMode(.off)
            let stopping = controller.status
            #expect([starting, scanning, stopping].allSatisfy { $0.style == .checking })
            #expect(starting != scanning && scanning != stopping)
            await controller.waitForUpdates()
            #expect(controller.status.style == .normal)
            #expect(controller.mode == .off)
            #expect(controller.onUntil == nil && controller.onDuration == nil)
            #expect(system.writes.isEmpty)
        }
    }

    @Test func menuFollowsVerifiedState() async {
        let system = FakePower()
        await system.run { controller, _ in
            #expect(controller.status.style == .normal)
            controller.setMode(.auto)
            #expect(controller.status.style == .checking)
            await controller.waitForUpdates()
            #expect(controller.status.style == .monitoring)
            system.signals = [22: .conversation]
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(controller.status.style == .awake)
            system.signals = [:]
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(controller.status.style == .grace)
            #expect(controller.status.barIcon == .system("timer"))
            controller.endGrace()
            await controller.waitForUpdates()
            #expect(controller.status.style == .monitoring)
            system.unreadable = true
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(controller.status.style == .warning)
        }
    }

    @Test func nestedActivityUsesItsOwnNameAndExcludesIdleSiblings() {
        let report = AgentReport(agents: [
            AgentActivity(pid: 1, name: "agy", cpuFraction: 1, isBusy: true),
            AgentActivity(pid: 2, name: "codex", cpuFraction: 0, isBusy: false),
            AgentActivity(pid: 3, name: "agy", cpuFraction: 0, isBusy: false),
        ], hasBaseline: true)
        let activity = Activity.Summary(signals: [2: .conversation, 3: .conversation], signalNames: [2: "agy"])
        let groups = WorkingAgent.groups(in: Detection(report: report, activity: activity))
        #expect(groups == [WorkingAgent(id: "agy", count: 2, signal: .conversation)])
    }

    @Test func deadlineDisambiguatesMidnight() throws {
        let today = Calendar.current.startOfDay(for: Date())
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: today))
        #expect(Status.deadline(tomorrow + 60, now: tomorrow - 60).contains("tomorrow"))
        #expect(!Status.deadline(tomorrow + 60, now: tomorrow).contains("tomorrow"))
    }

    @Test func timerSurvivesClockChangesAndElapsedSleep() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let start = ContinuousClock.now
        let timer = try #require(WakeTimer(until: now + 60, duration: 60, now: now, instant: start))
        let later = start.advanced(by: .seconds(30))
        #expect(timer.deadline(current: now + 60, now: now - 500, instant: later) == now - 470)
        #expect(timer.deadline(current: now + 60, now: now + 500, instant: later) == now + 530)
        #expect(timer.remaining(at: start.advanced(by: .seconds(61))) == 0)
    }

    @Test func persistedTimerCannotExceedOriginalDuration() throws {
        let start = ContinuousClock.now
        let now = Date()
        let timer = try #require(WakeTimer(until: now + 7200, duration: 3600, now: now, instant: start))
        #expect(timer.remaining(at: start) == 3600)
        #expect(WakeTimer(until: nil, duration: nil) == nil)
    }

    @Test func missingTimerDeadlineCannotBecomeAnIndefiniteOverride() async {
        let system = FakePower()
        let defaults = MemoryDefaults()
        defaults.set("on", forKey: "mode")
        defaults.set(3600.0 as Any, forKey: "onDuration")
        defaults.set(true, forKey: "ownsSetting")
        system.disabled = true
        let controller = Controller(defaults: defaults, power: system.client())
        controller.start(automatic: false)
        await controller.waitForUpdates()
        #expect(controller.mode == .off && !controller.modePending)
        #expect(system.writes == [false])
        #expect(!defaults.bool(forKey: "ownsSetting"))
    }

    @Test func freshRuleIsPickedUpWithoutRelaunch() async {
        let system = FakePower()
        system.ruleInstalled = false
        await system.run { controller, _ in
            #expect(!controller.passwordlessReady)
            system.ruleInstalled = true
            controller.setMode(.on)
            #expect(controller.modePending)
            await controller.waitForUpdates()
            #expect(!controller.modePending && controller.passwordlessReady)
            #expect(system.writes == [true])
        }
    }

    @Test func deniedRuleIsNotRetriedOnEveryScan() async {
        let system = FakePower()
        system.denyWrites = true
        system.closed = true
        await system.run { controller, _ in
            controller.setMode(.on)
            await controller.waitForUpdates()
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(!controller.passwordlessReady && !controller.modePending)
            #expect(system.writes == [true] && system.locks == 0)
            #expect(system.messages.count == 1)
            system.ruleInstalled = false
            controller.requestTick()
            await controller.waitForUpdates()
            system.ruleInstalled = true
            system.denyWrites = false
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(controller.passwordlessReady && system.locks == 1)
            #expect(system.writes == [true, true])
        }
    }

    @Test func safetyPauseCannotResumeOnIdleGrace() async {
        let system = FakePower()
        system.signals = [22: .codexTurn]
        await system.run { controller, _ in
            controller.setMode(.auto)
            await controller.waitForUpdates()
            system.battery = .init(percent: 12, onBattery: true)
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(controller.decision.reason == .lowBattery(percent: 12))
            system.battery = nil
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(controller.decision.reason == .lowBattery(percent: 12))
            system.signals = [:]
            system.battery = .init(percent: 12, onBattery: false)
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(controller.decision.reason == .agentsIdle)
            #expect(system.writes == [true, false])
        }
    }

    @Test func idleGraceCannotRestartSleepOverrideRemovedElsewhere() async {
        let system = FakePower()
        system.signals = [22: .codexTurn]
        await system.run { controller, _ in
            controller.setMode(.auto)
            await controller.waitForUpdates()
            system.signals = [:]
            system.disabled = false
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(controller.decision.reason == .agentsIdle)
            #expect(system.writes == [true])
        }
    }

    @Test func offThenImmediateQuitStillRestores() async {
        let system = FakePower()
        await system.run { controller, _ in
            controller.restoreOnQuit = false
            controller.setMode(.on)
            await controller.waitForUpdates()
            controller.setMode(.off)
            let quit = await controller.prepareForQuit()
            #expect(quit && !system.disabled)
            #expect(system.writes == [true, false])
        }
    }

    @Test func obsoleteWriteFailureDoesNotNotify() async {
        let system = FakePower()
        system.ignoreWrites = true
        await system.run { controller, _ in
            system.onWrite = { [weak controller] in controller?.setMode(.off) }
            controller.setMode(.on)
            await controller.waitForUpdates()
            #expect(controller.mode == .off && controller.powerError == nil)
            #expect(!controller.modePending && system.messages.isEmpty)
        }
    }

    @Test(arguments: [true, false])
    func endingGraceRechecksWorkAndKeepsAuto(resumed: Bool) async {
        let system = FakePower()
        system.signals = [22: .codexTurn]
        await system.run { controller, _ in
            controller.setMode(.auto)
            await controller.waitForUpdates()
            system.signals = [:]
            system.sampleAge = 0
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(controller.decision.keepAwake)
            system.closed = true
            if resumed { system.signals = [22: .codexTurn] }
            controller.endGrace()
            await controller.waitForUpdates()
            #expect(controller.mode == .auto && !controller.modePending)
            #expect(controller.decision.keepAwake == resumed)
            #expect(system.scans == 3)
            #expect(system.writes == (resumed ? [true] : [true, false]))
            #expect(system.slept == (resumed ? 0 : 1))
        }
    }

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
        system.closed = true
        await system.run { controller, defaults in
            controller.setMode(.on)
            await controller.waitForUpdates()
            #expect(controller.externallyDisabled)
            #expect(system.locks == 0)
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
            system.onScan = { [weak controller] in
                #expect(controller?.modePending == true)
                controller?.setMode(.off)
            }
            controller.setMode(.auto)
            await controller.waitForUpdates()
            #expect(system.writes.isEmpty)
            #expect(controller.mode == .off && controller.detection.activity.activeCount == 0)
            #expect(!controller.modePending)
        }
    }

    @Test(arguments: [true, false])
    func shorteningGraceRechecksARecentIdleScan(resumed: Bool) async {
        let system = FakePower()
        system.signals = [22: .codexTurn]
        await system.run { controller, _ in
            controller.setMode(.auto)
            await controller.waitForUpdates()
            system.signals = [:]
            system.sampleAge = 0
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(controller.status.style == .grace)
            controller.requestTick()
            await controller.waitForUpdates()
            #expect(system.scans == 2)
            system.closed = true
            if resumed { system.signals = [22: .codexTurn] }
            controller.idleGraceMinutes = 0
            await controller.waitForUpdates()
            #expect(system.scans == 3)
            #expect(system.writes == (resumed ? [true] : [true, false]))
            #expect(system.slept == (resumed ? 0 : 1))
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
