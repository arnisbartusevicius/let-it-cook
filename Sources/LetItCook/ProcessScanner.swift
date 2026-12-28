import Darwin
import Foundation
import LetItCookCore
import os

/// Only negative matches for roots are reusable. Every candidate and descendant
/// still gets fresh arguments so launch aliases, nested agents and tools work.
final class ProcessScanner: Sendable {
    private struct Exclusions: Sendable {
        var names: Set<String> = []
        var roots: [Int32: Date] = [:]
    }
    // Monitor copies must share both the exclusions and the queue that invalidates them.
    private let exclusions = OSAllocatedUnfairLock(initialState: Exclusions())
    private let queue: Int32 = {
        let fd = kqueue()
        if fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        return fd
    }()

    deinit { if queue >= 0 { close(queue) } }

    // An exec can keep the same PID and start time, even with a different argv[0].
    // Register before reading the arguments. If observation fails, never cache the miss.
    private func watch(_ pid: Int32) -> Bool {
        guard queue >= 0 else { return false }
        var change = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                            fflags: UInt32(NOTE_EXEC) | NOTE_EXIT, data: 0, udata: nil)
        return kevent(queue, &change, 1, nil, 0, nil) == 0
    }

    // Drain on the ordinary scan, without adding any background wakeups.
    private func invalidate(_ roots: inout [Int32: Date]) {
        guard queue >= 0 else { return }
        var events = [Darwin.kevent](repeating: kevent(), count: 64)
        var timeout = timespec()
        while true {
            let count = kevent(queue, nil, 0, &events, Int32(events.count), &timeout)
            if count < 0 { roots.removeAll(); return }
            for event in events.prefix(Int(count)) { roots.removeValue(forKey: Int32(event.ident)) }
            if count == 0 { return }
        }
    }

    func snapshot(matcher: AgentMatcher) -> [ProcSample] {
        exclusions.withLock { state in
            invalidate(&state.roots)
            if state.names != matcher.names {
                state.roots.removeAll()
                state.names = matcher.names
            }
            // A logged-in session has other processes. Retry a failed enumeration
            // before a transient error can wipe every live turn at once.
            let samples = snapshot(matcher: matcher, roots: &state.roots)
            return samples.isEmpty ? snapshot(matcher: matcher, roots: &state.roots) : samples
        }
    }

    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(max(info.denom, 1)))
    }()

    private static let argMax: Int = {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctl(&mib, 2, &value, &size, nil, 0) == 0 && value > 0 ? Int(value) : 1 << 20
    }()

    /// Retain the process tree and CPU counters even for roots known to be unrelated.
    private func snapshot(matcher: AgentMatcher, roots: inout [Int32: Date]) -> [ProcSample] {
        var next: [Int32: Date] = [:]
        defer { roots = next }
        let uid = getuid()
        let ownPid = getpid()

        let stride = Int32(MemoryLayout<pid_t>.stride)
        let estimate = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0) / stride
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 256)
        let count = pids.withUnsafeMutableBytes { buf in
            proc_listpids(UInt32(PROC_UID_ONLY), uid, buf.baseAddress, Int32(buf.count)) / stride
        }
        guard count > 0 else { return [] }

        var argsBuffer = [UInt8](repeating: 0, count: Self.argMax)
        var samples: [ProcSample] = []
        samples.reserveCapacity(Int(count))

        for pid in pids.prefix(min(Int(count), pids.count)) where pid > 0 && pid != ownPid {
            var bsd = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize, bsd.pbi_uid == uid else { continue }
            // Skip processes whose CPU time can't be read rather than recording 0, which would make
            // their whole lifetime CPU look new on the next scan.
            guard let cpu = Self.cpuNanos(pid) else { continue }
            let start = Date(timeIntervalSince1970: TimeInterval(bsd.pbi_start_tvsec)
                             + TimeInterval(bsd.pbi_start_tvusec) / 1_000_000)
            // launchd and this scanner are never agent ancestors.
            let ppid = Int32(bsd.pbi_ppid)
            let root = ppid <= 1 || ppid == ownPid

            var sample = ProcSample(pid: pid, ppid: ppid, executablePath: "", argv: [],
                                    ownNanos: cpu.own, childNanos: cpu.children, startTime: start)
            if root, roots[pid] == start {
                next[pid] = start
                samples.append(sample)
                continue
            }
            let observed = root && watch(pid)

            var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
            var size = argsBuffer.count
            let gotArgs = argsBuffer.withUnsafeMutableBytes { buf in
                sysctl(&mib, 3, buf.baseAddress, &size, nil, 0) == 0
            }
            guard gotArgs,
                  let parsed = argsBuffer.withUnsafeBufferPointer({ ProcArgs.parse(buffer: .init(rebasing: $0.prefix(size)), maxArgs: 32) })
            else { continue }

            sample.executablePath = parsed.executablePath
            sample.argv = parsed.argv
            if observed && matcher.match(executablePath: parsed.executablePath, argv: parsed.argv) == nil {
                next[pid] = start
            }
            samples.append(sample)
        }
        return samples
    }

    private static func cpuNanos(_ pid: pid_t) -> (own: UInt64, children: UInt64)? {
        var usage = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &usage) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        guard result == 0 else { return nil }
        // rusage_info times are in Mach absolute time units (not nanoseconds on Apple Silicon).
        return (
            nanos(usage.ri_user_time &+ usage.ri_system_time),
            nanos(usage.ri_child_user_time &+ usage.ri_child_system_time)
        )
    }

    private static func nanos(_ ticks: UInt64) -> UInt64 {
        // Divide first when large so the multiplication can't overflow.
        if ticks > UInt64.max / max(timebase.numer, 1) {
            return ticks / timebase.denom * timebase.numer
        }
        return ticks * timebase.numer / timebase.denom
    }
}
