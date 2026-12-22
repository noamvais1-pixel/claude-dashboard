import Foundation
import Darwin

/// Sends a message to a live session over its messaging socket.
/// Right before sending it re-reads the session file and checks that the pid,
/// its start time and the session id are still the ones on the card, so a
/// message can never reach a different session that reused the pid.
public struct MessageSender: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        case sessionGone            // file missing or process gone
        case sessionChanged         // pid now belongs to another session / process
        case noSocket               // no usable socket for this session
        case noKey                  // no key file matching this process
        case connectFailed(String)
        case writeFailed(String)
        case emptyMessage
        case needsYou               // waiting on a prompt: answer it in Claude instead

        public var message: String {
            switch self {
            case .sessionGone: return "This session has ended."
            case .sessionChanged: return "This session changed; not sent."
            case .noSocket: return "This session can't take messages from outside."
            case .noKey: return "Couldn't find this session's key; not sent."
            case .connectFailed: return "Couldn't reach the session; not sent."
            case .writeFailed: return "Sending was cut off; it may not have arrived."
            case .emptyMessage: return "Type a message first."
            case .needsYou: return "This session is waiting for you in Claude; answer it there."
            }
        }
    }

    public let sessionsDirectory: URL
    public let checker: ProcessChecking

    public init(sessionsDirectory: URL = SessionReader.defaultDirectory, checker: ProcessChecking = SystemProcessChecker()) {
        self.sessionsDirectory = sessionsDirectory
        self.checker = checker
    }

    /// What is needed to send, after every check passed.
    public struct Target: Sendable, Equatable {
        public let socketPath: String
        public let token: String
    }

    /// The recheck. Pure file and process checks; no socket is touched.
    public func verify(_ card: Session) -> Result<Target, Failure> {
        let file = sessionsDirectory.appendingPathComponent("\(card.pid).json")
        guard let data = try? Data(contentsOf: file), let now = SessionReader.parse(data) else { return .failure(.sessionGone) }
        guard now.sessionId == card.sessionId, now.pid == card.pid,
              now.procStart != nil, now.procStart == card.procStart else { return .failure(.sessionChanged) }
        // Never type into a session that is waiting on a permission prompt or question.
        guard now.status != .needsYou else { return .failure(.needsYou) }
        guard let started = checker.startTime(of: card.pid) else { return .failure(.sessionGone) }
        guard ProcStart.matches(now.procStart, actual: started) else { return .failure(.sessionChanged) }
        guard let socket = now.socketPath, Self.isAllowedSocketPath(socket, pid: card.pid),
              socket.utf8.count < 104 else { return .failure(.noSocket) }
        guard let token = keyToken(pid: card.pid, procStart: now.procStart!) else { return .failure(.noKey) }
        return .success(Target(socketPath: socket, token: token))
    }

    /// Only Claude's own socket folder, named after this pid.
    static func isAllowedSocketPath(_ path: String, pid: Int32) -> Bool {
        let name = (path as NSString).lastPathComponent
        let folder = (path as NSString).deletingLastPathComponent
        let folderName = (folder as NSString).lastPathComponent
        let parent = (folder as NSString).deletingLastPathComponent
        guard name == "\(pid).sock", parent == "/tmp" || parent == "/private/tmp" else { return false }
        return folderName == "cc-socks" || (folderName.hasPrefix("cc-socks-") && folderName.dropFirst(9).allSatisfy(\.isNumber))
    }

    /// Reads only the peerToken from `<pid>.<hash>.key`, and only from a key whose procStart matches.
    func keyToken(pid: Int32, procStart: String) -> String? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: sessionsDirectory.path) else { return nil }
        for name in names where name.hasPrefix("\(pid).") && name.hasSuffix(".key") {
            guard let d = try? Data(contentsOf: sessionsDirectory.appendingPathComponent(name)),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let token = obj["peerToken"] as? String, !token.isEmpty else { continue }
            guard obj["procStart"] as? String == procStart else { continue }   // key must belong to this process
            return token
        }
        return nil
    }

    /// First line of every message, so the session knows the person typed it (Claude still
    /// labels it as coming from another session, and it never counts as an approval).
    public static func signature(name: String?) -> String {
        let first = name?.split(separator: " ").first.map(String.init) ?? ""
        return "From \(first.isEmpty ? "the user" : first), typed in Claude Dashboard:"
    }

    /// The Mac account's first name, e.g. "Dana" for "Dana Levi".
    public static var accountName: String { NSFullUserName() }

    public static func signed(_ text: String, name: String? = MessageSender.accountName) -> String {
        "\(signature(name: name))\n\(text)"
    }

    /// The two lines the session's inbox expects: an auth line, then a user message.
    public static func frames(token: String, text: String) -> Data {
        let auth: [String: Any] = ["type": "auth", "token": token]
        let msg: [String: Any] = ["type": "user", "message": ["role": "user", "content": text]]
        var out = Data()
        for obj in [auth, msg] {
            out.append(try! JSONSerialization.data(withJSONObject: obj))
            out.append(UInt8(ascii: "\n"))
        }
        return out
    }

    /// Rechecks, then sends. Returns nil when sent. Blocking; call off the main thread.
    public func send(_ text: String, to card: Session) -> Failure? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .emptyMessage }
        switch verify(card) {
        case .failure(let f): return f
        case .success(let target): return Self.write(Self.frames(token: target.token, text: Self.signed(trimmed)), to: target.socketPath)
        }
    }

    /// Returns nil when every byte was written.
    static func write(_ data: Data, to path: String) -> Failure? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .connectFailed("socket") }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return .noSocket }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) } }
        guard rc == 0 else { return .connectFailed(String(cString: strerror(errno))) }
        var sent = 0
        let ok = data.withUnsafeBytes { buf -> Bool in
            while sent < buf.count {
                let n = Darwin.write(fd, buf.baseAddress! + sent, buf.count - sent)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
        return ok ? nil : .writeFailed(String(cString: strerror(errno)))
    }
}
