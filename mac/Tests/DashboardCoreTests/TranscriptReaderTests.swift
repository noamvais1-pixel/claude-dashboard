import Foundation
import Testing
@testable import DashboardCore

private func line(_ obj: [String: Any]) -> String {
    String(data: try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]), encoding: .utf8)!
}

/// A sample transcript in the shape of a real one (extra entry types included).
private func sampleTranscript(waiting: Bool) -> String {
    var lines = [
        line(["type": "custom-title", "customTitle": "x", "sessionId": "s1"]),
        line(["type": "user", "isSidechain": false, "timestamp": "2026-12-17T20:00:00.000Z",
              "message": ["role": "user", "content": "do the thing"]]),
        line(["type": "assistant", "isSidechain": false, "timestamp": "2026-12-17T20:00:05.000Z",
              "message": ["role": "assistant", "content": [["type": "thinking", "thinking": "hmm"],
                                                          ["type": "text", "text": "First answer"]]]]),
        line(["type": "assistant", "isSidechain": false, "timestamp": "2026-12-17T20:00:06.000Z",
              "message": ["role": "assistant", "content": [["type": "tool_use", "id": "t1", "name": "Read", "input": ["file_path": "/a"]]]]]),
        line(["type": "user", "isSidechain": false, "timestamp": "2026-12-17T20:00:07.000Z",
              "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": "ok"]]]]),
        // A subagent line must be ignored.
        line(["type": "assistant", "isSidechain": true, "timestamp": "2026-12-17T20:00:08.000Z",
              "message": ["role": "assistant", "content": [["type": "text", "text": "subagent chatter"]]]]),
        line(["type": "assistant", "isSidechain": false, "timestamp": "2026-12-17T20:00:09.123Z",
              "message": ["role": "assistant", "content": [["type": "text", "text": "  Latest answer\n"]]]]),
        "{ broken line",
        line(["type": "api-request", "sessionId": "s1"]),
    ]
    if waiting {
        lines.append(line(["type": "assistant", "isSidechain": false, "timestamp": "2026-12-17T20:00:10.000Z",
                           "message": ["role": "assistant", "content": [["type": "tool_use", "id": "t2", "name": "Bash",
                                                                         "input": ["command": "rm -rf build", "description": "Delete the build folder"]]]]]))
    }
    return lines.joined(separator: "\n") + "\n"
}

@Suite struct TranscriptReaderTests {
    @Test func latestReplyIgnoresSidechainAndToolLines() {
        let snap = TranscriptReader.parse(Data(sampleTranscript(waiting: false).utf8))
        #expect(snap.latestReply?.text == "Latest answer")
        #expect(snap.latestReply?.at == TranscriptReader.isoFrac.date(from: "2026-12-17T20:00:09.123Z"))
        #expect(snap.pendingAsk == nil)
    }

    @Test func waitingSessionShowsWhatItAsks() {
        let snap = TranscriptReader.parse(Data(sampleTranscript(waiting: true).utf8))
        #expect(snap.pendingAsk == PendingAsk(tool: "Bash", summary: "Run: Delete the build folder"))
        #expect(snap.latestReply?.text == "Latest answer")
    }

    @Test func askUserQuestionShowsTheQuestion() {
        let s = TranscriptReader.describe(tool: "AskUserQuestion", input: ["questions": [["question": "Which colour?\nPick one"]]])
        #expect(s == "Which colour? Pick one")
        #expect(TranscriptReader.describe(tool: "Edit", input: ["file_path": "/a/b/Main.swift"]) == "Edit Main.swift")
        #expect(TranscriptReader.describe(tool: "mcp__x__y", input: ["q": "hello"]) == "Use mcp__x__y: hello")
    }

    @Test func folderNameEncoding() {
        #expect(TranscriptReader.folderName(forCwd: "/Users/dana/Desktop/Claude Dashboard") == "-Users-dana-Desktop-Claude-Dashboard")
        #expect(TranscriptReader.folderName(forCwd: "/Users/dana/Desktop/פרויקט חדש AI") == "-Users-dana-Desktop------------AI")
        #expect(TranscriptReader.folderName(forCwd: "/a/.claude/worktrees/x_y") == "-a--claude-worktrees-x-y")
    }

