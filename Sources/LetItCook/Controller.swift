import AppKit
import Foundation
import LetItCookCore
import Observation
import ServiceManagement

@MainActor
@Observable
final class Controller {
    static let tickInterval: TimeInterval = 4
    private enum Keys {
        static let mode = "mode", onUntil = "onUntil", onDuration = "onDuration", agentNames = "agentNames"
        static let idleGrace = "idleGraceMinutes", batteryGuard = "batteryGuard", batteryThreshold = "batteryThreshold"
        static let restoreOnQuit = "restoreOnQuit", ownsSetting = "ownsSetting", lockOnLidClose = "lockOnLidClose"
    }

    private let defaults: UserDefaults
    private let power: PowerClient
    private let scan: AgentMonitor.Scan
    @ObservationIgnored private var automatic = false
    private(set) var mode: Mode = .off { didSet { defaults.set(mode.rawValue, forKey: Keys.mode) } }
    private(set) var onUntil: Date? { didSet { defaults.set(onUntil, forKey: Keys.onUntil) } }
    private(set) var onDuration: TimeInterval? { didSet { defaults.set(onDuration, forKey: Keys.onDuration) } }
    private var ownsSetting = false { didSet { defaults.set(ownsSetting, forKey: Keys.ownsSetting) } }
    private(set) var agentNamesText = AgentMatcher.defaultNames.joined(separator: ", ") {
        didSet { defaults.set(agentNamesText, forKey: Keys.agentNames) }
    }
    var idleGraceMinutes = 2 { didSet { defaults.set(idleGraceMinutes, forKey: Keys.idleGrace); requestTick() } }
    var batteryGuard = true { didSet { defaults.set(batteryGuard, forKey: Keys.batteryGuard); requestTick() } }
    var batteryThreshold = 20 { didSet { defaults.set(batteryThreshold, forKey: Keys.batteryThreshold); requestTick() } }
    var restoreOnQuit = true { didSet { defaults.set(restoreOnQuit, forKey: Keys.restoreOnQuit) } }
    var lockOnLidClose = true { didSet { defaults.set(lockOnLidClose, forKey: Keys.lockOnLidClose); checkLid() } }
    var agentNamesDraft = ""
    var editingAgents = false { didSet { if !editingAgents { commitAgentNames() } } }

    // Requested mode, policy and verified system state are distinct. A failed switch must
    // never produce a reassuring status icon or a success notification.
    private(set) var sleepDisabled: Bool?
    private(set) var decision = Decision(keepAwake: false, reason: .off)
    private(set) var detection = Detection()
    private(set) var battery: BatteryState?
    private(set) var passwordlessReady = false
    private(set) var loginItemStatus: SMAppService.Status = .notRegistered
    private(set) var working = false
    private(set) var externallyDisabled = false
    private(set) var restoreFailed = false
    private(set) var powerError: String?
    private(set) var settingsError: String?
    private(set) var claudeHooksInstalled = false
    private(set) var externalDisplayConnected = false
    let screenLockAvailable = ScreenLock.isAvailable

    @ObservationIgnored private var started = false
    @ObservationIgnored private var quitting = false
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var pendingTick = false
    @ObservationIgnored private var pendingInteractive = false
    @ObservationIgnored private var monitor = AgentMonitor()
    @ObservationIgnored private var session = AutoSession()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var appNapActivity: NSObjectProtocol?
    @ObservationIgnored private var lidLock = LidLock()
    @ObservationIgnored private var lidMonitor: LidMonitor?
    @ObservationIgnored private var notifiedFailure = false
    @ObservationIgnored private var pendingRestore: Reason?

    static func namesText(in defaults: UserDefaults) -> String {
        defaults.string(forKey: Keys.agentNames) ?? AgentMatcher.defaultNames.joined(separator: ", ")
    }

