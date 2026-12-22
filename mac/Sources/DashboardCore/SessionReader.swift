import Foundation

/// Reads ~/.claude/sessions/*.json and keeps only sessions whose process is alive.
public struct SessionReader: Sendable {
    public struct Result: Sendable, Equatable {
        public let sessions: [Session]
        /// Files that could not be read as a session (shown as a quiet note, never as wrong data).
        public let unreadable: [String]
        /// Files whose process is gone or was reused.
        public let dead: [String]
        /// Nil when the folder itself could not be listed.
        public let folderError: String?
    }

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")
    }

    public let directory: URL
    public let checker: ProcessChecking

    public init(directory: URL = SessionReader.defaultDirectory, checker: ProcessChecking = SystemProcessChecker()) {
        self.directory = directory
        self.checker = checker
    }

    public func read() -> Result {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch {
            return Result(sessions: [], unreadable: [], dead: [], folderError: "Can't read sessions")
        }
        var sessions: [Session] = []
        var unreadable: [String] = []
        var dead: [String] = []
        for name in names.sorted() where Self.isSessionFileName(name) {
            let url = directory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url), let s = Self.parse(data) else {
                unreadable.append(name); continue
            }
            guard let started = checker.startTime(of: s.pid), ProcStart.matches(s.procStart, actual: started) else {
                dead.append(name); continue
            }
            sessions.append(s)
        }
        return Result(sessions: Self.sorted(sessions), unreadable: unreadable, dead: dead, folderError: nil)
    }

    /// `<pid>.json` only (key files are `<pid>.<hash>.key` and are never read here).
    static func isSessionFileName(_ name: String) -> Bool {
        guard name.hasSuffix(".json") else { return false }
        let stem = name.dropLast(5)
        return !stem.isEmpty && stem.allSatisfy(\.isNumber)
    }

    /// Parses one session file; nil if required fields are missing. Unknown fields are ignored.
    public static func parse(_ data: Data) -> Session? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let pidNum = obj["pid"] as? NSNumber, let sessionId = obj["sessionId"] as? String,
              !sessionId.isEmpty, let cwd = obj["cwd"] as? String else { return nil }
        let raw = obj["status"] as? String
        let since = (obj["statusUpdatedAt"] as? NSNumber ?? obj["updatedAt"] as? NSNumber)
            .map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        let rawName = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (rawName?.isEmpty == false) ? rawName! : Session.projectFolder(forCwd: cwd)
        return Session(pid: pidNum.int32Value, sessionId: sessionId,
                       hostSessionId: obj["hostSessionId"] as? String,
                       name: name, cwd: cwd, status: SessionStatus(raw: raw), rawStatus: raw,
                       statusSince: since, procStart: obj["procStart"] as? String,
                       socketPath: obj["messagingSocketPath"] as? String,
                       entrypoint: obj["entrypoint"] as? String, kind: obj["kind"] as? String)
    }

    /// needs-you, working, idle; inside a group the most recent change first.
    public static func sorted(_ sessions: [Session]) -> [Session] {
        sessions.sorted { a, b in
            if a.status != b.status { return a.status < b.status }
            let ta = a.statusSince ?? .distantPast, tb = b.statusSince ?? .distantPast
            if ta != tb { return ta > tb }
            return a.sessionId < b.sessionId
        }
    }
}
