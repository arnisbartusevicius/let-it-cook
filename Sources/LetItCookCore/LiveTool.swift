import Darwin
import Foundation

/// Corroborates an outstanding shell call after the normal activity window.
/// A quiet command may use no CPU, but Codex still owns its output pipe.
enum LiveTool {
    static func isRunning(parent: Int32, dispatched: Date) -> Bool {
        guard parent > 1, let owner = liveProcess(parent), start(owner) <= dispatched else { return false }
        let estimate = proc_listchildpids(parent, nil, 0)
        guard estimate > 0 else { return false }
        var children = [pid_t](repeating: 0, count: Int(estimate) + 8)
        let count = children.withUnsafeMutableBytes { proc_listchildpids(parent, $0.baseAddress, Int32($0.count)) }
        guard count > 0 else { return false }

        var outputs: [pipe_info] = []
        for pid in children.prefix(Int(count)) where pid > 1 {
            guard let child = liveProcess(pid), child.pbi_ppid == parent,
                  child.pbi_pgid == pid, child.pbi_flags & UInt32(PROC_FLAG_SLEADER) != 0,
                  (-2...10).contains(start(child).timeIntervalSince(dispatched)) else { continue }
            // A bidirectional stdio service can stay alive between requests.
            guard pipe(pid, STDIN_FILENO, FREAD) == nil else { continue }
            let name = withUnsafeBytes(of: child.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard !name.contains(" Helper"), !name.hasPrefix("language_server"),
                  !name.hasPrefix("mcp-"), !name.hasSuffix("-mcp"), name != "codex" else { continue }
            for fd in [STDOUT_FILENO, STDERR_FILENO] {
                if let output = pipe(pid, fd, FWRITE) { outputs.append(output) }
            }
        }
        guard !outputs.isEmpty else { return false }

        // Check both ends. An inherited descriptor or a pipe to another
        // process isn't enough. No command, environment or pipe data is read.
        let size = proc_pidinfo(parent, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return false }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 32)
        let bytes = fds.withUnsafeMutableBytes { proc_pidinfo(parent, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard bytes > 0 else { return false }
        for fd in fds.prefix(Int(bytes) / stride) where fd.proc_fdtype == PROX_FDTYPE_PIPE {
            guard let input = pipe(parent, fd.proc_fd, FREAD) else { continue }
            if outputs.contains(where: {
                $0.pipe_peerhandle == input.pipe_handle && $0.pipe_handle == input.pipe_peerhandle
            }) { return true }
        }
        return false
    }

    private static func liveProcess(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == getuid(),
              info.pbi_flags & UInt32(PROC_FLAG_INEXIT) == 0,
              info.pbi_status == SRUN || info.pbi_status == SSLEEP else { return nil }
        return info
    }

    private static func start(_ process: proc_bsdinfo) -> Date {
        Date(timeIntervalSince1970: Double(process.pbi_start_tvsec) + Double(process.pbi_start_tvusec) / 1e6)
    }

    private static func pipe(_ pid: Int32, _ fd: Int32, _ direction: Int32) -> pipe_info? {
        var value = pipe_fdinfo()
        let size = Int32(MemoryLayout<pipe_fdinfo>.size)
        guard proc_pidfdinfo(pid, fd, PROC_PIDFDPIPEINFO, &value, size) == size,
              value.pfi.fi_openflags & UInt32(direction) != 0,
              value.pipeinfo.pipe_handle != 0, value.pipeinfo.pipe_peerhandle != 0 else { return nil }
        return value.pipeinfo
    }
}
