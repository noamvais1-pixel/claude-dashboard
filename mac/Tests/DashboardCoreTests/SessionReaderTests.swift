import Foundation
import Testing
@testable import DashboardCore

@Suite struct SessionReaderTests {
    let start = Date(timeIntervalSince1970: 1_797_444_000)

    @Test func readsLiveSessionsAndDropsDeadAndBroken() {
        let dir = TempDir()
        dir.write("100.json", sessionJSON(pid: 100, id: "a", status: "busy", start: start, name: "Alpha"))
        dir.write("200.json", sessionJSON(pid: 200, id: "b", status: "idle", start: start))
        // Dead: no such process.
        dir.write("300.json", sessionJSON(pid: 300, id: "c", status: "busy", start: start))
        // Pid reused by another process that started later.
        dir.write("400.json", sessionJSON(pid: 400, id: "d", status: "waiting", start: start))
        // Broken file.
        dir.write("500.json", "{ not json")
        // Missing required field.
        dir.write("600.json", #"{"pid": 600, "cwd": "/x"}"#)
        // Key files and other files are not session files.
        dir.write("100.abcdef.key", #"{"peerToken":"secret"}"#)
        dir.write("notes.json", "{}")

        let procs = FakeProcesses(table: [100: start, 200: start.addingTimeInterval(1), 400: start.addingTimeInterval(3600), 600: start])
        let r = SessionReader(directory: dir.url, checker: procs).read()

        #expect(r.sessions.map(\.sessionId) == ["a", "b"])
        #expect(r.dead.sorted() == ["300.json", "400.json"])
        #expect(r.unreadable.sorted() == ["500.json", "600.json"])
        #expect(r.folderError == nil)
        let a = r.sessions[0]
        #expect(a.name == "Alpha" && a.status == .working && a.pid == 100)
        #expect(a.socketPath == "/tmp/cc-socks/100.sock")
    }

    @Test func missingFolderIsReportedNotEmpty() {
        let r = SessionReader(directory: URL(fileURLWithPath: "/nonexistent-\(UUID())"), checker: FakeProcesses(table: [:])).read()
        #expect(r.folderError != nil)
        #expect(r.sessions.isEmpty)
    }

    @Test func sortsNeedsYouThenWorkingThenIdleNewestFirst() {
        let dir = TempDir()
        dir.write("1.json", sessionJSON(pid: 1, id: "idle-old", status: "idle", start: start, updatedMs: 1000))
        dir.write("2.json", sessionJSON(pid: 2, id: "busy", status: "busy", start: start, updatedMs: 2000))
        dir.write("3.json", sessionJSON(pid: 3, id: "wait", status: "waiting", start: start, updatedMs: 500))
        dir.write("4.json", sessionJSON(pid: 4, id: "idle-new", status: "idle", start: start, updatedMs: 3000))
        dir.write("5.json", sessionJSON(pid: 5, id: "weird", status: "something-new", start: start, updatedMs: 1500))
        let procs = FakeProcesses(table: [1: start, 2: start, 3: start, 4: start, 5: start])
        let r = SessionReader(directory: dir.url, checker: procs).read()
        #expect(r.sessions.map(\.sessionId) == ["wait", "busy", "idle-new", "weird", "idle-old"])
    }

    @Test func statusMapping() {
        #expect(SessionStatus(raw: "busy") == .working)
        #expect(SessionStatus(raw: "waiting") == .needsYou)
        #expect(SessionStatus(raw: "idle") == .idle)
        #expect(SessionStatus(raw: nil) == .idle)
    }

    @Test func projectFolderSkipsWorktreeName() {
        #expect(Session.projectFolder(forCwd: "/Users/m/Desktop/פרויקט חדש/.claude/worktrees/seo-improvements-d44d9c") == "פרויקט חדש")
        #expect(Session.projectFolder(forCwd: "/Users/m/Desktop/Claude Dashboard/.worktrees/dashboard") == "Claude Dashboard")
        #expect(Session.projectFolder(forCwd: "/Users/m/Desktop/Bakery") == "Bakery")
        #expect(Session.projectFolder(forCwd: "/Users/m/Library/Application Support/Claude/scratch-workspaces/a/b/scratch-2026") == "Chat")
    }

    @Test func nameFallsBackToProjectFolder() {
        let s = SessionReader.parse(Data(sessionJSON(pid: 1, id: "x", status: "idle", start: start, name: "  ", cwd: "/a/Proj/.claude/worktrees/w").utf8))
        #expect(s?.name == "Proj")
    }

    @Test func procStartIsUTCAndToleratesPadding() {
        let d = ProcStart.parse("Wed Dec 16 18:06:54 2026")
        #expect(d == Date(timeIntervalSince1970: 1_797_444_414))
        #expect(ProcStart.parse("Sat Jan  3 01:02:03 2026") != nil)
        #expect(ProcStart.matches("Wed Dec 16 18:06:54 2026", actual: Date(timeIntervalSince1970: 1_797_444_415)))
        #expect(!ProcStart.matches("Wed Dec 16 18:06:54 2026", actual: Date(timeIntervalSince1970: 1_797_444_514)))
        #expect(!ProcStart.matches(nil, actual: Date()))
    }

    @Test func realProcessCheckerSeesThisProcess() {
        let me = ProcessInfo.processInfo.processIdentifier
        let started = SystemProcessChecker().startTime(of: me)
        #expect(started != nil)
        #expect(abs(started!.timeIntervalSinceNow) < 600)
        #expect(SystemProcessChecker().startTime(of: 999_999) == nil)
    }

    @Test func jumpURL() {
        let s = Session(pid: 1, sessionId: "x", hostSessionId: "local_9b882ac7-0dd2", name: "n", cwd: "/", status: .idle)
        #expect(s.jumpURL?.absoluteString == "claude://code/continue?session=local_9b882ac7-0dd2")
        let bad = Session(pid: 1, sessionId: "x", hostSessionId: "local_x&evil=1", name: "n", cwd: "/", status: .idle)
        #expect(bad.jumpURL == nil)
        let none = Session(pid: 1, sessionId: "x", name: "n", cwd: "/", status: .idle)
        #expect(none.jumpURL == nil)
    }
}

@Suite struct CountsAndGroupsTests {
    func s(_ id: String, _ st: SessionStatus, _ t: Double = 0) -> Session {
        Session(pid: 1, sessionId: id, name: id, cwd: "/", status: st, statusSince: Date(timeIntervalSince1970: t))
    }

    @Test func pillText() {
        #expect(SessionCounts([s("a", .working), s("b", .working), s("c", .working), s("d", .needsYou), s("e", .idle)]).pillText == "3 working · 1 needs you")
        #expect(SessionCounts([s("a", .needsYou)]).pillText == "1 needs you")
        #expect(SessionCounts([s("a", .idle), s("b", .idle)]).pillText == "2 idle")
        #expect(SessionCounts([]).pillText == "No sessions")
        #expect(SessionCounts([s("a", .working), s("e", .idle)]) == SessionCounts(needsYou: 0, working: 1, idle: 1))
    }

    @Test func grouping() {
        let g = SessionGroups([s("i1", .idle, 5), s("w1", .working, 1), s("n1", .needsYou, 2), s("w2", .working, 9), s("i2", .idle, 7)])
        #expect(g.needsYou.map(\.id) == ["n1"])
        #expect(g.working.map(\.id) == ["w2", "w1"])
        #expect(g.active.map(\.id) == ["n1", "w2", "w1"])
        #expect(g.idle.map(\.id) == ["i2", "i1"])
        #expect(g.idleRowTitle == "Idle (2)")
    }

    @Test func durations() {
        #expect(Session.durationText(seconds: 42) == "42s")
        #expect(Session.durationText(seconds: 600) == "10m")
        #expect(Session.durationText(seconds: 7500) == "2h 5m")
        #expect(Session.durationText(seconds: 7200) == "2h")
        #expect(Session.durationText(seconds: 200_000) == "2d")
        #expect(Session.durationText(seconds: -5) == "0s")
    }
}
