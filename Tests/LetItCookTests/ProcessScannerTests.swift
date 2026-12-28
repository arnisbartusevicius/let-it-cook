import Foundation
import LetItCookCore
import Testing
@testable import LetItCook

@Suite struct ProcessScannerTests {
    private func withShell(_ script: String, run: (Int32, FileHandle, FileHandle) throws -> Void) throws {
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        try run(process.processIdentifier, input.fileHandleForWriting, output.fileHandleForReading)
    }

    @Test func aSameBinaryExecCanBecomeAnAgentWithoutChangingPID() throws {
        let scanner = ProcessScanner()
        let alias = "scanner-test-agent"
        let matcher = AgentMatcher(names: [alias])
        try withShell("printf A; read -t 15; exec -a \(alias) /bin/bash -c 'printf B; read -t 15'") { pid, input, output in
            try #require(try output.read(upToCount: 1) == Data("A".utf8))
            func sample(_ matcher: AgentMatcher) throws -> ProcSample {
                let found = scanner.snapshot(matcher: matcher).first { $0.pid == pid }
                return try #require(found)
            }
            let initial = try sample(matcher)
            #expect(!initial.executablePath.isEmpty)
            let skipped = try sample(matcher)
            #expect(skipped.startTime == initial.startTime)
            #expect(skipped.argv.isEmpty && skipped.executablePath.isEmpty)

            // Changing the watch list invalidates misses. A positive hit is never skipped.
            let shell = AgentMatcher(names: ["bash"])
            for _ in 0..<2 {
                let live = try sample(shell)
                #expect(shell.match(executablePath: live.executablePath, argv: live.argv) == "bash")
            }
            _ = try sample(matcher)
            #expect(try sample(matcher).argv.isEmpty)

            try input.write(contentsOf: Data("\n".utf8))
            try #require(try output.read(upToCount: 1) == Data("B".utf8))
            let changed = try sample(matcher)
            #expect(changed.startTime == initial.startTime)
            #expect(matcher.match(executablePath: changed.executablePath, argv: changed.argv) == alias)
        }
    }

    @Test func aSkippedParentDoesNotHideItsDescendants() throws {
        let scanner = ProcessScanner()
        let matcher = AgentMatcher(names: ["scanner-test-agent"])
        try withShell("/bin/bash -c 'printf A; read -t 15'; :") { pid, _, output in
            try #require(try output.read(upToCount: 1) == Data("A".utf8))
            _ = scanner.snapshot(matcher: matcher)
            let samples = scanner.snapshot(matcher: matcher)
            let parentSkipped = samples.first { $0.pid == pid }?.argv.isEmpty
            let child = samples.first { $0.ppid == pid }
            #expect(parentSkipped == true)
            #expect(child?.argv.isEmpty == false)
        }
    }
}
