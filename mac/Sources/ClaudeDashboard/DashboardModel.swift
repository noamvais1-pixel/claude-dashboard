import AppKit
import Combine
import DashboardCore

/// Per-card chat state.
struct ChatState {
    var draft = ""
    var sending = false
    var note: String?          // "Sent", errors, "Opened in Claude"
    var noteIsError = false
    var sentAt: Date?
    var sentText: String?
    var reply: Reply?
    /// True while the widget is looking for the answer to the last message.
    var awaiting: Bool { sentAt != nil }
}

@MainActor
final class DashboardModel: ObservableObject {
    @Published private(set) var sessions: [Session] = []
    @Published private(set) var folderError: String?
    @Published private(set) var snapshots: [String: TranscriptReader.Snapshot] = [:]
    @Published var expanded = false
    @Published var idleOpen = false
    @Published var openCard: String?          // sessionId of the card showing its chat
    @Published var chats: [String: ChatState] = [:]
    @Published var now = Date()
    /// Open the list toward the left (set when the pill sits on the right half of the screen).
    @Published var growLeft = false
    private let transcriptCache = TranscriptCache()
    /// Measured height of the card list content (kept here, not in @State: the CLT-only
    /// macOS 27.3 SDK has no plugin for SwiftUI's @State macro).
    @Published var listHeight: CGFloat = 120
    /// Search box text.
    @Published var search = ""
    /// Pinned sessions (by `pinKey`), kept at the top even when idle. Saved between launches.
    @Published private(set) var pins: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "pins") ?? [])
    /// Sessions that finished in the last five minutes.
    @Published private(set) var justFinished: Set<String> = []
    /// True for a moment when a session starts needing you: the pill flashes (no sound).
    @Published private(set) var flashing = false
    private var changes = StatusChanges()

    var counts: SessionCounts { SessionCounts(sessions) }
    var groups: SessionGroups { SessionGroups(sessions) }

    private var watcher: SessionWatcher?
    private let transcripts = TranscriptReader()
    private let sender = MessageSender()
    private var ticker: Timer?
    private let work = DispatchQueue(label: "DashboardModel.work", qos: .userInitiated)

    func start() {
        let w = SessionWatcher { [weak self] result in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.apply(result) } }   // keeps readings in order
        }
        watcher = w
        w.start()
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func apply(_ r: SessionReader.Result) {
        folderError = r.folderError
        sessions = r.sessions
        let newlyWaiting = changes.update(r.sessions)
        updateFinished()
        if !newlyWaiting.isEmpty { flash() }
        refreshTranscripts()
    }

    private func updateFinished() {
        let f = changes.justFinished()
        if f != justFinished { justFinished = f }
    }

    func flash() {
        flashing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in self?.flashing = false }
    }

    private var tickCount = 0
    private func tick() {
        tickCount += 1
        updateFinished()
        if expanded { now = Date() }      // durations are only shown in the open list
        // Open: every 2 s. Closed: every 3 s, so the pill's "not shipped" count stays current.
        if tickCount % (expanded ? 2 : 3) == 0 { refreshTranscripts() }
        pollReplies()
    }

    /// Reads replies/asks for the cards that show them (active ones, and an open card).
    func refreshTranscripts() {
        let wanted = sessions.filter {
            $0.status != .idle || $0.sessionId == openCard || justFinished.contains($0.sessionId) || pins.contains($0.pinKey)
        }
        let reader = transcripts
        let cache = transcriptCache
        work.async {
            var out: [String: TranscriptReader.Snapshot] = [:]
            for s in wanted { if let snap = cache.read(reader, sessionId: s.sessionId, cwd: s.cwd) { out[s.sessionId] = snap } }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.snapshots.merge(out) { _, new in new }
            } }
        }
    }

    // MARK: Actions

    /// Red group: working or waiting sessions with something to merge, deploy, push or a pull
    /// request: their latest message says so, or the question they wait on asks for it.
    /// Idle sessions are never red.
    var unshipped: Set<String> {
        Set(sessions.filter { s in
            guard s.status != .idle, let snap = snapshots[s.sessionId] else { return false }
            if let r = snap.latestReply, Unshipped.says(r.text) { return true }
            if s.status == .needsYou, let a = snap.pendingAsk, Unshipped.asks(a.summary) { return true }
            return false
        }.map(\.sessionId))
    }

    /// Pill counts with the red group taken out of working and needs-you.
    var pillCounts: (working: Int, needsYou: Int, ship: Int) {
        let red = unshipped
        let w = sessions.filter { $0.status == .working && !red.contains($0.sessionId) }.count
        let n = sessions.filter { $0.status == .needsYou && !red.contains($0.sessionId) }.count
        return (w, n, red.count)
    }

    // MARK: Pins, search, sections

    func isPinned(_ s: Session) -> Bool { pins.contains(s.pinKey) }

    func togglePin(_ s: Session) {
        if pins.contains(s.pinKey) { pins.remove(s.pinKey) } else { pins.insert(s.pinKey) }
        UserDefaults.standard.set(Array(pins).sorted(), forKey: "pins")
        refreshTranscripts()
    }

    struct Sections {
        var pinned: [Session] = [], active: [Session] = [], finished: [Session] = [], idle: [Session] = []
        var isEmpty: Bool { pinned.isEmpty && active.isEmpty && finished.isEmpty && idle.isEmpty }
    }

    /// Pinned first (any status), then working/needs-you, then just finished, then idle.
    /// With a search, only matching sessions are shown.
    var sections: Sections {
        let list = SessionReader.sorted(sessions).filter { SessionSearch.matches($0, search) }
        var out = Sections()
        for s in list {
            if isPinned(s) { out.pinned.append(s) }
            else if s.status != .idle { out.active.append(s) }
            else if justFinished.contains(s.sessionId) { out.finished.append(s) }
            else { out.idle.append(s) }
        }
        return out
    }

    var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

    // MARK: New session

    var recentFolders: [String] { Array(NewSession.folders(from: sessions).prefix(8)) }

    func newSession(in folder: String) {
        if let url = NewSession.url(folder: folder), NSWorkspace.shared.open(url) { expanded = false }
    }

    func chooseFolderForNewSession() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Start session here"
        panel.message = "Choose a project folder for the new Claude session"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { newSession(in: url.path) }
    }

    // MARK: Quick replies

    func quickReply(_ text: String, to s: Session) {
        setDraft(text, for: s.sessionId)
        send(s)
    }

    func toggleExpanded() { expanded.toggle(); if expanded { now = Date(); refreshTranscripts() } }

    func close() { expanded = false }

    /// Esc: leave an open card first, then close the list.
    func back() {
        if openCard != nil { openCard = nil } else { expanded = false }
    }

    /// The session whose card is open (if it still exists).
    var openSession: Session? { openCard.flatMap { id in sessions.first { $0.sessionId == id } } }

    func pressCard(_ s: Session) {
        if s.status == .needsYou { openCard = nil; jump(to: s); return }
        openCard = s.sessionId
        if openCard != nil { refreshTranscripts() }
    }

    func jump(to s: Session) {
        var c = chats[s.sessionId] ?? ChatState()
        if let url = s.jumpURL, NSWorkspace.shared.open(url) {
            c.note = "Opened in Claude"
        } else if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
            c.note = "Opened Claude (this session has no direct link)"
        } else {
            c.note = "Couldn't open Claude"; c.noteIsError = true
        }
        c.noteIsError = c.note == "Couldn't open Claude"
        chats[s.sessionId] = c
    }

    func send(_ s: Session) {
        var c = chats[s.sessionId] ?? ChatState()
        let text = c.draft
        guard !c.sending, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard s.status != .needsYou else {
            c.note = MessageSender.Failure.needsYou.message; c.noteIsError = true; chats[s.sessionId] = c; return
        }
        c.sending = true; c.note = "Sending…"; c.noteIsError = false
        chats[s.sessionId] = c
        let sender = self.sender
        let sentAt = Date()
        work.async {
            let failure = sender.send(text, to: s)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                var c = self.chats[s.sessionId] ?? ChatState()
                c.sending = false
                if let failure {
                    c.note = failure.message + " Open it in Claude instead?"
                    c.noteIsError = true
                } else {
                    c.draft = ""
                    c.note = "Sent · waiting for the reply…"
                    c.noteIsError = false
                    c.sentAt = sentAt
                    c.sentText = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    c.reply = nil
                }
                self.chats[s.sessionId] = c
            } }
        }
    }

    /// After a send, look for the answer to that message (and only that message).
    /// Stops once the session has answered and gone quiet, or after 30 minutes.
    private func pollReplies() {
        let pending = chats.filter { $0.value.awaiting }
        guard !pending.isEmpty else { return }
        let reader = transcripts
        let byId = Dictionary(uniqueKeysWithValues: sessions.map { ($0.sessionId, $0) })
        work.async {
            var found: [String: Reply] = [:]
            for (id, chat) in pending {
                guard let s = byId[id], let at = chat.sentAt, let text = chat.sentText,
                      let r = reader.reply(to: text, sessionId: id, cwd: s.cwd, sentAt: at) else { continue }
                found[id] = r
            }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                for (id, chat) in pending {
                    guard var c = self.chats[id], c.sentAt == chat.sentAt else { continue }
                    let session = self.sessions.first { $0.sessionId == id }
                    let busy = session?.status == .working
                    if let r = found[id] { c.reply = r; c.note = busy ? "Replying…" : "Reply" }
                    let tooOld = Date().timeIntervalSince(c.sentAt ?? Date()) > 1800
                    if session == nil { c.note = "This session has ended."; c.sentAt = nil }
                    else if (found[id] != nil && !busy) || tooOld { c.sentAt = nil }   // done: stop polling
                    self.chats[id] = c
                }
            } }
        }
    }

    /// The real sessions and their transcripts, read once (for `--snapshot --real`).
    func loadReal() {
        let r = SessionReader().read()
        folderError = r.folderError
        sessions = r.sessions
        for s in sessions where s.status != .idle {
            if let snap = transcripts.read(sessionId: s.sessionId, cwd: s.cwd) { snapshots[s.sessionId] = snap }
        }
        expanded = true
        idleOpen = true
        now = Date()
    }

    /// Fixed sample data for layout snapshots (`--snapshot`). Never used by the live widget.
    func loadDemo(now: Date) {
        func mk(_ pid: Int32, _ id: String, _ name: String, _ cwd: String, _ st: SessionStatus, _ ago: Double) -> Session {
            Session(pid: pid, sessionId: id, hostSessionId: "local_demo", name: name, cwd: cwd, status: st, statusSince: now.addingTimeInterval(-ago))
        }
        sessions = SessionReader.sorted([
            mk(1, "n1", "Fix the checkout page", "/Users/m/Code/bakery-shop", .needsYou, 95),
            mk(2, "w1", "Add dark mode", "/Users/m/Code/notes-app/.worktrees/dark-mode", .working, 1260),
            mk(3, "w2", "Sort the photo archive", "/Users/m/Documents/photos", .working, 300),
            mk(4, "w3", "Weather widget", "/Users/m/Code/weather", .working, 42),
            mk(5, "i1", "Plan a trip to Lisbon", "/x/Application Support/Claude/scratch-workspaces/a/b/c", .idle, 7200),
            mk(6, "i2", "Fix the login bug", "/Users/m/Code/todo-api", .idle, 90000),
        ])
        snapshots = [
            "n1": .init(latestReply: nil, pendingAsk: PendingAsk(tool: "Bash", summary: "Run: npm install stripe")),
            "w1": .init(latestReply: Reply(text: "Step 7 done and tested; committed on the branch, not merged yet.", at: now), pendingAsk: nil),
            "w2": .init(latestReply: Reply(text: "Sorted 214 photos into 9 folders; 3 need a decision.", at: now), pendingAsk: nil),
        ]
        pins = ["p1"]
        justFinished = ["f1"]
        sessions = SessionReader.sorted(sessions + [
            Session(pid: 7, sessionId: "f1", hostSessionId: "local_demo", name: "Write the release notes", cwd: "/Users/m/Code/weather", status: .idle, statusSince: now.addingTimeInterval(-70)),
            Session(pid: 8, sessionId: "p1", hostSessionId: "p1", name: "Weekly report", cwd: "/Users/m/Documents/reports", status: .idle, statusSince: now.addingTimeInterval(-5400)),
        ])
        snapshots["f1"] = .init(latestReply: Reply(text: "Release notes written and saved as RELEASE.md.", at: now), pendingAsk: nil)
        snapshots["p1"] = .init(latestReply: Reply(text: "This week's report is ready in reports/week-51.pdf.", at: now), pendingAsk: nil)
        expanded = true
        idleOpen = true
        openCard = "w3"
        chats["w3"] = ChatState(draft: "", sending: false, note: "Sent · waiting for the reply…", noteIsError: false, sentAt: now, reply: Reply(text: "Done: the forecast now refreshes every 10 minutes.", at: now))
        self.now = now
    }

    func binding(for id: String) -> ChatState { chats[id] ?? ChatState() }
    func setDraft(_ text: String, for id: String) {
        var c = chats[id] ?? ChatState(); c.draft = text; chats[id] = c
    }
}


/// Re-reads a transcript only when its size or modification time changed. Used only on `work`.
final class TranscriptCache: @unchecked Sendable {
    private var entries: [String: (mtime: Date, size: Int, snap: TranscriptReader.Snapshot)] = [:]
    func read(_ reader: TranscriptReader, sessionId: String, cwd: String) -> TranscriptReader.Snapshot? {
        guard let url = reader.transcriptURL(sessionId: sessionId, cwd: cwd),
              let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let m = a[.modificationDate] as? Date, let size = (a[.size] as? NSNumber)?.intValue
        else { return reader.read(sessionId: sessionId, cwd: cwd) }
        if let e = entries[sessionId], e.mtime == m, e.size == size { return e.snap }
        guard let snap = reader.read(sessionId: sessionId, cwd: cwd) else { return nil }
        entries[sessionId] = (m, size, snap)
        return snap
    }
}
