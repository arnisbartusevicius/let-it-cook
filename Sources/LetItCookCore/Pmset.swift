import Foundation

public enum Pmset {
    public static let path = "/usr/bin/pmset"

    /// Arguments that set the global sleep-disable flag. These must match the sudoers rule exactly.
    public static func arguments(disableSleep: Bool) -> [String] {
        ["-a", "disablesleep", disableSleep ? "1" : "0"]
    }

    /// Puts the Mac to sleep immediately. Used when sleep is restored while the lid is already closed,
    /// because macOS only sleeps on the lid-close event and idle sleep may be held off by other apps.
    public static let sleepNowArguments = ["sleepnow"]

    /// Reads `SleepDisabled` from `pmset -g` output. Returns nil when the line is missing or malformed.
    public static func parseSleepDisabled(_ output: String) -> Bool? {
        var result: Bool?
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.first == "SleepDisabled" else { continue }
            guard fields.count == 2, result == nil else { return nil }
            switch fields[1] {
            case "1": result = true
            case "0": result = false
            default: return nil
            }
        }
        return result
    }
}