    init(defaults: UserDefaults = .standard, power: PowerClient = .live,
         scan: @escaping AgentMonitor.Scan = AgentMonitor.sample) {
        self.scan = scan
        self.power = power
        self.defaults = defaults
        if let raw = defaults.string(forKey: Keys.mode), let m = Mode(rawValue: raw) { mode = m }
        onUntil = defaults.object(forKey: Keys.onUntil) as? Date
        onDuration = defaults.object(forKey: Keys.onDuration) as? TimeInterval
        agentNamesText = Self.namesText(in: defaults)
        agentNamesDraft = agentNamesText
        if defaults.object(forKey: Keys.idleGrace) != nil { idleGraceMinutes = min(120, max(0, defaults.integer(forKey: Keys.idleGrace))) }
        if defaults.object(forKey: Keys.batteryGuard) != nil { batteryGuard = defaults.bool(forKey: Keys.batteryGuard) }
        if defaults.object(forKey: Keys.batteryThreshold) != nil {
            batteryThreshold = min(80, max(5, defaults.integer(forKey: Keys.batteryThreshold)))
        }
        if defaults.object(forKey: Keys.restoreOnQuit) != nil { restoreOnQuit = defaults.bool(forKey: Keys.restoreOnQuit) }
        if defaults.object(forKey: Keys.lockOnLidClose) != nil { lockOnLidClose = defaults.bool(forKey: Keys.lockOnLidClose) }
        ownsSetting = defaults.bool(forKey: Keys.ownsSetting)
    }

