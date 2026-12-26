import Foundation
import LetItCookCore

struct CommandResult: Sendable {
    let status: Int32
    let output: String
    var ok: Bool { status == 0 }
}

enum PowerControl {
    private static let sudo = "/usr/bin/sudo"
    private static let osascript = "/usr/bin/osascript"

    private static func run(_ path: String, _ arguments: [String]) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                do {
                    try process.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: CommandResult(status: process.terminationStatus, output: output))
                } catch {
                    continuation.resume(returning: CommandResult(status: -1, output: error.localizedDescription))
                }
            }
        }
    }

    static func readSleepDisabled() async -> Bool? {
        let result = await run(Pmset.path, ["-g"])
        return result.ok ? Pmset.parseSleepDisabled(result.output) : nil
    }

    static var ruleInstalled: Bool { Sudoers.isInstalled(forUID: getuid()) }

    static func set(disableSleep: Bool) async -> CommandResult {
        await run(sudo, ["-n", "-k", Pmset.path] + Pmset.arguments(disableSleep: disableSleep))
    }

    static func setWithPrompt(disableSleep: Bool) async -> CommandResult {
        let command = ([Pmset.path] + Pmset.arguments(disableSleep: disableSleep)).joined(separator: " ")
        let prompt = disableSleep
            ? "Let It Cook wants to keep your Mac awake when the lid is closed."
            : "Let It Cook wants to let your Mac sleep again when the lid is closed."
        return await run(osascript, ["-e", Sudoers.adminAppleScript(command, prompt: prompt)])
    }

    static func sleepNow() async -> CommandResult {
        await run(sudo, ["-n", "-k", Pmset.path] + Pmset.sleepNowArguments)
    }

    static func installRule() async -> CommandResult {
        let prompt = "Allow your account to disable sleep, restore sleep and put this Mac to sleep without another password prompt?"
        return await run(osascript, ["-e", Sudoers.adminAppleScript(Sudoers.installScript(forUID: getuid()), prompt: prompt)])
    }

    static func uninstallRule(restore: Bool) async -> CommandResult {
        await run(osascript, ["-e", Sudoers.adminAppleScript(
            Sudoers.uninstallScript(forUID: getuid(), restore: restore),
            prompt: restore ? "Let It Cook wants to restore normal sleep and remove its passwordless rule." : "Let It Cook wants to remove its passwordless rule."
        )])
    }

    static func isUserCancel(_ r: CommandResult) -> Bool {
        r.output.contains("-128")
    }

    static func isPasswordRequired(_ r: CommandResult) -> Bool {
        r.output.contains("password is required")
    }
}
