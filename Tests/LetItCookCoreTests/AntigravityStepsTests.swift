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

    @Test func growingStepKeepsWorkingWithoutNewRows() throws {
        let session = try Session()
        try session.execute("ALTER TABLE steps ADD COLUMN step_payload BLOB")
        try session.execute("INSERT INTO steps VALUES (0, 8, zeroblob(20))")
        var reader = AntigravitySteps(base: session.base)
        let start = Date()
        func scan(_ offset: Double) -> Bool {
            let now = start + offset
            let files = session.files.map { OpenFile(id: $0.id, path: $0.path, size: $0.size, modified: now) }
            return reader.isWorking(files: files, name: "agy", started: start - 1, now: now)
        }
        #expect(scan(0))
        // The payload exceeds the reader's SQLite length limit. Only its
        // byte count is needed, even for a very large tool result.
        try session.execute("UPDATE steps SET step_payload = zeroblob(2000000)")
        #expect(scan(500))
        #expect(scan(1000))
        try session.execute("UPDATE steps SET step_payload = zeroblob(5)")
        #expect(!scan(1200))
        try session.execute("UPDATE steps SET step_payload = zeroblob(2000000)")
        #expect(!scan(1204))
        try session.execute("UPDATE steps SET step_payload = zeroblob(2000001)")
        #expect(scan(1210))
        try session.execute("UPDATE steps SET status = 9, step_payload = zeroblob(2000002)")
        #expect(!scan(1214))
    }

    @Test func sustainedToolCanOnlyContinueALiveStep() throws {
        let session = try Session()
        try session.execute("INSERT INTO steps VALUES (0, 2)")
        let start = Date()
        let expiry = start + AntigravitySteps.maxSilence
        var reader = AntigravitySteps(base: session.base)
        func scan(_ time: Date, tool: Bool = true) -> Bool {
            reader.isWorking(files: session.files, name: "agy", started: start - 1, now: time, busyTool: tool)
        }
        #expect(scan(expiry - 2))
        for offset in stride(from: 2.0, through: 900, by: 4) {
            #expect(scan(expiry + offset))
        }
        #expect(!scan(expiry + 902, tool: false))
        #expect(!scan(expiry + 906))
        #expect(!scan(expiry + 910))
        reader = AntigravitySteps(base: session.base)
        #expect(!scan(expiry + 914))
        #expect(!scan(expiry + 918))
    }

    @Test func ambiguousToolsAndBlockingPromptsCannotExtendWork() throws {
        let session = try Session()
        try session.execute("INSERT INTO steps VALUES (0, 2)")
        let start = Date()
        let expiry = start + AntigravitySteps.maxSilence
        var reader = AntigravitySteps(base: session.base)
        let path = session.file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".db").path
        let extra = OpenFile(id: .init(pid: getpid(), device: 0, inode: 0), path: path, size: 8192, modified: start)
        func scan(_ time: Date, multiple: Bool = false) -> Bool {
            reader.isWorking(files: session.files + (multiple ? [extra] : []), name: "agy",
                             started: start - 1, now: time, busyTool: true)
        }
        #expect(scan(expiry - 2))
        #expect(!scan(expiry + 2, multiple: true))
        reader = AntigravitySteps(base: session.base)
        #expect(scan(expiry - 2))
        #expect(!scan(expiry + 30))
        reader = AntigravitySteps(base: session.base)
        #expect(scan(expiry - 2))
        #expect(scan(expiry + 2))
        try session.execute("UPDATE steps SET status = 9")
        #expect(!scan(expiry + 6))
    }

    @Test func onlyTheWritersOwnToolCanCarryItsSilentStep() throws {
        let session = try Session()
        try session.execute("INSERT INTO steps VALUES (0, 8)")
        let pid = getpid()
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        try #require(proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size)
        let start = Date(timeIntervalSince1970: Double(bsd.pbi_start_tvsec) + Double(bsd.pbi_start_tvusec) / 1e6)
        let expiry = Date() + AntigravitySteps.maxSilence
        func carried(root: Int32, members: [Int32: String], tool: Double = 0.6, baseline: Bool = true) -> Bool {
            let agent = AgentActivity(pid: root, name: members[root]!, start: start, members: members,
                                      cpuFraction: 1.0, toolFraction: tool, isBusy: true)
            let report = AgentReport(agents: [agent], hasBaseline: baseline)
            var reader = AntigravitySteps(base: session.base)
            let live = reader.workingPIDs(in: report, now: expiry - 2)
            #expect(live == [pid])
            return reader.workingPIDs(in: report, now: expiry + 2).contains(pid)
        }
        #expect(carried(root: pid, members: [pid: "agy"]))
        #expect(!carried(root: pid, members: [pid: "agy"], tool: 0))
        #expect(!carried(root: pid, members: [pid: "agy"], baseline: false))
        #expect(!carried(root: pid, members: [pid: "agy", -1: "codex"]))
        #expect(!carried(root: -1, members: [pid: "agy", -1: "codex"]))
    }

    @Test(arguments: [false, true])
    func unchangedFilesAvoidRepeatedQueriesAndChangesTakeEffectImmediately(hasPriorStep: Bool) throws {
        let session = try Session()
        if hasPriorStep { try session.execute("INSERT INTO steps VALUES (0, 3)") }
        var reader = AntigravitySteps(base: session.base)
        let start = Date()
        var queries = 0
        func scan(_ offset: TimeInterval) -> Bool {
            reader.isWorking(files: session.files, name: "agy", started: .distantPast, now: start + offset) {
                queries += 1
                return AntigravitySteps.readStep(in: $0)
            }
        }
        for offset in stride(from: 0.0, through: 28.0, by: 4) { #expect(!scan(offset)) }
        #expect(queries == 1)
        #expect(!scan(32))
        #expect(queries == 2)
        try session.execute("INSERT INTO steps VALUES (1, 8)")
        #expect(scan(36))
        #expect(scan(40))
        #expect(queries == 3)
        try session.execute("UPDATE steps SET status = 3 WHERE idx = 1")
        #expect(!scan(44))
        #expect(queries == 4)
    }

    @Test func cachedWorkStillRequiresAllLiveFilesAndSuccessfulRefresh() throws {
        let session = try Session()
        try session.execute("INSERT INTO steps VALUES (0, 8)")
        var reader = AntigravitySteps(base: session.base)
        let now = Date()
        let files = session.files
        func scan(_ files: [OpenFile], _ offset: TimeInterval) -> Bool {
            reader.isWorking(files: files, name: "agy", started: .distantPast, now: now + offset)
        }
        #expect(scan(files, 0))
        for index in files.indices {
            var partial = files
            partial.remove(at: index)
            #expect(!scan(partial, 4))
        }
        let failed = reader.isWorking(files: files, name: "agy", started: .distantPast, now: now + 31, query: { _ in nil })
        #expect(!failed)
        #expect(scan(files, 32))
        try session.close()
        #expect(!scan(files, 33))
    }

    @Test func unrelatedJournalsCannotCrowdOutAConversation() throws {
        let session = try Session()
        try session.execute("INSERT INTO steps VALUES (0, 8)")
        let now = Date()
        let extra = (0..<10).map {
            OpenFile(id: .init(pid: getpid(), device: 0, inode: UInt64($0)),
                     path: "/unrelated/\($0).db-wal", size: 1024, modified: now + 1)
        }
        var reader = AntigravitySteps(base: session.base)
        let working = reader.isWorking(files: session.files + extra, name: "agy", started: .distantPast, now: now)
        #expect(working)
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
