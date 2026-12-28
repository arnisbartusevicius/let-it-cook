import Darwin
import Foundation

/// Claude Code hooks signal work by creating or removing a PID file for each session.
public enum ClaudeHooks {
    public static let scriptName = "claude-hook.sh"

    public struct Entry: Equatable, Sendable {
        public var event: String
        public var matcher: String?
        public var state: String
    }

    // Interrupts can skip Stop. HookSessions expires abandoned markers.
    public static let entries: [Entry] = [
        Entry(event: "UserPromptSubmit", matcher: nil, state: "busy"),
        Entry(event: "PreToolUse", matcher: "*", state: "busy"),
        Entry(event: "PostToolUse", matcher: "*", state: "busy"),
        Entry(event: "Stop", matcher: nil, state: "idle"),
        Entry(event: "StopFailure", matcher: nil, state: "idle"),
        Entry(event: "Notification", matcher: "permission_prompt|idle_prompt", state: "idle"),
        Entry(event: "SessionEnd", matcher: nil, state: "idle"),
    ]

    public static func command(scriptPath: String, state: String) -> String {
        "\(shellQuote(scriptPath)) \(state)"
    }

    /// Unknown settings formats must survive a failed setup attempt unchanged.
    public static func canInstall(in settings: JSONValue) -> Bool {
        guard case .object(let members) = settings, members.filter({ $0.key == "hooks" }).count <= 1 else { return false }
        guard let hooks = settings["hooks"] else { return true }
        return hooks.isObject && entries.allSatisfy {
            hooks[$0.event] == nil || hooks[$0.event]?.arrayValue != nil
        }
    }

    public static func installing(into settings: JSONValue, scriptPath: String) -> JSONValue {
        guard canInstall(in: settings) else { return settings }
        var result = removing(from: settings, scriptPath: scriptPath)
        var hooks = result["hooks"] ?? .object([])
        for entry in entries {
            var groups = hooks[entry.event]?.arrayValue ?? []
            var group: [JSONValue.Member] = []
            if let matcher = entry.matcher { group.append(.init("matcher", .string(matcher))) }
            group.append(.init("hooks", .array([.object([
                .init("type", .string("command")),
                .init("command", .string(command(scriptPath: scriptPath, state: entry.state))),
                .init("timeout", .number("5")),
            ])])))
            groups.append(.object(group))
            hooks[entry.event] = .array(groups)
        }
        result["hooks"] = hooks
        return result
    }

    /// Only remove commands registered for this exact path, event and matcher.
    public static func removing(from settings: JSONValue, scriptPath: String) -> JSONValue {
        guard case .object(let members) = settings else { return settings }
        return .object(members.compactMap { member in
            guard member.key == "hooks", case .object(let events) = member.value else { return member }
            let kept = removingOurCommands(from: events, scriptPath: scriptPath)
            if kept.isEmpty && !events.isEmpty { return nil }
            return JSONValue.Member("hooks", .object(kept))
        })
    }

    private static func removingOurCommands(from events: [JSONValue.Member], scriptPath: String) -> [JSONValue.Member] {
        // Rebuild member by member so duplicate keys, and the order of everything, are preserved.
        events.compactMap { member in
            guard let groups = member.value.arrayValue,
                  let entry = entries.first(where: { $0.event == member.key }) else { return member }
            let wanted = command(scriptPath: scriptPath, state: entry.state)
            let keptGroups: [JSONValue] = groups.compactMap { group in
                guard group["matcher"] == entry.matcher.map(JSONValue.string),
                      let list = group["hooks"]?.arrayValue else { return group }
                let remaining = list.filter { $0["type"] != .string("command") || $0["command"] != .string(wanted) }
                if remaining.count == list.count { return group }
                if remaining.isEmpty { return nil }
                var changed = group
                changed["hooks"] = .array(remaining)
                return changed
            }
            if keptGroups.count == groups.count && keptGroups == groups { return member }
            return keptGroups.isEmpty ? nil : JSONValue.Member(member.key, .array(keptGroups))
        }
    }

    public static func isInstalled(in settings: JSONValue, scriptPath: String) -> Bool {
        guard let hooks = settings["hooks"] else { return false }
        return entries.allSatisfy { entry in
            let wanted = command(scriptPath: scriptPath, state: entry.state)
            return (hooks[entry.event]?.arrayValue ?? []).contains { group in
                group["matcher"] == entry.matcher.map(JSONValue.string)
                    && (group["hooks"]?.arrayValue ?? []).contains {
                        $0["type"]?.stringValue == "command" && $0["command"]?.stringValue == wanted
                    }
            }
        }
    }

