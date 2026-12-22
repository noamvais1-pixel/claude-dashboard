import Foundation
import Darwin

/// Tells whether a pid is a live process and when it started.
public protocol ProcessChecking: Sendable {
    /// Start time of the live process, or nil if no such process.
    func startTime(of pid: Int32) -> Date?
}

public struct SystemProcessChecker: ProcessChecking {
    public init() {}
    public func startTime(of pid: Int32) -> Date? {
        guard pid > 0 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let rc = sysctl(&mib, 4, &info, &size, nil, 0)
        guard rc == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let tv = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000)
    }
}

public enum ProcStart {
    /// Parses the session file's `procStart` ("Wed Dec 16 18:06:54 2026", written in UTC).
    public static func parse(_ text: String) -> Date? {
        let squeezed = text.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return f.date(from: squeezed)
    }

    /// True when the recorded start matches the live process start (2 s slack for rounding).
    public static func matches(_ recorded: String?, actual: Date) -> Bool {
        guard let recorded, let date = parse(recorded) else { return false }
        return abs(date.timeIntervalSince(actual)) <= 2
    }
}
