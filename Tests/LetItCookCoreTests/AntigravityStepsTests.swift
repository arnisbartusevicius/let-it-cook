import Darwin
import Foundation
import SQLite3
import Testing
@testable import LetItCookCore

@Suite struct AntigravityStepsTests {
    private final class Session {
        let base: URL
        let file: URL
        private var connection: OpaquePointer?

        init(folder: String = "antigravity-cli") throws {
            // proc_pidfdinfo always reports /private/var, even if NSTemporaryDirectory returns /var.
            let temp = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
            defer { free(temp) }
            base = URL(fileURLWithPath: String(cString: temp)).appendingPathComponent(UUID().uuidString)
            let dir = base.appendingPathComponent(folder + "/conversations")
            file = dir.appendingPathComponent(UUID().uuidString + ".db")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try #require(sqlite3_open(file.path, &connection) == SQLITE_OK)
            try execute("PRAGMA journal_mode=WAL; CREATE TABLE steps(idx INTEGER PRIMARY KEY, status INTEGER)")
        }

        deinit {
            sqlite3_close(connection)
            try? FileManager.default.removeItem(at: base)
        }

        func execute(_ sql: String) throws {
            try #require(sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK)
        }

        func close() throws {
            try #require(sqlite3_close(connection) == SQLITE_OK)
            connection = nil
        }

        var files: [OpenFile] { OpenFile.writable(pid: getpid()).filter { $0.path.hasPrefix(file.path) } }

        func active(_ name: String = "agy", at now: Date = Date(), started: Date = .distantPast) -> Bool {
            var reader = AntigravitySteps(base: base)
            return reader.isWorking(files: files, name: name, started: started, now: now)
        }
    }

    @Test func onlyRunningOrGeneratingCanKeepAwake() throws {
        let session = try Session()
        #expect(!session.active())
        try session.execute("CREATE TABLE housekeeping(data TEXT); INSERT INTO housekeeping VALUES ('startup')")
        #expect(!session.active())
        for status in [8, 3, 2, 9, 11, 1, 4, 5, 6, 7, 12, 0, 42, 8, 3] {
            try session.execute("INSERT INTO steps(status) VALUES (\(status))")
            #expect(session.active() == [2, 8].contains(status))
        }
        try session.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        #expect(!session.active())
    }

    @Test(arguments: ["antigravity", "antigravity-ide"])
    func desktopAndCLIHaveDistinctWriters(_ folder: String) throws {
        let session = try Session(folder: folder)
        try session.execute("INSERT INTO steps VALUES (0, 2)")
        #expect(session.active("antigravity"))
        #expect(!session.active("agy"))
    }

    @Test func rejectsStaleAndPrelaunchRows() throws {
        let session = try Session()
        try session.execute("INSERT INTO steps VALUES (0, 8)")
        #expect(session.active())
        #expect(!session.active(at: Date() + AntigravitySteps.maxSilence + 1))
        #expect(!session.active(started: Date() + 1))
        #expect(!session.active(at: Date() - 60))
    }

    @Test func unrelatedWritesCannotReviveOrExtendAnAbandonedStep() throws {
        let session = try Session()
        try session.execute("INSERT INTO steps VALUES (0, 8)")
        var reader = AntigravitySteps(base: session.base)
        let now = Date()
        let initial = reader.isWorking(files: session.files, name: "agy", started: .distantPast, now: now)
        #expect(initial)
        let later = now + AntigravitySteps.maxSilence + 10
        func refreshed() -> [OpenFile] {
            session.files.map { file in
                OpenFile(id: file.id, path: file.path, size: file.size, modified: later)
            }
        }
        try session.execute("CREATE TABLE housekeeping(data TEXT); INSERT INTO housekeeping VALUES ('maintenance')")
        let afterMaintenance = reader.isWorking(files: refreshed(), name: "agy", started: .distantPast, now: later)
        #expect(!afterMaintenance)
        try session.execute("INSERT INTO steps VALUES (1, 8)")
        let nextStep = reader.isWorking(files: refreshed(), name: "agy", started: .distantPast, now: later)
        #expect(nextStep)
        try session.execute("UPDATE steps SET status = 9 WHERE idx = 1")
        let waiting = reader.isWorking(files: refreshed(), name: "agy", started: .distantPast, now: later)
        #expect(!waiting)
    }

    @Test func uncommittedChangesDoNotCount() throws {
        let session = try Session()
        try session.execute("BEGIN IMMEDIATE; INSERT INTO steps VALUES (0, 2)")
        #expect(!session.active())
        try session.execute("COMMIT")
        #expect(session.active())
        try session.execute("UPDATE steps SET status = 3")
        #expect(!session.active())
    }

    @Test func closedWriterCannotRecreateSidecars() throws {
        let session = try Session()
        try session.execute("INSERT INTO steps VALUES (0, 8)")
        var reader = AntigravitySteps(base: session.base)
        let snapshot = session.files
        try #require(snapshot.count == 3)
        try session.close()
        for suffix in ["-wal", "-shm"] {
            let path = session.file.path + suffix
            if FileManager.default.fileExists(atPath: path) { try FileManager.default.removeItem(atPath: path) }
        }
        let afterClose = reader.isWorking(files: snapshot, name: "agy", started: .distantPast, now: Date())
        #expect(!afterClose)
        #expect(!FileManager.default.fileExists(atPath: session.file.path + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: session.file.path + "-shm"))
    }

    @Test func malformedSchemaFailsClosed() throws {
        let session = try Session()
        try session.execute("DROP TABLE steps; CREATE TABLE steps(other TEXT); INSERT INTO steps VALUES ('8')")
        #expect(!session.active())
        try session.execute("DROP TABLE steps; CREATE VIEW steps AS SELECT 1 AS idx, 8 AS status")
        #expect(!session.active())
    }

    @Test func probePreservesLiveFiles() throws {
        let session = try Session()
        try session.close()
        // A separate writer mirrors the app. SQLite shares writable SHM
        // mappings between connections in a single process.
        let writer = Process()
        let pipe = Pipe()
        writer.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        writer.arguments = ["-batch", session.file.path]
        writer.standardInput = pipe
        writer.standardOutput = FileHandle.nullDevice
        try writer.run()
        defer {
            try? pipe.fileHandleForWriting.close()
            writer.waitUntilExit()
        }
        try pipe.fileHandleForWriting.write(contentsOf: Data("INSERT INTO steps VALUES (0, 8);\n".utf8))
        let deadline = Date() + 3
        var detector = AntigravitySteps(base: session.base)
        let report = AgentReport(agents: [AgentActivity(pid: writer.processIdentifier, name: "agy",
            cpuFraction: nil, isBusy: false)], hasBaseline: false)
        let paths = [session.file.path, session.file.path + "-wal", session.file.path + "-shm"]
        while Date() < deadline, writer.isRunning,
              !OpenFile.writable(pid: writer.processIdentifier).contains(where: { $0.path == paths[1] && $0.size > 32 }) {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let before = try paths.map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
        let detected = detector.workingPIDs(in: report, now: Date())
        #expect(detected == [writer.processIdentifier])
        let after = try paths.map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
        #expect(before.elementsEqual(after))
    }
}
