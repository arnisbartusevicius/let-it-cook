import Darwin
import Foundation
import LetItCookCore

struct ClaudeIntegration: Sendable {
    private static let current = Self(home: FileManager.default.homeDirectoryForCurrentUser)
    static let maxBytes = 1 << 20
    let home: URL

    var settingsURL: URL { home.appendingPathComponent(".claude/settings.json") }
    var supportURL: URL { home.appendingPathComponent("Library/Application Support/Let It Cook") }
    var backupURL: URL { supportURL.appendingPathComponent("claude-settings.json.backup") }
    var scriptURL: URL { supportURL.appendingPathComponent(ClaudeHooks.scriptName) }
    var sessionsURL: URL { supportURL.appendingPathComponent("claude-sessions") }

    struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { "Couldn’t update Claude Code hooks. \(reason)" }
        init(_ reason: String) { self.reason = reason }
    }

    static func install() throws { try current.install() }
    static func uninstall() throws { try current.uninstall() }
    static func isInstalled() -> Bool { current.installedSettings() != nil }

    static func isEnabled() -> Bool {
        guard let settings = current.installedSettings(), settings["disableAllHooks"] != .bool(true) else { return false }
        return (try? read(current.scriptURL)) == Data(ClaudeHooks.script.utf8)
    }

    static func readSessions(cleanup: Bool = false) -> [HookSession] {
        current.sessions(cleanup: cleanup)
    }

    static func liveSessions(pids: Set<Int32>, starts: [Int32: Date], now: Date) -> [Int32: ClaudeSessionState] {
        let sessions = current.settingsURL.deletingLastPathComponent().appendingPathComponent("sessions")
        return ClaudeSessionState.read(in: sessions, pids: pids, starts: starts, now: now)
    }

    func sessions(cleanup: Bool = false) -> [HookSession] {
        // A previous install may have left a busy marker even though its agent went idle.
        var info = stat()
        guard lstat(scriptURL.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid() else { return [] }
        let stamp = info.st_mtimespec
        let installed = Date(timeIntervalSince1970: Double(stamp.tv_sec) + Double(stamp.tv_nsec) / 1e9)
        return HookSessions.readSessions(in: sessionsURL, cleanup: cleanup).filter { $0.updated >= installed }
    }

    static func delete(_ sessions: [HookSession]) {
        guard !sessions.isEmpty, (try? read(current.scriptURL)) == Data(ClaudeHooks.script.utf8) else { return }
        HookSessions.delete(sessions, in: current.sessionsURL)
    }

    private func installedSettings() -> JSONValue? {
        guard FileManager.default.isExecutableFile(atPath: scriptURL.path),
              let settings = try? readSettings().value,
              ClaudeHooks.isInstalled(in: settings, scriptPath: scriptURL.path) else { return nil }
        return settings
    }

    // Follow dotfile symlinks, reject dangling links, and never wait for a FIFO writer.
    private static func read(_ url: URL) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        var info = stat()
        guard fd >= 0 else {
            if errno == ENOENT, lstat(url.path, &info) != 0, errno == ENOENT { return nil }
            throw Failure("Check access to \(url.lastPathComponent) and its target.")
        }
        defer { close(fd) }
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (0...Self.maxBytes).contains(Int(info.st_size)) else {
            throw Failure("\(url.lastPathComponent) must be a regular file up to 1 MiB.")
        }
        let size = Int(info.st_size)
        let data = try FileHandle(fileDescriptor: fd).read(upToCount: size + 1) ?? Data()
        guard data.count == size else { throw Failure("The file changed while reading. Try again.") }
        return data
    }

    private struct Settings {
        let value: JSONValue
        let original: Data?
    }

    private func readSettings() throws -> Settings {
        let original = try Self.read(settingsURL)
        guard let text = String(data: original ?? Data(), encoding: .utf8) else {
            throw Failure("The settings file is not UTF-8.")
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return Settings(value: .object([]), original: original)
        }
        guard let value = try? JSONValue.parse(text), value.isObject else {
            throw Failure("The settings file must contain a JSON object.")
        }
        return Settings(value: value, original: original)
    }

    func install() throws {
        let settings = try readSettings()
        guard ClaudeHooks.canInstall(in: settings.value) else { throw Failure("Unsupported hook format.") }
        guard settings.value["disableAllHooks"] != .bool(true) else { throw Failure("All hooks are disabled in Claude Code.") }
        try ensureDirectory(supportURL)
        try ensureDirectory(sessionsURL)
        let script = Data(ClaudeHooks.script.utf8)
        let existing = try Self.read(scriptURL)
        if existing != nil, existing != script, existing != Data(ClaudeHooks.disabledScript.utf8) {
            throw Failure("Check the existing hook script in Application Support.")
        }
        if existing != script || installedSettings() == nil {
            try write(script, to: scriptURL, mode: 0o700)
        }
        try writeSettings(ClaudeHooks.installing(into: settings.value, scriptPath: scriptURL.path), replacing: settings)
    }

    func uninstall() throws {
        let settings = try readSettings()
        let updated = ClaudeHooks.removing(from: settings.value, scriptPath: scriptURL.path)
        guard updated != settings.value else { return }
        try ensureDirectory(supportURL)
        try writeSettings(updated, replacing: settings)
        // Sessions that cached the command can still invoke it after uninstall.
        if try Self.read(scriptURL) == Data(ClaudeHooks.script.utf8) {
            try write(Data(ClaudeHooks.disabledScript.utf8), to: scriptURL, mode: 0o700)
        }
        let markers = HookSessions.readSessions(in: sessionsURL, cleanup: true)
        HookSessions.delete(markers, in: sessionsURL)
        rmdir(sessionsURL.path)
    }

    private func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
            throw Failure("Check the Let It Cook folder in Application Support.")
        }
    }

    private func writeSettings(_ value: JSONValue, replacing old: Settings) throws {
        guard value != old.value else { return }
        let text = value.formatted()
        guard text.utf8.count <= Self.maxBytes, (try? JSONValue.parse(text)) == value else {
            throw Failure("The updated settings failed validation or exceeded 1 MiB.")
        }
        let target = settingsURL.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let original = old.original {
            // Keep the first copy outside any dotfiles repository.
            try write(original, to: backupURL, mode: 0o600, keepFirst: true)
        }
        guard try Self.read(settingsURL) == old.original, settingsURL.resolvingSymlinksInPath() == target else {
            throw Failure("The settings changed during setup. Try again.")
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: target.path)
        let mode = (attrs?[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o600
        try write(Data(text.utf8), to: target, mode: mode & 0o777)
    }

    // Set permissions before publishing the file. An interrupted write leaves the original intact.
    private func write(_ data: Data, to url: URL, mode: mode_t, keepFirst: Bool = false) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure("Couldn’t create \(url.lastPathComponent).") }
        defer { close(fd); unlink(temp.path) }
        try FileHandle(fileDescriptor: fd).write(contentsOf: data)
        guard fchmod(fd, mode) == 0 else { throw Failure("Couldn’t set file permissions.") }
        if renamex_np(temp.path, url.path, keepFirst ? UInt32(RENAME_EXCL) : 0) != 0 {
            if keepFirst && errno == EEXIST {
                var info = stat()
                guard lstat(url.path, &info) == 0, info.st_uid == getuid(),
                      info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o777 == mode else {
                    throw Failure("Check the existing backup in Application Support.")
                }
                return
            }
            throw Failure("Couldn’t save \(url.lastPathComponent).")
        }
    }
}
