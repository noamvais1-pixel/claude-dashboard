import Foundation

/// What a waiting session is asking for.
public struct PendingAsk: Sendable, Equatable {
    public let tool: String
    public let summary: String
    public init(tool: String, summary: String) { self.tool = tool; self.summary = summary }
}

public struct Reply: Sendable, Equatable {
    public let text: String
    public let at: Date?
    public init(text: String, at: Date?) { self.text = text; self.at = at }
}

/// Reads a session's transcript (~/.claude/projects/<folder>/<sessionId>.jsonl).
/// Only the tail of the file is read, so big transcripts stay cheap.
public struct TranscriptReader: Sendable {
    public static var defaultProjectsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    }

    public let projectsDirectory: URL
    public let tailBytes: Int

    public init(projectsDirectory: URL = TranscriptReader.defaultProjectsDirectory, tailBytes: Int = 2_000_000) {
        self.projectsDirectory = projectsDirectory
        self.tailBytes = tailBytes
    }

    /// "/Users/a/My Proj" -> "-Users-a-My-Proj" (every non-ASCII-alphanumeric character becomes "-").
    public static func folderName(forCwd cwd: String) -> String {
        String(String.UnicodeScalarView(cwd.unicodeScalars.map { s in
            (s.isASCII && (CharacterSet.alphanumerics.contains(s))) ? s : "-"
        }))
    }

    public func transcriptURL(sessionId: String, cwd: String) -> URL? {
        guard !sessionId.isEmpty, !sessionId.contains("/") else { return nil }
        let file = "\(sessionId).jsonl"
        let direct = projectsDirectory.appendingPathComponent(Self.folderName(forCwd: cwd)).appendingPathComponent(file)
        if FileManager.default.fileExists(atPath: direct.path) { return direct }
        // Fallback: the folder name may be shortened for long paths; look for the file by id.
        guard let dirs = try? FileManager.default.contentsOfDirectory(atPath: projectsDirectory.path) else { return nil }
        for d in dirs {
            let u = projectsDirectory.appendingPathComponent(d).appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    public struct Snapshot: Sendable, Equatable {
        public let latestReply: Reply?
        public let pendingAsk: PendingAsk?
        public init(latestReply: Reply?, pendingAsk: PendingAsk?) { self.latestReply = latestReply; self.pendingAsk = pendingAsk }
    }

    public func read(sessionId: String, cwd: String) -> Snapshot? {
        guard let url = transcriptURL(sessionId: sessionId, cwd: cwd), let data = tail(of: url) else { return nil }
        return Self.parse(data)
    }

    /// The newest reply written at or after `date`.
    public func reply(sessionId: String, cwd: String, after date: Date) -> Reply? {
        guard let snap = read(sessionId: sessionId, cwd: cwd), let r = snap.latestReply, let at = r.at, at >= date else { return nil }
        return r
    }

    /// The answer to a message sent from the widget: the newest assistant text written
    /// after the user line that carries `sentText` (sent at or after `sentAt`).
    /// Nil while the message hasn't arrived or hasn't been answered yet.
    public func reply(to sentText: String, sessionId: String, cwd: String, sentAt: Date) -> Reply? {
        guard let url = transcriptURL(sessionId: sessionId, cwd: cwd), let data = tail(of: url) else { return nil }
        return Self.reply(to: sentText, in: data, sentAt: sentAt)
    }

    public static func reply(to sentText: String, in data: Data, sentAt: Date) -> Reply? {
        let needle = sentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        var arrived = false
        var answer: Reply?
        for line in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  obj["isSidechain"] as? Bool != true,
                  let type = obj["type"] as? String, type == "user" || type == "assistant",
                  let message = obj["message"] as? [String: Any] else { continue }
            if type == "user" {
                let text: String
                if let str = message["content"] as? String { text = str }
                else { text = (message["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n") }
                if text.contains(needle), let at = date(obj["timestamp"]), at >= sentAt.addingTimeInterval(-2) {
                    arrived = true; answer = nil      // the newest matching line wins
                }
            } else if arrived {
                let blocks = message["content"] as? [[String: Any]] ?? []
                let t = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
                    .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { answer = Reply(text: t, at: date(obj["timestamp"])) }
            }
        }
        return answer
    }

    private func tail(of url: URL) -> Data? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd() else { return nil }
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        try? h.seek(toOffset: start)
        guard var data = try? h.readToEnd() else { return nil }
        if start > 0, let nl = data.firstIndex(of: UInt8(ascii: "\n")) {
            data = data.subdata(in: data.index(after: nl)..<data.endIndex) // drop the cut first line
        }
        return data
    }

    // ISO8601DateFormatter is thread-safe (documented by Apple).
    nonisolated(unsafe) static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    nonisolated(unsafe) static let iso: ISO8601DateFormatter = ISO8601DateFormatter()

    static func date(_ s: Any?) -> Date? {
        guard let s = s as? String else { return nil }
        return isoFrac.date(from: s) ?? iso.date(from: s)
    }

    /// Parses JSONL transcript lines. Side-chain (subagent) lines are ignored.
    public static func parse(_ data: Data) -> Snapshot {
        var latest: Reply?
        var asks: [(id: String, ask: PendingAsk)] = []
        var answered = Set<String>()

        for line in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if obj["isSidechain"] as? Bool == true { continue }
            let type = obj["type"] as? String
            guard type == "assistant" || type == "user",
                  let message = obj["message"] as? [String: Any] else { continue }
            let blocks = message["content"] as? [[String: Any]] ?? []
            if type == "assistant" {
                let text = blocks.filter { $0["type"] as? String == "text" }
                    .compactMap { $0["text"] as? String }.joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { latest = Reply(text: text, at: date(obj["timestamp"])) }
                for b in blocks where b["type"] as? String == "tool_use" {
                    guard let id = b["id"] as? String, let name = b["name"] as? String else { continue }
                    asks.append((id, PendingAsk(tool: name, summary: describe(tool: name, input: b["input"] as? [String: Any] ?? [:]))))
                }
            } else {
                for b in blocks where b["type"] as? String == "tool_result" {
                    if let id = b["tool_use_id"] as? String { answered.insert(id) }
                }
            }
        }
        let pending = asks.last(where: { !answered.contains($0.id) })?.ask
        return Snapshot(latestReply: latest, pendingAsk: pending)
    }

    /// One readable line for what a tool call wants to do.
    public static func describe(tool: String, input: [String: Any]) -> String {
        func s(_ k: String) -> String? { (input[k] as? String).map { oneLine($0) } }
        switch tool {
        case "AskUserQuestion":
            if let qs = input["questions"] as? [[String: Any]], let q = qs.first?["question"] as? String { return oneLine(q) }
            return "Has a question for you"
        case "Bash": return "Run: " + (s("description") ?? s("command") ?? "a command")
        case "Edit", "Write", "MultiEdit", "NotebookEdit": return "Edit \(((s("file_path") ?? s("notebook_path") ?? "a file") as NSString).lastPathComponent)"
        case "ExitPlanMode": return "Approve the plan"
        case "WebFetch": return "Open " + (s("url") ?? "a web page")
        default:
            let firstText = input.keys.sorted().compactMap { input[$0] as? String }.first.map { ": " + oneLine($0) } ?? ""
            return "Use \(tool)\(firstText)"
        }
    }

    static func oneLine(_ s: String, max: Int = 160) -> String {
        let t = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return t.count > max ? String(t.prefix(max - 1)) + "…" : t
    }
}