    @Test func findsFileDirectlyOrByIdAndReadsTail() throws {
        let root = TempDir()
        let cwd = "/Users/x/My Proj"
        let folder = root.url.appendingPathComponent(TranscriptReader.folderName(forCwd: cwd))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try sampleTranscript(waiting: true).write(to: folder.appendingPathComponent("s1.jsonl"), atomically: true, encoding: .utf8)
        let other = root.url.appendingPathComponent("-shortened-name")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        // Long padding before the real lines: only the tail is read.
        let padding = String(repeating: line(["type": "api-request", "pad": String(repeating: "x", count: 500)]) + "\n", count: 50)
        try (padding + sampleTranscript(waiting: false)).write(to: other.appendingPathComponent("s2.jsonl"), atomically: true, encoding: .utf8)

        let reader = TranscriptReader(projectsDirectory: root.url, tailBytes: 4000)
        #expect(reader.read(sessionId: "s1", cwd: cwd)?.pendingAsk?.tool == "Bash")
        #expect(reader.read(sessionId: "s2", cwd: "/elsewhere")?.latestReply?.text == "Latest answer")
        #expect(reader.read(sessionId: "missing", cwd: cwd) == nil)
        #expect(reader.read(sessionId: "../etc", cwd: cwd) == nil)
        let after = TranscriptReader.isoFrac.date(from: "2026-12-17T20:00:09.000Z")!
        #expect(reader.reply(sessionId: "s2", cwd: "/elsewhere", after: after)?.text == "Latest answer")
        #expect(reader.reply(sessionId: "s2", cwd: "/elsewhere", after: after.addingTimeInterval(5)) == nil)
    }
}


@Suite struct ReplyToSentMessageTests {
    func l(_ obj: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
    }
    func assistant(_ text: String, _ ts: String) -> String {
        l(["type": "assistant", "timestamp": ts, "message": ["role": "assistant", "content": [["type": "text", "text": text]]]])
    }
    let sentAt = TranscriptReader.isoFrac.date(from: "2026-12-18T10:00:00.000Z")!

    @Test func ignoresTextWrittenBeforeTheMessageArrived() {
        // A working session keeps writing its current task after the send; the peer message is queued.
        let lines = [
            assistant("old task answer", "2026-12-18T09:59:00.000Z"),
            assistant("still working on the task", "2026-12-18T10:00:05.000Z"),
        ]
        let data = Data(lines.joined(separator: "\n").utf8)
        #expect(TranscriptReader.reply(to: "reply with PONG", in: data, sentAt: sentAt) == nil)
    }

    @Test func returnsTheAnswerAfterThePeerLine() {
        let lines = [
            assistant("still working on the task", "2026-12-18T10:00:05.000Z"),
            l(["type": "user", "isMeta": true, "timestamp": "2026-12-18T10:00:30.000Z",
               "message": ["role": "user", "content": "Another Claude session sent a message:\nreply with PONG\n\nThis came from another Claude session"]]),
            assistant("PONG", "2026-12-18T10:00:32.000Z"),
        ]
        let data = Data(lines.joined(separator: "\n").utf8)
        #expect(TranscriptReader.reply(to: "reply with PONG", in: data, sentAt: sentAt)?.text == "PONG")
    }

    @Test func anEarlierIdenticalMessageDoesNotCount() {
        let lines = [
            l(["type": "user", "timestamp": "2026-12-18T09:00:00.000Z", "message": ["role": "user", "content": "reply with PONG"]]),
            assistant("PONG from an hour ago", "2026-12-18T09:00:02.000Z"),
        ]
        let data = Data(lines.joined(separator: "\n").utf8)
        #expect(TranscriptReader.reply(to: "reply with PONG", in: data, sentAt: sentAt) == nil)
    }
}
