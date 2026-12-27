import Foundation
import Testing
@testable import LetItCookCore

@Suite struct PmsetTests {
    static let sample = """
    System-wide power settings:
     SleepDisabled\t\t1
    Currently in use:
     standby              1
     Sleep On Power Button 1
     sleep                1 (sleep prevented by powerd, sharingd)
    """

    @Test func parsesEnabled() {
        #expect(Pmset.parseSleepDisabled(Self.sample) == true)
    }

    @Test func parsesDisabled() {
        #expect(Pmset.parseSleepDisabled(Self.sample.replacingOccurrences(of: "\t\t1", with: "\t\t0")) == false)
    }

    @Test func missingLine() {
        #expect(Pmset.parseSleepDisabled("Currently in use:\n sleep 1\n") == nil)
    }

    @Test func garbageValue() {
        #expect(Pmset.parseSleepDisabled(" SleepDisabled\t\tmaybe\n") == nil)
    }

    @Test(arguments: ["SleepDisabled 0 extra", "SleepDisabled 0\nSleepDisabled 1", "SleepDisabled\nSleepDisabled 0"])
    func ambiguousReadingIsNotConfirmation(output: String) {
        #expect(Pmset.parseSleepDisabled(output) == nil)
    }

    @Test func arguments() {
        #expect(Pmset.arguments(disableSleep: true) == ["-a", "disablesleep", "1"])
        #expect(Pmset.arguments(disableSleep: false) == ["-a", "disablesleep", "0"])
    }
}

@Suite struct SudoersTests {
    @Test func ruleIsScopedToOneUIDAndThreeCommands() {
        #expect(Sudoers.ruleLine(forUID: 501) ==
            "#501 ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset sleepnow")
    }

    @Test func fileContentPassesVisudo() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("let-it-cook-sudoers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try Sudoers.fileContent(forUID: getuid()).write(to: file, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/visudo")
        p.arguments = ["-cf", file.path]
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }

    private final class Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let install = Sudoers.installScript(forUID: 501)
        let remove = Sudoers.uninstallScript(forUID: 501, restore: false)
        let restore = Sudoers.uninstallScript(forUID: 501, restore: true)
        var rule: URL { directory.appendingPathComponent("rule") }

        init() throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        deinit { try? FileManager.default.removeItem(at: directory) }

        /// Exercise both shell scripts as the current user. Confine writes to a temporary
        /// directory, remove chown, and replace every power command with a recording stub.
        func run(_ script: String, settings: String = "", write: Int = 0, read: Int = 0) throws -> Bool {
            let expected = Sudoers.fileContent(forUID: 501)
            try #require(script.contains("content=" + shellQuote(expected)))
            let fixture = script
                .replacingOccurrences(of: shellQuote(expected), with: #""$EXPECTED""#)
                .replacingOccurrences(of: shellQuote(Sudoers.filePath(forUID: 501)), with: shellQuote(rule.path))
                .replacingOccurrences(of: "'0:0:440'", with: "'\(getuid()):\(getgid()):440'")
                .replacingOccurrences(of: "/usr/sbin/chown root:wheel", with: ":")
                .replacingOccurrences(of: Pmset.path, with: "mock_pmset")
            try #require(!fixture.contains("/etc/") && !fixture.contains("chown") && !fixture.contains(Pmset.path))
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.currentDirectoryURL = directory
            p.environment = ["EXPECTED": expected, "SETTINGS": settings]
            p.arguments = ["-c", """
                mock_pmset() {
                    echo "$*" >> calls
                    case "$*" in
                        '-a disablesleep 0') return \(write) ;;
                        '-g') echo "$SETTINGS"; return \(read) ;;
                        *) return 9 ;;
                    esac
                }
                \(fixture)
                """]
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        }
    }

    @Test func perAccountRuleIsValidatedAndIdempotent() throws {
        #expect(Sudoers.filePath(forUID: 501) == "/etc/sudoers.d/let-it-cook-501")
        #expect(Sudoers.filePath(forUID: 501) != Sudoers.filePath(forUID: 502))
        let f = try Fixture()
        #expect(f.install.contains(#"/usr/bin/mktemp "$rule.XXXXXXXX""#))
        #expect(f.install.contains(#"/usr/sbin/chown root:wheel "$tmp""#))
        #expect(f.install.contains(#"/usr/sbin/visudo -cf "$tmp""#))
        try #require(try f.run(f.install))
        try #require(try f.run(f.install))
        #expect(try String(contentsOf: f.rule, encoding: .utf8) == Sudoers.fileContent(forUID: 501))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.directory.path) == ["rule"])
        #expect(try f.run(f.remove))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.directory.path).isEmpty)
    }

    @Test func foreignRulesAndLinksAreUntouched() throws {
        let f = try Fixture()
        try #require(try f.run(f.install))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: f.rule.path)
        #expect(try !f.run(f.install))
        #expect(try !f.run(f.remove))
        let other = Sudoers.fileContent(forUID: 502)
        try other.write(to: f.rule, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o440], ofItemAtPath: f.rule.path)
        #expect(try !f.run(f.install))
        #expect(try !f.run(f.restore, settings: "SleepDisabled 0"))
        #expect(try String(contentsOf: f.rule, encoding: .utf8) == other)
        try FileManager.default.removeItem(at: f.rule)
        try FileManager.default.createSymbolicLink(atPath: f.rule.path, withDestinationPath: "missing")
        #expect(try !f.run(f.install))
        #expect(try !f.run(f.remove))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.rule.path) == "missing")
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.directory.path) == ["rule"])
    }

    @Test func failedOrUnverifiedRestoresRetainPermission() throws {
        let f = try Fixture()
        try #require(try f.run(f.install))
        let normal = "System-wide power settings:\n SleepDisabled\t\t0\nCurrently in use:"
        #expect(try !f.run(f.restore, settings: normal, write: 1))
        #expect(try !f.run(f.restore, settings: normal, read: 1))
        for output in ["", "SleepDisabled 1", "SleepDisabled 0 extra", "SleepDisabled 1\nSleepDisabled 0"] {
            #expect(try !f.run(f.restore, settings: output))
        }
        #expect(try String(contentsOf: f.rule, encoding: .utf8) == Sudoers.fileContent(forUID: 501))
        #expect(try f.run(f.restore, settings: normal))
        #expect(!FileManager.default.fileExists(atPath: f.rule.path))
    }

    @Test func shellQuoting() {
        #expect(shellQuote("abc") == "'abc'")
        #expect(shellQuote("it's") == "'it'\\''s'")
        #expect(shellQuote("") == "''")
    }

    @Test func appleScriptQuoting() {
        #expect(appleScriptString(#"say "hi" \n"#) == #""say \"hi\" \\n""#)
        let script = Sudoers.adminAppleScript("echo 'x'", prompt: "Why?")
        #expect(script == #"do shell script "echo 'x'" with prompt "Why?" with administrator privileges"#)
    }

    @Test func appleScriptCompiles() throws {
        // osacompile parses the generated AppleScript without running it.
        let script = Sudoers.adminAppleScript(Sudoers.installScript(forUID: 501), prompt: "It’s “quoted”")
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("let-it-cook-test-\(UUID().uuidString).scpt")
        defer { try? FileManager.default.removeItem(at: out) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
        p.arguments = ["-o", out.path, "-e", script]
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }
}

