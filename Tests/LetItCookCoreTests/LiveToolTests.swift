import Darwin
import Foundation
import Testing
@testable import LetItCookCore

@Suite(.serialized) struct LiveToolTests {
    // Reproduce the dedicated session and captured output of a silent tool.
    // The test runner owns the child, so no Codex installation is required.
    private func withCommand(session: Bool = true, service: Bool = false,
                             _ run: (Date, pid_t, Pipe) throws -> Void) throws {
        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        try #require(posix_spawnattr_init(&attributes) == 0)
        defer { posix_spawnattr_destroy(&attributes) }
        try #require(posix_spawn_file_actions_init(&actions) == 0)
        defer { posix_spawn_file_actions_destroy(&actions) }
        let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | (session ? POSIX_SPAWN_SETSID : POSIX_SPAWN_SETPGROUP)
        try #require(posix_spawnattr_setflags(&attributes, Int16(flags)) == 0)
        let output = Pipe(), input = Pipe()
        let writeFD = output.fileHandleForWriting.fileDescriptor
        try #require(posix_spawn_file_actions_adddup2(&actions, writeFD, STDOUT_FILENO) == 0)
        try #require(posix_spawn_file_actions_adddup2(&actions, writeFD, STDERR_FILENO) == 0)
        if service {
            let readFD = input.fileHandleForReading.fileDescriptor
            try #require(posix_spawn_file_actions_adddup2(&actions, readFD, STDIN_FILENO) == 0)
        } else {
            try #require(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0)
        }
        var argv = [strdup("/bin/sleep"), strdup("15"), nil]
        defer { argv.forEach { free($0) } }
        var env: [UnsafeMutablePointer<CChar>?] = [nil]
        var pid: pid_t = 0
        let dispatched = Date()
        let status = posix_spawn(&pid, "/bin/sleep", &actions, &attributes, &argv, &env)
        try #require(status == 0 && pid > 1)
        defer {
            // A stopped fixture can also inherit blocked signals from swift test.
            kill(pid, SIGKILL)
            while waitpid(pid, nil, 0) < 0 && errno == EINTR {}
        }
        try output.fileHandleForWriting.close()
        try withExtendedLifetime(input) { try run(dispatched, pid, output) }
    }

    @Test func requiresMatchingLaunchAndLiveOutputReader() throws {
        try withCommand { dispatched, _, output in
            #expect(LiveTool.isRunning(parent: getpid(), dispatched: dispatched))
            #expect(!LiveTool.isRunning(parent: getpid(), dispatched: dispatched - 60))
            #expect(!LiveTool.isRunning(parent: getpid(), dispatched: dispatched + 60))
            try output.fileHandleForReading.close()
            #expect(!LiveTool.isRunning(parent: getpid(), dispatched: dispatched))
        }
    }

    @Test func aSuspendedCommandDoesNotCount() throws {
        try withCommand { dispatched, pid, _ in
            try #require(kill(pid, SIGSTOP) == 0)
            var status: Int32 = 0
            try #require(waitpid(pid, &status, WUNTRACED) == pid)
            #expect(!LiveTool.isRunning(parent: getpid(), dispatched: dispatched))
        }
    }

    @Test func rejectsUnrelatedChildrenAndStdioServices() throws {
        try withCommand(session: false) { dispatched, _, _ in
            #expect(!LiveTool.isRunning(parent: getpid(), dispatched: dispatched))
        }
        try withCommand(service: true) { dispatched, _, _ in
            #expect(!LiveTool.isRunning(parent: getpid(), dispatched: dispatched))
        }
        #expect(!LiveTool.isRunning(parent: 1, dispatched: Date()))
    }
}
