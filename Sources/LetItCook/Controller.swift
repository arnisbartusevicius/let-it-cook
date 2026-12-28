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

    // Requested mode, policy and verified system state are distinct. A failed switch must
    // never produce a reassuring status icon or a success notification.
    private(set) var sleepDisabled: Bool?
    private(set) var decision = Decision(keepAwake: false, reason: .off)
    private(set) var detection = Detection()
    // Display only. A new Auto session always needs fresh evidence to change sleep.
    private(set) var menuAgents: [WorkingAgent] = []
    @ObservationIgnored private var agentsUpdatedAt: ContinuousClock.Instant?
    private(set) var battery: BatteryState?
    private(set) var passwordlessReady = false
    private(set) var loginItemStatus: SMAppService.Status = .notRegistered
    private(set) var working = false
    private(set) var modePending = true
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
    @ObservationIgnored private var manualTimer: WakeTimer?
    @ObservationIgnored private var appNapActivity: NSObjectProtocol?
    @ObservationIgnored private var lidLock = LidLock()
    @ObservationIgnored private var lidMonitor: LidMonitor?
    @ObservationIgnored private var notifiedFailure = false
    @ObservationIgnored private var pendingRestore: Reason?
    @ObservationIgnored private var ruleRejected = false

    static func namesText(in defaults: UserDefaults) -> String {
        defaults.string(forKey: Keys.agentNames) ?? AgentMatcher.defaultNames.joined(separator: ", ")
    }

    init(defaults: UserDefaults = .standard, power: PowerClient = .live,
         scan: @escaping AgentMonitor.Scan = AgentMonitor.sample) {
        self.scan = scan
        self.power = power
        self.defaults = defaults
        if let raw = defaults.string(forKey: Keys.mode), let m = Mode(rawValue: raw) { mode = m }
        if mode == .on {
            onUntil = defaults.object(forKey: Keys.onUntil) as? Date
            onDuration = defaults.object(forKey: Keys.onDuration) as? TimeInterval
            manualTimer = WakeTimer(until: onUntil, duration: onDuration)
        }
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
        refreshRuleStatus()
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
        if let manualTimer { delay = min(delay, max(0.1, manualTimer.remaining())) }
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
        refreshRuleStatus()
        loginItemStatus = LoginItem.status
        claudeHooksInstalled = ClaudeIntegration.isInstalled()
        // Off stops polling. The settings window still needs the current Mac state.
        if loop == nil { requestTick() }
    }

    // File metadata can confirm removal but can't prove sudo will accept the rule.
    // Remember a denial until the rule goes away or setup verifies its contents.
    @discardableResult
    private func refreshRuleStatus() -> Bool {
        let installed = power.ruleInstalled()
        if !installed { ruleRejected = false }
        let ready = installed && !ruleRejected
        if passwordlessReady != ready { passwordlessReady = ready }
        return installed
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

    var watchesDefaultAgents: Bool {
        Set(AgentMatcher.parseList(agentNamesDraft)) == Set(AgentMatcher.defaultNames)
    }

    func commitAgentNames() {
        let names = AgentMatcher.parseList(agentNamesDraft)
        var seen: Set<String> = []
        agentNamesDraft = names.filter { seen.insert($0).inserted }.joined(separator: ", ")
        guard agentNamesDraft != agentNamesText else { return }
        let changed = seen != Set(AgentMatcher.parseList(agentNamesText))
        agentNamesText = agentNamesDraft
        guard changed else { return }
        resetDetection()
        requestTick()
    }

    private func resetDetection(keepingRecentAgents: Bool = false) {
        revision += 1
        if mode == .auto { modePending = true }
        let recent = agentsUpdatedAt.map { $0.duration(to: .now) <= .seconds(30) } ?? false
        if !keepingRecentAgents || !recent {
            menuAgents = []
            agentsUpdatedAt = nil
        }
        monitor = AgentMonitor()
        session = AutoSession()
        detection = Detection()
    }

    func checkLid() {
        guard started else { return }
        externalDisplayConnected = power.externalDisplay()
        if lidLock.update(enabled: lockOnLidClose, lidClosed: power.lidClosed(),
                          keepingAwake: ownsSetting,
                          externalDisplayActive: externalDisplayConnected, screenLocked: power.locked(), now: Date()) {
            power.lock()
        }
    }

    // MARK: User actions

    func endGrace() {
        guard mode == .auto, case .agentsGrace = decision.reason, ownsSetting, !working, !quitting else { return }
        // Recheck activity even if a scan just finished. Keep the process baseline.
        revision += 1
        modePending = true
        session = AutoSession()
        detection.time = nil
        requestTick()
    }

    func setMode(_ newMode: Mode, for duration: TimeInterval? = nil) {
        guard !working, !quitting else { return }
        refreshRuleStatus()
        if newMode != .off && !passwordlessReady {
            installPasswordlessRule(then: newMode, duration: duration)
        } else {
            commitMode(newMode, duration: duration)
            requestTick(interactive: true)
        }
    }

    private func commitMode(_ newMode: Mode, duration: TimeInterval? = nil) {
        pendingRestore = nil
        modePending = true
        if mode != newMode { resetDetection(keepingRecentAgents: true) } else { revision += 1 }
        mode = newMode
        onDuration = newMode == .on ? duration : nil
        let now = Date()
        onUntil = onDuration.map { now.addingTimeInterval($0) }
        manualTimer = WakeTimer(until: onUntil, duration: onDuration, now: now)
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
            if result.ok { ruleRejected = false }
            refreshRuleStatus()
            if result.ok && passwordlessReady {
                if let requestedMode, !quitting { commitMode(requestedMode, duration: duration) }
            } else if !PowerControl.isUserCancel(result) {
                settingsError = "Setup failed. \(result.output)"
            }
        }
    }

    func removePasswordlessRule() {
        perform { [self] in
            let result = await power.uninstall(ownsSetting)
            let installed = refreshRuleStatus()
            if !installed {
                commitMode(.off)
                sleepDisabled = await power.read()
                if sleepDisabled == false { ownsSetting = false }
                restoreFailed = ownsSetting
            }
            if (!result.ok || installed) && !PowerControl.isUserCancel(result) {
                settingsError = "Couldn’t remove automatic sleep control. \(result.output)"
            }
        }
    }

    func prepareForQuit() async -> Bool {
        quitting = true
        timer?.invalidate()
        await waitForUpdates()
        // Off, a timer expiry or a safety stop may have been requested just before
        // quit interrupted the update loop. Finish an existing restore either way.
        let expired = manualTimer.map { $0.remaining() <= 0 } ?? false
        guard restoreOnQuit || mode == .off || expired || pendingRestore != nil || restoreFailed else { return true }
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
        var pendingScan: (AgentMonitor, Detection)?
        // Opening the menu repeatedly mustn't reset CPU sampling during grace.
        // Bypass the cache when the countdown can expire within that window.
        let scanInterval: TimeInterval = 2
        let deadline = session.lastActivity?.addingTimeInterval(TimeInterval(idleGraceMinutes * 60))
        let confirmingIdle = ownsSetting && detection.activity.activeCount == 0 &&
            (deadline?.timeIntervalSinceNow ?? 0) <= scanInterval
        if mode == .auto, confirmingIdle || (detection.time.map({ abs($0.timeIntervalSinceNow) >= scanInterval }) ?? true) {
            let names = AgentMatcher.parseList(agentNamesText)
            pendingScan = await scan(monitor, names)
            guard version == revision, !quitting else { return }
        }

        let verified = await power.read()
        guard version == revision, !quitting else { return }
        // Publish activity with its matching sleep decision, even on a slow power read.
        if let (next, result) = pendingScan {
            monitor = next
            detection = result
            let agents = result.processCount > 0 ? WorkingAgent.groups(in: result) : []
            if menuAgents != agents { menuAgents = agents }
            agentsUpdatedAt = agents.isEmpty ? nil : .now
            session.record(result.activity, at: result.time ?? Date(), grace: TimeInterval(idleGraceMinutes * 60))
        }
        sleepDisabled = verified
        if verified == false && ownsSetting { ownsSetting = false }
        refreshRuleStatus()
        let now = Date()
        if let manualTimer {
            let end = manualTimer.deadline(current: onUntil, now: now)
            if end != onUntil { onUntil = end }
        }
        // A transient missing battery sample must not lift a low-battery pause.
        if let current = power.battery() { battery = current }
        decision = Policy.evaluate(PolicyInput(
            mode: mode, onUntil: onUntil, now: now,
            activeAgentCount: detection.activity.activeCount, lastAgentActivity: ownsSetting ? session.lastActivity : nil,
            idleGrace: TimeInterval(idleGraceMinutes * 60), battery: battery,
            batteryGuardEnabled: batteryGuard, batteryThreshold: batteryThreshold,
            thermalCritical: power.critical()
        ))
        // Grace extends an existing override. It can't start one after a pause,
        // an external restore, or a failed attempt to disable sleep.
        if mode == .auto && !decision.keepAwake { session = AutoSession() }
        if decision.timerExpired { commitMode(.off) }
        let appliedRevision = revision
        defer {
            if modePending && revision == appliedRevision { modePending = false }
        }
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
            let confirmed = await switchSleep(disable: true, interactive: false)
            if !confirmed && revision == appliedRevision && !quitting { reportFailure() }
        case .restoreSleep:
            if pendingRestore == nil && !interactive { pendingRestore = decision.reason }
            let confirmed = await switchSleep(disable: false, interactive: false)
            guard !quitting, appliedRevision == revision else { return }
            guard confirmed else {
                reportFailure()
                return
            }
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
        if PowerControl.isPasswordRequired(result) { ruleRejected = true }
        refreshRuleStatus()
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
            externallyDisabled = sleepDisabled == true && !ownsSetting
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

// Save a wall-clock deadline across launches. While running, measure elapsed time
// through sleep and clock changes without extending the requested duration.
struct WakeTimer {
    private let started: ContinuousClock.Instant
    private let initial: TimeInterval

    init?(until: Date?, duration: TimeInterval?, now: Date = .now, instant: ContinuousClock.Instant = .now) {
        guard until != nil || duration != nil else { return nil }
        let remaining = until?.timeIntervalSince(now) ?? 0
        let limit = duration ?? remaining
        initial = remaining.isFinite && limit.isFinite ? min(remaining, limit) : 0
        started = instant
    }

    func remaining(at instant: ContinuousClock.Instant = .now) -> TimeInterval {
        max(0, initial - started.duration(to: instant) / .seconds(1))
    }

    func deadline(current: Date?, now: Date, instant: ContinuousClock.Instant = .now) -> Date {
        let seconds = remaining(at: instant)
        // Avoid rewriting the persisted deadline on every poll for subsecond drift.
        if let current, current > now, seconds > 0, abs(current.timeIntervalSince(now) - seconds) < 0.5 {
            return current
        }
        return now.addingTimeInterval(seconds)
    }
}
