import Foundation
import Testing
@testable import DashboardCore

struct ExtrasTests {
    func s(_ id: String, _ st: SessionStatus, name: String = "Session", cwd: String = "/Users/x/Code/app", ago: Double = 0, host: String? = nil) -> Session {
        Session(pid: 1, sessionId: id, hostSessionId: host, name: name, cwd: cwd, status: st, statusSince: Date(timeIntervalSince1970: 1_000_000 - ago))
    }

    @Test func noFlashOnTheFirstReading() {
        var c = StatusChanges()
        #expect(c.update([s("a", .needsYou)]).isEmpty)
    }

    @Test func flashesWhenASessionStartsWaiting() {
        var c = StatusChanges()
        c.update([s("a", .working), s("b", .needsYou)])
        #expect(c.update([s("a", .needsYou), s("b", .needsYou)]) == ["a"])   // b was already waiting
        #expect(c.update([s("a", .needsYou), s("b", .needsYou)]).isEmpty)
    }

    @Test func justFinishedLastsFiveMinutes() {
        var c = StatusChanges()
        let t = Date(timeIntervalSince1970: 2_000_000)
        c.update([s("a", .working), s("b", .idle)], now: t)
        c.update([s("a", .idle), s("b", .idle)], now: t)
        #expect(c.justFinished(now: t.addingTimeInterval(60)) == ["a"])      // b was idle all along
        #expect(c.justFinished(now: t.addingTimeInterval(301)).isEmpty)
    }

    @Test func justFinishedClearsWhenItStartsAgain() {
        var c = StatusChanges()
        let t = Date(timeIntervalSince1970: 2_000_000)
        c.update([s("a", .working)], now: t)
        c.update([s("a", .idle)], now: t)
        c.update([s("a", .working)], now: t.addingTimeInterval(10))
        #expect(c.justFinished(now: t.addingTimeInterval(20)).isEmpty)
    }

    @Test func searchMatchesNameOrFolder() {
        let a = s("a", .idle, name: "Fix the Login bug", cwd: "/Users/x/Code/todo-api")
        #expect(SessionSearch.matches(a, "login"))
        #expect(SessionSearch.matches(a, "todo"))
        #expect(SessionSearch.matches(a, "todo login"))
        #expect(!SessionSearch.matches(a, "weather"))
        #expect(SessionSearch.matches(a, "  "))
        #expect(SessionSearch.matches(s("b", .idle, name: "Café menu"), "cafe"))
    }

    @Test func pinKeyPrefersTheDesktopId() {
        #expect(s("a", .idle, host: "local_123").pinKey == "local_123")
        #expect(s("a", .idle).pinKey == "a")
    }

    @Test func newSessionFoldersAreProjectsNewestFirst() {
        let list = [
            s("a", .idle, cwd: "/Users/x/Code/app/.claude/worktrees/fix-1", ago: 100),
            s("b", .idle, cwd: "/Users/x/Code/web", ago: 10),
            s("c", .idle, cwd: "/Users/x/Code/app", ago: 50),
            s("d", .idle, cwd: "/Users/x/Library/Application Support/Claude/scratch-workspaces/a/b", ago: 1),
        ]
        #expect(NewSession.folders(from: list) == ["/Users/x/Code/web", "/Users/x/Code/app"])
    }

    @Test func newSessionLinkEncodesTheFolder() {
        #expect(NewSession.url(folder: "/Users/x/My Proj")?.absoluteString == "claude://code/new?folder=%2FUsers%2Fx%2FMy%20Proj")
        #expect(NewSession.url(folder: "relative/path") == nil)
    }

    @Test func quickRepliesAreTheFourAgreedOnes() {
        #expect(QuickReplies.all == ["Continue", "Yes, go ahead", "Commit it", "Merge it"])
    }
}
