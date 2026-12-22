import Foundation

/// What a session is doing, in the order the widget shows them.
public enum SessionStatus: Int, Sendable, Comparable, CaseIterable {
    case needsYou = 0
    case working = 1
    case idle = 2

    /// Maps the `status` field of a session file. Unknown values count as idle.
    public init(raw: String?) {
        switch raw {
        case "waiting": self = .needsYou
        case "busy": self = .working
        default: self = .idle
        }
    }

    public static func < (a: SessionStatus, b: SessionStatus) -> Bool { a.rawValue < b.rawValue }

    public var label: String {
        switch self {
        case .needsYou: return "needs you"
        case .working: return "working"
        case .idle: return "idle"
        }
    }
}

/// One live Claude session, read from ~/.claude/sessions/<pid>.json.
public struct Session: Sendable, Equatable, Identifiable {
    public var id: String { sessionId }
    public let pid: Int32
    public let sessionId: String
    public let hostSessionId: String?
    public let name: String
    public let cwd: String
    public let status: SessionStatus
    public let rawStatus: String?
    public let statusSince: Date?
    public let procStart: String?
    public let socketPath: String?
    public let entrypoint: String?
    public let kind: String?

    public init(pid: Int32, sessionId: String, hostSessionId: String? = nil, name: String, cwd: String,
                status: SessionStatus, rawStatus: String? = nil, statusSince: Date? = nil,
                procStart: String? = nil, socketPath: String? = nil, entrypoint: String? = nil, kind: String? = nil) {
        self.pid = pid; self.sessionId = sessionId; self.hostSessionId = hostSessionId
        self.name = name; self.cwd = cwd; self.status = status; self.rawStatus = rawStatus
        self.statusSince = statusSince; self.procStart = procStart; self.socketPath = socketPath
        self.entrypoint = entrypoint; self.kind = kind
    }

    /// The project folder name: for a worktree under `<project>/.claude/worktrees/<name>`, the project.
    public var projectFolder: String { Self.projectFolder(forCwd: cwd) }

    public static func projectFolder(forCwd cwd: String) -> String {
        var path = cwd
        for marker in ["/.claude/worktrees/", "/.worktrees/"] {
            if let r = path.range(of: marker) { path = String(path[..<r.lowerBound]) }
        }
        if path.contains("/Application Support/Claude/scratch-workspaces/") { return "Chat" }
        let last = (path as NSString).lastPathComponent
        return last.isEmpty ? path : last
    }

    /// "how long" text, e.g. "3m", "2h 5m", "4d".
    public func durationText(now: Date = Date()) -> String {
        guard let since = statusSince else { return "" }
        return Self.durationText(seconds: now.timeIntervalSince(since))
    }

    public static func durationText(seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "\(s)s" }
        let m = s / 60
        if m < 60 { return "\(m)m" }
        let h = m / 60
        if h < 24 { return m % 60 == 0 ? "\(h)h" : "\(h)h \(m % 60)m" }
        return "\(h / 24)d"
    }

    /// The deep link that opens this session in Claude desktop, if it is a desktop session.
    public var jumpURL: URL? {
        guard let host = hostSessionId, !host.isEmpty,
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { return nil }
        return URL(string: "claude://code/continue?session=\(host)")
    }
}

/// Counts for the pill.
public struct SessionCounts: Sendable, Equatable {
    public var needsYou = 0, working = 0, idle = 0
    public init(needsYou: Int = 0, working: Int = 0, idle: Int = 0) {
        self.needsYou = needsYou; self.working = working; self.idle = idle
    }
    public init(_ sessions: [Session]) {
        for s in sessions {
            switch s.status {
            case .needsYou: needsYou += 1
            case .working: working += 1
            case .idle: idle += 1
            }
        }
    }

    /// e.g. "3 working · 1 needs you"; "5 idle" when nothing is active.
    public var pillText: String {
        var parts: [String] = []
        if working > 0 { parts.append("\(working) working") }
        if needsYou > 0 { parts.append("\(needsYou) needs you") }
        if parts.isEmpty { return idle > 0 ? "\(idle) idle" : "No sessions" }
        return parts.joined(separator: " · ")
    }
}

/// The card list: active sessions as cards, idle ones folded.
public struct SessionGroups: Sendable, Equatable {
    public let needsYou: [Session]
    public let working: [Session]
    public let idle: [Session]
    public var active: [Session] { needsYou + working }

    public init(_ sessions: [Session]) {
        let sorted = SessionReader.sorted(sessions)
        needsYou = sorted.filter { $0.status == .needsYou }
        working = sorted.filter { $0.status == .working }
        idle = sorted.filter { $0.status == .idle }
    }

    public var idleRowTitle: String { "Idle (\(idle.count))" }
}