    func start(automatic: Bool = true) {
        guard !started else { return }
        started = true
        passwordlessReady = power.ruleInstalled()
        self.automatic = automatic
        requestTick()
        guard automatic else { return }
        Notifier.shared.setUp()
        lidMonitor = LidMonitor { [weak self] in self?.checkLid() }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.checkLid() }
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.resetDetection()
                self?.requestTick()
            }
        }
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.requestTick() }
        }
    }

    /// Keep a timer running only while there is something to manage, including a failed restore.
    private func scheduleNext() {
        timer?.invalidate()
        timer = nil
        guard automatic, started, !quitting else { return }
        guard mode != .off || ownsSetting || restoreFailed || sleepDisabled == nil else {
            if let appNapActivity { ProcessInfo.processInfo.endActivity(appNapActivity) }
            appNapActivity = nil
            return
        }
        if appNapActivity == nil {
            appNapActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep], reason: "Monitoring lid sleep and power"
            )
        }
        var delay = mode == .auto ? Self.tickInterval : 8
        if mode == .on, let until = onUntil { delay = min(delay, max(0.1, until.timeIntervalSinceNow)) }
        if case .agentsGrace(let until) = decision.reason { delay = min(delay, max(0.1, until.timeIntervalSinceNow)) }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.requestTick() }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refreshSettings() {
        guard started else { return }
        loginItemStatus = LoginItem.status
        claudeHooksInstalled = ClaudeIntegration.isInstalled()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LoginItem.set(enabled)
            settingsError = nil
        } catch { settingsError = "Couldn’t change Launch at Login. \(error.localizedDescription)" }
        loginItemStatus = LoginItem.status
        if loginItemStatus == .requiresApproval { LoginItem.openSettings() }
    }

    func setClaudeHooks(_ enabled: Bool) {
        do {
            if enabled { try ClaudeIntegration.install() } else { try ClaudeIntegration.uninstall() }
            settingsError = nil
            resetDetection()
        } catch { settingsError = error.localizedDescription }
        claudeHooksInstalled = ClaudeIntegration.isInstalled()
        requestTick()
    }

    func commitAgentNames() {
        let names = AgentMatcher.parseList(agentNamesDraft)
        var seen: Set<String> = []
        agentNamesDraft = names.filter { seen.insert($0).inserted }.joined(separator: ", ")
        guard agentNamesDraft != agentNamesText else { return }
        agentNamesText = agentNamesDraft
        resetDetection()
        requestTick()
    }

    private func resetDetection() {
        revision += 1
        monitor = AgentMonitor()
        session = AutoSession()
        detection = Detection()
    }

    func checkLid() {
        guard started else { return }
        externalDisplayConnected = power.externalDisplay()
        if lidLock.update(enabled: lockOnLidClose, lidClosed: power.lidClosed(),
                          keepingAwake: ownsSetting || (mode != .off && decision.keepAwake),
                          externalDisplayActive: externalDisplayConnected, screenLocked: power.locked(), now: Date()) {
            power.lock()
        }
    }

    // MARK: User actions

    func setMode(_ newMode: Mode, for duration: TimeInterval? = nil) {
        guard !working, !quitting else { return }
        if newMode != .off && !passwordlessReady {
            installPasswordlessRule(then: newMode, duration: duration)
        } else {
            commitMode(newMode, duration: duration)
            requestTick(interactive: true)
        }
    }

    private func commitMode(_ newMode: Mode, duration: TimeInterval? = nil) {
        pendingRestore = nil
        if mode != newMode { resetDetection() } else { revision += 1 }
        mode = newMode
        onDuration = newMode == .on ? duration : nil
        onUntil = onDuration.map { Date().addingTimeInterval($0) }
    }

    /// Serialize setup, removal and explicit recovery with the loop. Never run two pmset
    /// writes at once, even when a password dialog is up or the user quits mid-transition.
    private func perform(_ action: @escaping @MainActor () async -> Void) {
        guard !working, !quitting else { return }
        working = true
        revision += 1
        settingsError = nil
        operation = Task {
            await loop?.value
            if !quitting { await action() }
            operation = nil
            working = false
            requestTick(interactive: true)
        }
    }

    func restoreSleepNow() {
        perform { [self] in
            commitMode(.off)
            _ = await switchSleep(disable: false, interactive: true)
        }
    }

    func installPasswordlessRule(then requestedMode: Mode? = nil, duration: TimeInterval? = nil) {
        perform { [self] in
            let result = await power.install()
            passwordlessReady = result.ok && power.ruleInstalled()
            if passwordlessReady {
                if let requestedMode, !quitting { commitMode(requestedMode, duration: duration) }
            } else if !PowerControl.isUserCancel(result) {
                settingsError = "Setup failed. \(result.output)"
            }
        }
    }

    func removePasswordlessRule() {
        perform { [self] in
            let result = await power.uninstall(ownsSetting)
            passwordlessReady = power.ruleInstalled()
            if !passwordlessReady {
                commitMode(.off)
                sleepDisabled = await power.read()
                if sleepDisabled == false { ownsSetting = false }
                restoreFailed = ownsSetting
            }
            if (!result.ok || passwordlessReady) && !PowerControl.isUserCancel(result) {
                settingsError = "Couldn’t remove automatic sleep control. \(result.output)"
            }
        }
    }

    func prepareForQuit() async -> Bool {
        quitting = true
        timer?.invalidate()
        await waitForUpdates()
        guard restoreOnQuit else { return true }
        if ownsSetting {
            sleepDisabled = await power.read()
            if sleepDisabled == false { ownsSetting = false }
        }
        if !ownsSetting {
            if sleepDisabled == false { await finishRestore() }
            return true
        }
        if await switchSleep(disable: false, interactive: true) {
            if pendingRestore == nil { pendingRestore = .off }
            await finishRestore()
            return true
        }

        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Your Mac may stay awake with the lid closed"
        alert.informativeText = "Let It Cook couldn’t confirm normal sleep. If you quit, lid locking will stop. You can restore sleep in Terminal with\n\nsudo pmset -a disablesleep 0"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        if alert.runModal() == .alertSecondButtonReturn { return true }
        quitting = false
        requestTick()
        return false
    }

    // MARK: Monitoring and reconciliation

    func requestTick(interactive: Bool = false) {
        guard started, !quitting else { return }
        pendingTick = true
        pendingInteractive = pendingInteractive || interactive
        guard loop == nil, !working else { return }
        loop = Task {
            while pendingTick && !working && !quitting {
                let interactive = pendingInteractive
                pendingTick = false
                pendingInteractive = false
                await tick(interactive: interactive)
            }
            loop = nil
            scheduleNext()
        }
    }

    func waitForUpdates() async {
        await operation?.value
        await loop?.value
    }

    private func tick(interactive: Bool) async {
        let version = revision
        if mode == .auto, detection.time.map({ abs($0.timeIntervalSinceNow) >= 2 }) ?? true {
            let names = AgentMatcher.parseList(agentNamesText)
            let (next, result) = await scan(monitor, names)
            guard version == revision, !quitting else { return }
            monitor = next
            detection = result
            session.record(result.activity, at: result.time ?? Date(), grace: TimeInterval(idleGraceMinutes * 60))
        }

        let verified = await power.read()
        guard version == revision, !quitting else { return }
        sleepDisabled = verified
        if verified == false && ownsSetting { ownsSetting = false }
        if passwordlessReady && !power.ruleInstalled() { passwordlessReady = false }
        let now = Date()
        battery = power.battery()
        decision = Policy.evaluate(PolicyInput(
            mode: mode, onUntil: onUntil, now: now,
            activeAgentCount: detection.activity.activeCount, lastAgentActivity: session.lastActivity,
            idleGrace: TimeInterval(idleGraceMinutes * 60), battery: battery,
            batteryGuardEnabled: batteryGuard, batteryThreshold: batteryThreshold,
            thermalCritical: power.critical()
        ))
        if decision.timerExpired { commitMode(.off) }
        checkLid()
        if decision.keepAwake { pendingRestore = nil }
        let action = Reconcile.action(keepAwake: decision.keepAwake, actual: verified, ownsSetting: ownsSetting)
        externallyDisabled = action == .leaveExternal
        switch action {
        case .unavailable:
            powerError = "Couldn’t read the sleep setting. Retrying automatically."
            if decision.keepAwake { reportFailure() }
        case .none, .leaveExternal:
            powerError = nil
            restoreFailed = false
            notifiedFailure = false
            if verified == false { await finishRestore() }
        case .disableSleep:
            guard passwordlessReady else {
                powerError = "Run setup to allow automatic sleep changes."
                reportFailure()
                return
            }
            if !(await switchSleep(disable: true, interactive: false)) { reportFailure() }
        case .restoreSleep:
            if pendingRestore == nil && !interactive { pendingRestore = decision.reason }
            let restoreRevision = revision
            guard await switchSleep(disable: false, interactive: false) else {
                reportFailure()
                return
            }
            guard !quitting, restoreRevision == revision else { return }
            await finishRestore()
        }
    }

    /// The write may have succeeded several ticks before a read-back became available.
    /// Consume the pending reason exactly once, and re-check the lid at confirmation time.
    private func finishRestore() async {
        guard let reason = pendingRestore else { return }
        pendingRestore = nil
        if let note = Reconcile.restoredNotification(for: reason) {
            power.notify(note.title, note.body)
        }
        if Reconcile.shouldSleepNow(lidClosed: power.lidClosed(), externalDisplayActive: power.externalDisplay()) {
            let result = await power.sleepNow()
            if !result.ok {
                power.notify("Sleep request failed", "Normal sleep is enabled, but your Mac may still be awake.")
            }
        }
    }

    private func reportFailure() {
        guard !notifiedFailure else { return }
        notifiedFailure = true
        power.notify(restoreFailed ? "Couldn’t restore sleep" : "Couldn’t keep your Mac awake",
                     powerError ?? "Open Let It Cook to check your settings.")
    }

    @discardableResult
    private func switchSleep(disable: Bool, interactive: Bool) async -> Bool {
        var result = await power.write(disable)
        if PowerControl.isPasswordRequired(result) || !power.ruleInstalled() { passwordlessReady = false }
        if !result.ok && interactive { result = await power.writeWithPrompt(disable) }
        // Remember a successful write even if the following verification fails or the app quits.
        if disable && result.ok { ownsSetting = true }
        sleepDisabled = await power.read()
        if sleepDisabled == false { ownsSetting = false }
        checkLid()
        let confirmed = sleepDisabled == disable
        restoreFailed = !disable && !confirmed
        if confirmed {
            powerError = nil
            externallyDisabled = false
            notifiedFailure = false
        } else if !passwordlessReady {
            powerError = "Run setup to allow automatic sleep changes."
        } else if sleepDisabled == nil {
            powerError = "Couldn’t verify the sleep setting. Retrying automatically."
        } else {
            powerError = disable ? "Couldn’t keep your Mac awake." : "Couldn’t restore sleep. Try Restore Sleep."
        }
        return confirmed
    }
}