    public static let script = #"""
    #!/bin/sh
    # Installed by Let It Cook. Disable in Settings to remove the Claude Code hooks.
    exec >/dev/null 2>&1
    umask 077
    export LC_ALL=C PATH=/usr/bin:/bin
    dir="$HOME/Library/Application Support/Let It Cook/claude-sessions"
    state="$1"
    # Never guess at a nested key, malformed payload or non-string session ID.
    id=$(plutil -extract session_id raw -expect string -o - -) || exit 0
    case "$id" in ''|*[!A-Za-z0-9_-]*) exit 0 ;; esac
    [ "${#id}" -le 128 ] || exit 0
    case "$state" in busy) mkdir -p "$dir" || exit 0 ;; idle) ;; *) exit 0 ;; esac
    [ -d "$dir" ] && [ ! -L "$dir" ] || exit 0
    # Swift's stale-marker cleanup takes the same directory lock. No lock file is left behind.
    (
      if [ -x /usr/bin/lockf ]; then /usr/bin/lockf -s -t 1 9 || exit 0; fi
      file="$dir/$id"
      case "$state" in
        busy)
          # Record the claude process so Let It Cook notices if it exits without an idle hook.
          # Native and desktop installs run a binary named claude; npm installs run node with a claude script.
          pid=$PPID; agent=0; i=0
          while [ "$i" -lt 6 ] && [ "${pid:-0}" -gt 1 ]; do
            comm=$(ps -o comm= -p "$pid") || break
            case "$comm" in
              claude|*/claude|*/claude/versions/[0-9]*) agent=$pid; break ;;
              node|*/node|bun|*/bun)
                case "$(ps -o args= -p "$pid")" in
                  *@anthropic-ai/claude-code*|*/claude|*/claude\ *) agent=$pid; break ;;
                esac ;;
            esac
            pid=$(ps -o ppid= -p "$pid" | tr -d ' ')
            i=$((i + 1))
          done
          [ "$agent" -gt 1 ] || exit 0
          tmp=$(mktemp "$file.XXXXXX") || exit 0
          trap 'rm -f "$tmp"' EXIT HUP INT TERM
          printf '%s\n' "$agent" > "$tmp" && mv -f "$tmp" "$file"
          ;;
        idle)
          rm -f "$file"
          ;;
      esac
    ) 9< "$dir"
    exit 0
    """#

    /// A no-op for sessions still calling the cached command after uninstall.
    public static let disabledScript = "#!/bin/sh\n# Let It Cook's Claude Code hooks are turned off.\nexit 0\n"
}

public struct HookSession: Equatable, Sendable {
    public var id: String
    /// The claude process, or 0 if the hook couldn't find it.
    public var pid: Int32
    public var updated: Date

    public init(id: String, pid: Int32, updated: Date) {
        self.id = id
        self.pid = pid
        self.updated = updated
    }
}

/// Claude Code's per-process status can corroborate a quiet turn independently
/// of tool hooks. Read only the metadata for already matched, live Claude PIDs.
public struct ClaudeSessionState: Equatable, Sendable {
    public let id: String
    public let isBusy: Bool
    public let updated: Date

    private struct Probe: Decodable {
        enum Status: String, Decodable { case busy, idle, waiting, shell }
        let pid: Int32
        let sessionId: String
        let startedAt: Int64
        let status: Status
        let statusUpdatedAt: Int64
        let updatedAt: Int64?
        let parkedJobId: String?
        let waitingFor: String?
    }

    public static func read(in directory: URL, pids: Set<Int32>, starts: [Int32: Date],
                            now: Date) -> [Int32: ClaudeSessionState] {
        guard !pids.isEmpty else { return [:] }
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { return [:] }
        defer { close(dir) }
        var result: [Int32: ClaudeSessionState] = [:]
        for pid in pids where pid > 1 {
            guard let start = starts[pid] else { continue }
            result[pid] = read(pid: pid, started: start, now: now, directory: dir)
        }
        return result
    }

    private static func read(pid: Int32, started: Date, now: Date, directory: Int32) -> Self? {
        let fd = openat(directory, "\(pid).json", O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_nlink == 1,
              info.st_mode & S_IFMT == S_IFREG, (1...65536).contains(info.st_size) else { return nil }
        var data = Data(count: Int(info.st_size))
        guard data.withUnsafeMutableBytes({ Darwin.read(fd, $0.baseAddress, $0.count) }) == info.st_size,
              let probe = try? JSONDecoder().decode(Probe.self, from: data),
              probe.pid == pid, HookSessions.isValidID(probe.sessionId) else { return nil }

        // A parked foreground session can keep a stale busy flag indefinitely.
        // The worker has its own PID. A waiting prompt is also never active.
        let busy = probe.status == .busy && probe.parkedJobId == nil && probe.waitingFor == nil
        let changed = probe.status == .busy && !busy ? (probe.updatedAt ?? probe.statusUpdatedAt) : probe.statusUpdatedAt
        let updated = Date(timeIntervalSince1970: Double(changed) / 1000)
        // A status timestamp has millisecond precision. Reject a recycled PID,
        // and never extend a busy status from an unrelated metadata rewrite.
        guard Date(timeIntervalSince1970: Double(probe.startedAt) / 1000) >= started - 0.001,
              probe.startedAt <= probe.statusUpdatedAt, probe.statusUpdatedAt <= changed,
              updated <= now + 5, !busy || now.timeIntervalSince(updated) < HookSessions.maxToolAge else { return nil }
        return Self(id: probe.sessionId, isBusy: busy, updated: updated)
    }
}

public enum HookSessions {
    /// An interrupted turn may have no Stop event. Each tool refreshes this lease,
    /// and the normal Auto grace period still applies after it expires.
    public static let maxAge: TimeInterval = 5 * 60
    // A long turn can outlast the ordinary lease. Require a live session
    // status or sustained tool activity. Stop and permission hooks delete the marker.
    static let maxToolAge: TimeInterval = 60 * 60

    // A marker newer than the process snapshot has to wait for the next scan.
    public static func classify(
        _ sessions: [HookSession], now: Date, scanStarted: Date,
        live: [Int32: ClaudeSessionState] = [:], processStart: (Int32) -> Date?
    ) -> (busy: [HookSession], expired: [HookSession], stale: [HookSession]) {
        var busy: [HookSession] = [], expired: [HookSession] = [], stale: [HookSession] = []
        for s in sessions {
            let age = now.timeIntervalSince(s.updated)
            guard isValidID(s.id), s.pid > 1, (0..<maxToolAge).contains(age) else {
                stale.append(s)
                continue
            }
            if let start = processStart(s.pid), start <= s.updated {
                let state = live[s.pid].flatMap { $0.id == s.id ? $0 : nil }
                if let state, !state.isBusy, state.updated + 0.001 >= s.updated {
                    continue // A newer idle or permission state overrides even a fresh hook.
                }
                if age < maxAge || state?.isBusy == true {
                    busy.append(s)
                } else {
                    expired.append(s)
                }
            } else if s.updated < scanStarted {
                stale.append(s)
            }
        }
        return (busy, expired, stale)
    }

    public static func parsePid(_ content: String) -> Int32 {
        let digits = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let pid = Int32(digits), pid > 1 else { return 0 }
        return pid
    }

    /// The hook's mktemp suffix is exactly six characters.
    public static func isTempName(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, isValidID(String(parts[0])), parts[1].count == 6 else { return false }
        return parts[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Session ids are file names; anything else in the folder is ignored.
    public static func isValidID(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 128 && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// Read the timestamp and PID from the same inode, even if a hook replaces the file mid-scan.
    private static func readMarker(_ id: String, directory: Int32) -> HookSession? {
        let fd = openat(directory, id, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1, (1...16).contains(info.st_size) else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(info.st_size))
        guard read(fd, &bytes, bytes.count) == bytes.count else { return nil }
        let pid = parsePid(String(decoding: bytes, as: UTF8.self))
        guard pid > 1 else { return nil }
        let time = info.st_mtimespec
        let date = Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
        return HookSession(id: id, pid: pid, updated: date)
    }

    public static func readSessions(in url: URL, cleanup: Bool = false) -> [HookSession] {
        let directory = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return [] }
        defer { close(directory) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names.compactMap { name in
            guard isValidID(name) else {
                if cleanup, isTempName(name), let temp = readMarker(name, directory: directory),
                   temp.updated.timeIntervalSinceNow < -60 {
                    unlinkat(directory, name, 0)
                }
                return nil
            }
            return readMarker(name, directory: directory)
        }
    }

    /// A new prompt can reuse the same session ID between classification and cleanup.
    /// Never wait for a live hook, and never unlink a replacement.
    public static func delete(_ stale: [HookSession], in url: URL) {
        guard !stale.isEmpty, FileManager.default.isExecutableFile(atPath: "/usr/bin/lockf") else { return }
        let directory = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return }
        defer { close(directory) }
        guard flock(directory, LOCK_EX | LOCK_NB) == 0 else { return }
        for marker in stale where isValidID(marker.id) {
            if readMarker(marker.id, directory: directory) == marker {
                unlinkat(directory, marker.id, 0)
            }
        }
    }
}
