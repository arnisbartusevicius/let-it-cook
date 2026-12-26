import Foundation

public enum SleepAction: Equatable, Sendable {
    case none, disableSleep, restoreSleep, leaveExternal, unavailable
}

public enum Reconcile {
    public static func action(keepAwake: Bool, actual: Bool?, ownsSetting: Bool) -> SleepAction {
        // A read failure must never start an override or block recovery from our own.
        guard let actual else {
            return ownsSetting && !keepAwake ? .restoreSleep : .unavailable
        }
        if actual && !ownsSetting { return .leaveExternal }
        if actual == keepAwake { return .none }
        return keepAwake ? .disableSleep : .restoreSleep
    }

    // Restoring normal sleep does not repeat the lid-close event.
    public static func shouldSleepNow(lidClosed: Bool, externalDisplayActive: Bool) -> Bool {
        lidClosed && !externalDisplayActive
    }

    public static func restoredNotification(for reason: Reason) -> (title: String, body: String)? {
        switch reason {
        case .expired:
            return ("Let It Cook timer ended", "Your Mac sleeps normally again when the lid is closed.")
        case .lowBattery(let percent):
            return ("Let It Cook paused", "Battery at \(percent)%. Your Mac can sleep again until it’s plugged in.")
        case .thermal:
            return ("Let It Cook paused", "Your Mac is running very hot, so it’s allowed to sleep.")
        default:
            return nil
        }
    }
}
