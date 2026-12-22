import Foundation
import Testing
@testable import DashboardCore

/// Collects readings from the watcher's queue.
final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SessionReader.Result] = []
    func add(_ r: SessionReader.Result) { lock.lock(); items.append(r); lock.unlock() }
    var all: [SessionReader.Result] { lock.lock(); defer { lock.unlock() }; return items }

    /// Waits until `predicate` holds on the newest reading; returns seconds waited or nil on timeout.
    func wait(timeout: TimeInterval, _ predicate: (SessionReader.Result) -> Bool) async -> TimeInterval? {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if let last = all.last, predicate(last) { return Date().timeIntervalSince(start) }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return nil
    }
}

@Suite(.serialized) struct SessionWatcherTests {
    let start = Date(timeIntervalSince1970: 1_797_444_000)

    @Test func statusChangeInPlaceIsReportedWithinTwoSeconds() async throws {
        let dir = TempDir()
        let file = dir.url.appendingPathComponent("100.json")
        dir.write("100.json", sessionJSON(pid: 100, id: "a", status: "idle", start: start))
        let inbox = Inbox()
        let w = SessionWatcher(reader: SessionReader(directory: dir.url, checker: FakeProcesses(table: [100: start])),
                               handler: { inbox.add($0) })
        w.start()
        defer { w.stop() }
        #expect(await inbox.wait(timeout: 2) { $0.sessions.first?.status == .idle } != nil)

        // Rewrite the same file in place (no rename), like a status update.
        let h = try FileHandle(forWritingTo: file)
        let text = sessionJSON(pid: 100, id: "a", status: "busy", start: start)
        try h.truncate(atOffset: 0); try h.write(contentsOf: Data(text.utf8)); try h.close()

        let took = await inbox.wait(timeout: 2) { $0.sessions.first?.status == .working }
        #expect(took != nil, "status change not reported within 2 seconds")
    }

    @Test func newAndRemovedSessionsAreReported() async throws {
        let dir = TempDir()
        let inbox = Inbox()
        let procs = FakeProcesses(table: [7: start])
        let w = SessionWatcher(reader: SessionReader(directory: dir.url, checker: procs), handler: { inbox.add($0) })
        w.start()
        defer { w.stop() }
        #expect(await inbox.wait(timeout: 2) { $0.sessions.isEmpty } != nil)
        dir.write("7.json", sessionJSON(pid: 7, id: "new", status: "waiting", start: start))
        #expect(await inbox.wait(timeout: 2) { $0.sessions.map(\.sessionId) == ["new"] } != nil)
        try FileManager.default.removeItem(at: dir.url.appendingPathComponent("7.json"))
        #expect(await inbox.wait(timeout: 2) { $0.sessions.isEmpty } != nil)
    }

    @Test func unchangedFolderDoesNotRepeatReadings() async throws {
        let dir = TempDir()
        dir.write("100.json", sessionJSON(pid: 100, id: "a", status: "idle", start: start))
        let inbox = Inbox()
        let w = SessionWatcher(reader: SessionReader(directory: dir.url, checker: FakeProcesses(table: [100: start])),
                               interval: 0.2, handler: { inbox.add($0) })
        w.start()
        try await Task.sleep(nanoseconds: 1_200_000_000)
        w.stop()
        #expect(inbox.all.count == 1)
    }
}
