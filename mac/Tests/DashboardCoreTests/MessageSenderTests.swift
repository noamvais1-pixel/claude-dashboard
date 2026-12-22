import Foundation
import Darwin
import Testing
@testable import DashboardCore

@Suite struct MessageSenderTests {
    let start = Date(timeIntervalSince1970: 1_797_444_000)

    func card(pid: Int32 = 100, id: String = "a") -> Session {
        SessionReader.parse(Data(sessionJSON(pid: pid, id: id, status: "idle", start: start).utf8))!
    }

    func setUp(_ dir: TempDir, keyStart: Date? = nil) {
        dir.write("100.json", sessionJSON(pid: 100, id: "a", status: "idle", start: start))
        dir.write("100.abc123.key", #"{"peerToken":"tok-1","procStart":"\#(utc.string(from: keyStart ?? start))","pidDomain":"darwin"}"#)
    }

    @Test func verifyPassesForTheSameSession() {
        let dir = TempDir(); setUp(dir)
        let s = MessageSender(sessionsDirectory: dir.url, checker: FakeProcesses(table: [100: start]))
        #expect(s.verify(card()) == .success(.init(socketPath: "/tmp/cc-socks/100.sock", token: "tok-1")))
    }

    @Test func refusesWhenTheSessionIdChanged() {
        let dir = TempDir(); setUp(dir)
        dir.write("100.json", sessionJSON(pid: 100, id: "other", status: "idle", start: start))
        let s = MessageSender(sessionsDirectory: dir.url, checker: FakeProcesses(table: [100: start]))
        #expect(s.verify(card()) == .failure(.sessionChanged))
    }

    @Test func refusesWhenTheProcessIsGone() {
        let dir = TempDir(); setUp(dir)
        let s = MessageSender(sessionsDirectory: dir.url, checker: FakeProcesses(table: [:]))
        #expect(s.verify(card()) == .failure(.sessionGone))
    }

    @Test func refusesWhenThePidWasReused() {
        let dir = TempDir(); setUp(dir)
        let s = MessageSender(sessionsDirectory: dir.url, checker: FakeProcesses(table: [100: start.addingTimeInterval(500)]))
        #expect(s.verify(card()) == .failure(.sessionChanged))
    }

    @Test func refusesWhenTheFileIsGone() {
        let dir = TempDir()
        let s = MessageSender(sessionsDirectory: dir.url, checker: FakeProcesses(table: [100: start]))
        #expect(s.verify(card()) == .failure(.sessionGone))
    }

    @Test func refusesAStaleKeyFromAnEarlierProcess() {
        let dir = TempDir(); setUp(dir, keyStart: start.addingTimeInterval(-9999))
        let s = MessageSender(sessionsDirectory: dir.url, checker: FakeProcesses(table: [100: start]))
        #expect(s.verify(card()) == .failure(.noKey))
    }

    @Test func refusesASessionThatNowNeedsYou() {
        let dir = TempDir(); setUp(dir)
        dir.write("100.json", sessionJSON(pid: 100, id: "a", status: "waiting", start: start))
        let s = MessageSender(sessionsDirectory: dir.url, checker: FakeProcesses(table: [100: start]))
        #expect(s.verify(card()) == .failure(.needsYou))
    }

    @Test func refusesAKeyWithoutProcStart() {
        let dir = TempDir(); setUp(dir)
        dir.write("100.abc123.key", #"{"peerToken":"tok-1","pidDomain":"darwin"}"#)
        let s = MessageSender(sessionsDirectory: dir.url, checker: FakeProcesses(table: [100: start]))
        #expect(s.verify(card()) == .failure(.noKey))
    }

    @Test func refusesSocketOutsideClaudesFolder() {
        #expect(MessageSender.isAllowedSocketPath("/tmp/cc-socks/100.sock", pid: 100))
        #expect(MessageSender.isAllowedSocketPath("/private/tmp/cc-socks-501/100.sock", pid: 100))
        #expect(!MessageSender.isAllowedSocketPath("/tmp/cc-socks/101.sock", pid: 100))
        #expect(!MessageSender.isAllowedSocketPath("/Users/x/evil/100.sock", pid: 100))
        #expect(!MessageSender.isAllowedSocketPath("/tmp/cc-socks-x/100.sock", pid: 100))
    }

    @Test func refusesEmptyMessageBeforeAnyCheck() {
        let s = MessageSender(sessionsDirectory: URL(fileURLWithPath: "/nonexistent"), checker: FakeProcesses(table: [:]))
        #expect(s.send("  \n ", to: card()) == .emptyMessage)
    }

    @Test func messagesStartWithTheSendersFirstName() {
        #expect(MessageSender.signed("hi", name: "Dana Levi") == "From Dana, typed in Claude Dashboard:\nhi")
        #expect(MessageSender.signed("hi", name: "") == "From the user, typed in Claude Dashboard:\nhi")
    }

    @Test func framesAreAuthThenUserLine() throws {
        let data = MessageSender.frames(token: "T", text: "hi \"there\"\nline2")
        let lines = String(data: data, encoding: .utf8)!.split(separator: "\n")
        #expect(lines.count == 2)
        let a = try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as! [String: Any]
        let u = try JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as! [String: Any]
        #expect(a["type"] as? String == "auth" && a["token"] as? String == "T")
        #expect(u["type"] as? String == "user")
        let m = u["message"] as! [String: Any]
        #expect(m["role"] as? String == "user" && m["content"] as? String == "hi \"there\"\nline2")
    }

    @Test func writesBothLinesToARealSocket() throws {
        let path = "/tmp/dash-test-\(getpid())-\(Int.random(in: 0..<1_000_000)).sock"
        unlink(path)
        let server = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(server); unlink(path) }
        var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in let b = Array(path.utf8); raw.copyBytes(from: b); raw[b.count] = 0 }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        #expect(withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, len) } } == 0)
        #expect(listen(server, 1) == 0)

        let payload = MessageSender.frames(token: "T", text: "hello")
        #expect(MessageSender.write(payload, to: path) == nil)
        let client = accept(server, nil, nil)
        defer { close(client) }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = read(client, &buf, buf.count)
        #expect(Data(buf[0..<max(0, n)]) == payload)
    }

    @Test func connectFailureIsReported() {
        if case .connectFailed? = MessageSender.write(Data("x".utf8), to: "/tmp/dash-no-such-\(UUID().uuidString.prefix(8)).sock") {} else {
            Issue.record("expected connectFailed")
        }
    }
}