@Suite struct ProcArgsTests {
    static func buffer(argc: Int32, exec: String, padding: Int, args: [String], env: [String] = []) -> [UInt8] {
        var bytes = withUnsafeBytes(of: argc.littleEndian, Array.init)
        bytes += Array(exec.utf8) + [0]
        bytes += [UInt8](repeating: 0, count: padding)
        for a in args + env { bytes += Array(a.utf8) + [0] }
        return bytes
    }

    @Test func parsesTypicalLayout() {
        let b = Self.buffer(argc: 3, exec: "/usr/local/bin/node", padding: 5, args: ["node", "/opt/codex.js", "--x"], env: ["HOME=/x"])
        #expect(ProcArgs.parse(b) == .init(executablePath: "/usr/local/bin/node", argv: ["node", "/opt/codex.js", "--x"]))
    }

    @Test func ignoresEnvironment() {
        let b = Self.buffer(argc: 1, exec: "/bin/claude", padding: 0, args: ["claude"], env: ["A=1", "B=2"])
        #expect(ProcArgs.parse(b)?.argv == ["claude"])
    }

    @Test func capsArgumentCount() {
        let b = Self.buffer(argc: 10, exec: "/bin/x", padding: 2, args: (0..<10).map(String.init))
        #expect(ProcArgs.parse(b, maxArgs: 2)?.argv == ["0", "1"])
    }

    @Test func truncatedBuffers() {
        #expect(ProcArgs.parse([]) == nil)
        #expect(ProcArgs.parse([1, 0, 0]) == nil)
        #expect(ProcArgs.parse([1, 0, 0, 0]) == nil)
        let b = Self.buffer(argc: 3, exec: "/bin/x", padding: 0, args: ["x"])
        #expect(ProcArgs.parse(b)?.argv == ["x"])
    }

    @Test func negativeArgc() {
        #expect(ProcArgs.parse(Self.buffer(argc: -1, exec: "/bin/x", padding: 0, args: [])) == nil)
    }
}
