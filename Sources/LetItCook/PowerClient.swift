import Foundation
import LetItCookCore

/// Tests substitute local state for system commands and hardware.
@MainActor
struct PowerClient {
    var ruleInstalled: () -> Bool
    var read: () async -> Bool?
    var write: (Bool) async -> CommandResult
    var writeWithPrompt: (Bool) async -> CommandResult
    var sleepNow: () async -> CommandResult
    var install: () async -> CommandResult
    var uninstall: (Bool) async -> CommandResult
    var battery: () -> BatteryState?
    var critical: () -> Bool
    var lidClosed: () -> Bool
    var externalDisplay: () -> Bool
    var locked: () -> Bool
    var lock: () -> Void
    var notify: (String, String) -> Void

    static let live = PowerClient(
        ruleInstalled: { PowerControl.ruleInstalled },
        read: PowerControl.readSleepDisabled, write: PowerControl.set, writeWithPrompt: PowerControl.setWithPrompt,
        sleepNow: PowerControl.sleepNow, install: PowerControl.installRule, uninstall: PowerControl.uninstallRule,
        battery: Battery.read, critical: { ProcessInfo.processInfo.thermalState == .critical },
        lidClosed: Hardware.lidClosed, externalDisplay: Hardware.externalDisplayActive,
        locked: Hardware.screenLocked, lock: { ScreenLock.lock() },
        notify: { Notifier.shared.post(title: $0, body: $1) }
    )
}
