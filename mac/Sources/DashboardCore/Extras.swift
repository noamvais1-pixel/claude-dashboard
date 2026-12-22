import Foundation

/// One-tap answers shown on an opened card.
public enum QuickReplies {
    public static let all = ["Continue", "Yes, go ahead", "Commit it", "Merge it"]
}

/// Notices status changes between two readings: which sessions just finished
/// (working -> idle) and which just started waiting for the person.
public struct StatusChanges: Sendable {
    public static let finishedFor: TimeInterval = 5 * 60

    private var last: [String: SessionStatus] = [:]
    private var primed = false
    /// sessionId -> when it finished.
    public private(set) var finishedAt: [String: Date] = [:]

    public init() {}

    /// Feeds a new reading. Returns the sessions that just turned "needs you"
    /// (empty on the first reading, so starting the app doesn't flash).
    @discardableResult
    public mutating func update(_ sessions: [Session], now: Date = Date()) -> Set<String> {
        var newlyWaiting = Set<String>()
        for s in sessions {
            let before = last[s.sessionId]
            if primed, s.status == .needsYou, before != .needsYou { newlyWaiting.insert(s.sessionId) }
            if primed, s.status == .idle, before == .working { finishedAt[s.sessionId] = now }
            if s.status != .idle { finishedAt[s.sessionId] = nil }
        }
        let ids = Set(sessions.map(\.sessionId))
        finishedAt = finishedAt.filter { ids.contains($0.key) && now.timeIntervalSince($0.value) < Self.finishedFor }
        last = Dictionary(uniqueKeysWithValues: sessions.map { ($0.sessionId, $0.status) })
        primed = true
        return newlyWaiting
    }

    /// Idle sessions that finished less than five minutes ago.
    public func justFinished(now: Date = Date()) -> Set<String> {
        Set(finishedAt.filter { now.timeIntervalSince($0.value) < Self.finishedFor }.keys)
    }
}

/// The search box: matches a session's name or project folder, ignoring case and accents.
public enum SessionSearch {
    public static func matches(_ s: Session, _ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return q.split(separator: " ").allSatisfy { word in
            s.name.range(of: word, options: opts) != nil || s.projectFolder.range(of: word, options: opts) != nil
        }
    }
}

extension Session {
    /// What a pin remembers: the desktop session id (stays the same when Claude restarts).
    public var pinKey: String { (hostSessionId?.isEmpty == false ? hostSessionId : nil) ?? sessionId }

    /// The project's own folder: a worktree path is cut back to its project.
    public var projectPath: String {
        var path = cwd
        for marker in ["/.claude/worktrees/", "/.worktrees/"] {
            if let r = path.range(of: marker) { path = String(path[..<r.lowerBound]) }
        }
        return path
    }

    /// True for Claude's own chat scratch folders (not a project).
    public var isChat: Bool { cwd.contains("/Application Support/Claude/scratch-workspaces/") }
}

public enum NewSession {
    /// Project folders of the current sessions, most recently active first (chats left out).
    public static func folders(from sessions: [Session]) -> [String] {
        var seen = Set<String>()
        return sessions.filter { !$0.isChat }
            .sorted { ($0.statusSince ?? .distantPast) > ($1.statusSince ?? .distantPast) }
            .map(\.projectPath)
            .filter { seen.insert($0).inserted }
    }

    /// The link Claude desktop's own "New Claude Code Session Here" action opens.
    public static func url(folder: String) -> URL? {
        guard folder.hasPrefix("/") else { return nil }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let enc = folder.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "claude://code/new?folder=\(enc)")
    }
}
