import AppKit
import SwiftUI
import DashboardCore

enum Palette {
    static let green = Color(red: 0.20, green: 0.84, blue: 0.42)
    static let orange = Color(red: 1.00, green: 0.60, blue: 0.08)
    static let grey = Color(white: 0.58)
    static let red = Color(red: 1.00, green: 0.27, blue: 0.27)
    static let blue = Color(red: 0.35, green: 0.68, blue: 1.00)     // "just finished"
    static func color(_ s: SessionStatus) -> Color {
        switch s { case .needsYou: return orange; case .working: return green; case .idle: return grey }
    }
}

/// True only when rendering PNG snapshots, which can't draw AppKit views or scroll views.
private struct SnapshotModeKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var snapshotMode: Bool { get { self[SnapshotModeKey.self] } set { self[SnapshotModeKey.self] = newValue } }
}

/// Dark frosted glass behind the content (a flat dark fill in snapshots).
struct Glass: View {
    @Environment(\.snapshotMode) private var snapshot
    var body: some View {
        if snapshot { Color(red: 0.09, green: 0.09, blue: 0.11).opacity(0.94) } else { GlassEffect() }
    }
}

/// Scrolls, except in snapshots.
struct MaybeScroll<Content: View>: View {
    @Environment(\.snapshotMode) private var snapshot
    @ViewBuilder let content: () -> Content
    var body: some View {
        if snapshot { content() } else { ScrollView { content() } }
    }
}

struct GlassEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.appearance = NSAppearance(named: .darkAqua)
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct Dot: View {
    let color: Color
    var size: CGFloat = 9
    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
            .shadow(color: color.opacity(0.7), radius: 3)
    }
}

// MARK: - Pill

struct PillView: View {
    @ObservedObject var model: DashboardModel
    let onDrag: (CGSize, Bool) -> Void   // translation, ended

    var body: some View {
        let c = model.counts
        let p = model.pillCounts
        HStack(spacing: 10) {
            if model.folderError != nil {
                Dot(color: Palette.grey); Text("Can't read sessions")
            } else if p.working == 0 && p.needsYou == 0 && p.ship == 0 && model.justFinished.isEmpty {
                Dot(color: Palette.grey); Text(c.pillText).foregroundStyle(.white.opacity(0.75))
            } else {
                let parts: [(Color, String)] = [
                    (Palette.green, p.working > 0 ? "\(p.working) working" : ""),
                    (Palette.orange, p.needsYou > 0 ? "\(p.needsYou) needs you" : ""),
                    (Palette.red, p.ship > 0 ? "\(p.ship) to ship" : ""),
                    (Palette.blue, model.justFinished.isEmpty ? "" : "\(model.justFinished.count) just finished"),
                ].filter { !$0.1.isEmpty }
                ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                    if i > 0 { Text("·").foregroundStyle(.white.opacity(0.5)) }
                    segment(part.0, part.1)
                }
            }
            Image(systemName: model.expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.55))
        }
        .font(.system(size: 13, weight: .semibold, design: .rounded))
        .foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Glass().clipShape(Capsule()))
        .overlay(Capsule().strokeBorder(borderColor, lineWidth: c.needsYou > 0 ? 1.6 : 1))
        // A session just started needing you: a silent orange pulse and bounce.
        .overlay(Capsule().strokeBorder(Palette.orange, lineWidth: 3).opacity(model.flashing ? 1 : 0))
        .shadow(color: Palette.orange.opacity(model.flashing ? 0.9 : 0), radius: model.flashing ? 8 : 0)
        .scaleEffect(model.flashing ? 1.05 : 1)
        .animation(model.flashing ? .easeInOut(duration: 0.32).repeatCount(7, autoreverses: true) : .easeOut(duration: 0.3),
                   value: model.flashing)
        .contentShape(Capsule())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { onDrag($0.translation, false) }
            .onEnded { v in
                let moved = hypot(v.translation.width, v.translation.height)
                onDrag(v.translation, true)
                if moved < 4 { withAnimation(.easeOut(duration: 0.15)) { model.toggleExpanded() } }
            })
        .contextMenu {
            Button("Refresh") { model.refreshTranscripts() }
            Divider()
            Button("Quit Claude Dashboard") { NSApp.terminate(nil) }
        }
        .help("Click to open. Drag to move.")
    }

    private var borderColor: Color {
        let c = model.counts
        if !model.unshipped.isEmpty { return Palette.red.opacity(0.9) }
        if c.needsYou > 0 { return Palette.orange.opacity(0.9) }
        if c.working > 0 { return Palette.green.opacity(0.6) }
        if !model.justFinished.isEmpty { return Palette.blue.opacity(0.7) }
        return .white.opacity(0.15)
    }

    private func segment(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 6) { Dot(color: color); Text(text) }
    }
}

// MARK: - Card list

private struct HeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct CardListView: View {
    @ObservedObject var model: DashboardModel
    @Environment(\.snapshotMode) private var snapshot
    static let maxHeight: CGFloat = 560

    var body: some View {
        let sec = model.sections
        VStack(alignment: .leading, spacing: 0) {
            topBar
            MaybeScroll {
                VStack(alignment: .leading, spacing: 10) {
                    if let s = model.openSession {
                        card(s)          // one card at a time while chatting
                    } else {
                        if let err = model.folderError {
                            Text(err).foregroundStyle(Palette.orange).padding(8)
                        }
                        if model.isSearching && sec.isEmpty {
                            emptyNote("No session matches “\(model.search)”.")
                        } else if !model.isSearching && sec.active.isEmpty && sec.pinned.isEmpty && sec.finished.isEmpty {
                            emptyNote("Nothing working right now.")
                        }
                        if !sec.pinned.isEmpty {
                            sectionTitle("Pinned", "pin.fill")
                            ForEach(sec.pinned) { s in card(s) }
                        }
                        ForEach(sec.active) { s in card(s) }
                        ForEach(sec.finished) { s in card(s) }
                        if !sec.idle.isEmpty { idleSection(sec.idle) }
                    }
                }
                .padding(12)
                .background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
            }
            .frame(height: snapshot ? nil : min(max(model.listHeight, 40), Self.maxHeight))
            .onPreferenceChange(HeightKey.self) { h in if h > 0, abs(h - model.listHeight) > 0.5 { model.listHeight = h } }
        }
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
        .background(Glass().clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.12)))
    }

    /// "‹ All sessions" while a card is open, a summary otherwise; close button on the right.
    private var topBar: some View {
        HStack(spacing: 8) {
            if model.openSession != nil {
                Button { withAnimation(.easeOut(duration: 0.15)) { model.openCard = nil } } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold))
                        Text("All sessions")
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(.white.opacity(0.10)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                Spacer()
            } else {
                searchField
                newSessionMenu
            }
            Button { model.close() } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(.white.opacity(0.10)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
            TextField("Search sessions", text: $model.search)
                .textFieldStyle(.plain).font(.system(size: 13))
            if model.isSearching {
                Button { model.search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.45))
                }
                .buttonStyle(.plain).help("Clear the search")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.08)))
    }

    /// "+": start a new Claude session in a project folder.
    private var newSessionMenu: some View {
        Menu {
            Section("New session in") {
                ForEach(model.recentFolders, id: \.self) { folder in
                    Button((folder as NSString).lastPathComponent) { model.newSession(in: folder) }
                }
            }
            Divider()
            Button("Choose a folder…") { model.chooseFolderForNewSession() }
        } label: {
            Image(systemName: "plus").font(.system(size: 12, weight: .bold))
                .frame(width: 24, height: 24)
                .background(Circle().fill(.white.opacity(0.10)))
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Start a new session")
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
            .frame(maxWidth: .infinity).padding(.vertical, 10)
    }

    private func sectionTitle(_ text: String, _ icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
            .padding(.leading, 4)
    }

    private func card(_ s: Session) -> some View {
        CardView(model: model, session: s, snapshot: model.snapshots[s.sessionId],
                 chat: model.binding(for: s.sessionId), isOpen: model.openCard == s.sessionId)
    }

    @ViewBuilder private func idleSection(_ idle: [Session]) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { model.idleOpen.toggle() }
        } label: {
            HStack {
                Dot(color: Palette.grey, size: 7)
                Text("Idle (\(idle.count))").font(.system(size: 13, weight: .semibold))
                Spacer()
                Image(systemName: model.idleOpen ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.06)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if model.idleOpen || model.isSearching {
            ForEach(idle) { s in
                IdleRow(model: model, session: s)
            }
        }
    }
}

struct IdleRow: View {
    @ObservedObject var model: DashboardModel
    let session: Session
    var body: some View {
        HStack(spacing: 8) {
            Dot(color: Palette.grey, size: 6)
            Text(session.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
            Text(session.projectFolder).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
            Spacer()
            Text(session.durationText(now: model.now)).font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.45))
            PinButton(model: model, session: session, size: 10)
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 12).padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { model.pressCard(session) }
        .help("Press to type to this session")
    }
}

struct CardView: View {
    @ObservedObject var model: DashboardModel
    let session: Session
    let snapshot: TranscriptReader.Snapshot?
    let chat: ChatState
    let isOpen: Bool

    /// Red: working/waiting and its latest message says the changes aren't merged or deployed.
    private var isUnshipped: Bool { model.unshipped.contains(session.sessionId) }
    private var isFinished: Bool { session.status == .idle && model.justFinished.contains(session.sessionId) }
    private var color: Color { isUnshipped ? Palette.red : Palette.color(session.status) }
    /// Text is bigger in the opened card than in the list.
    private func sz(_ list: CGFloat, _ open: CGFloat) -> CGFloat { isOpen ? open : list }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if isFinished {
                Label("Just finished", systemImage: "checkmark.circle.fill")
                    .font(.system(size: sz(12, 15), weight: .semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Palette.blue.opacity(0.18)))
                    .foregroundStyle(Palette.blue)
            }
            if isUnshipped && session.status != .needsYou {
                Label("Needs a merge, deploy, push or pull request", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: sz(12, 15), weight: .semibold)).foregroundStyle(Palette.red)
            }
            if session.status == .needsYou { askBox }
            else if !isOpen, let r = snapshot?.latestReply {
                Text(r.text).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).lineLimit(3)
            }
            if isOpen && session.status != .needsYou { chatBox }
            if let note = chat.note, !isOpen || session.status == .needsYou {
                Text(note).font(.system(size: 11)).foregroundStyle(chat.noteIsError ? Palette.orange : .white.opacity(0.55))
            }
        }
        .padding(14)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture { if !isOpen { model.pressCard(session) } }      // the whole card opens it
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(background))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(isUnshipped ? Palette.red : isFinished ? Palette.blue.opacity(0.7) : color.opacity(session.status == .idle ? 0.15 : 0.75),
                          lineWidth: session.status == .needsYou || isUnshipped ? 2 : 1))
    }

    private var background: Color {
        if isUnshipped { return Palette.red.opacity(0.18) }
        switch session.status {
        case .needsYou: return Palette.orange.opacity(0.22)
        case .working: return Palette.green.opacity(0.10)
        case .idle: return .white.opacity(0.06)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Dot(color: color, size: 11).padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(session.name).font(.system(size: sz(15, 20), weight: .semibold)).foregroundStyle(.white).lineLimit(2)
                HStack(spacing: 6) {
                    Text(session.projectFolder).lineLimit(1)
                    Text("·")
                    Text(session.status.label).foregroundStyle(color).fontWeight(.semibold)
                }
                .font(.system(size: sz(12, 15))).foregroundStyle(.white.opacity(0.6))
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 6) {
                Text(session.durationText(now: model.now))
                    .font(.system(size: sz(12, 15), weight: .medium).monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                PinButton(model: model, session: session, size: sz(11, 13))
            }
        }
        .help(isOpen ? "" : (session.status == .needsYou ? "Press to answer it in Claude" : "Press to type to this session"))
    }

    private var askBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(snapshot?.pendingAsk?.summary ?? "Waiting for you in Claude")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(.white).lineLimit(4)
            Button { model.jump(to: session) } label: {
                Label("Answer in Claude", systemImage: "arrow.up.forward.app")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(color))
                    .foregroundStyle(.black)
            }
            .buttonStyle(.plain)
        }
    }

    private var chatBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            // While waiting for an answer, show nothing older than the message.
            if let r = chat.awaiting ? chat.reply : (chat.reply ?? snapshot?.latestReply) {
                MaybeScroll {
                    Text(r.text).font(.system(size: 17)).lineSpacing(3).foregroundStyle(.white.opacity(0.95))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 320)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.25)))
            }
            HStack(spacing: 5) {
                ForEach(QuickReplies.all, id: \.self) { reply in
                    Button { model.quickReply(reply, to: session) } label: {
                        Text(reply).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 4).padding(.vertical, 6)
                            .background(Capsule().fill(.white.opacity(0.10)))
                            .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(chat.sending)
                    .help("Send “\(reply)” to this session")
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message \(session.name)…", text: Binding(
                    get: { model.binding(for: session.sessionId).draft },
                    set: { model.setDraft($0, for: session.sessionId) }), axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .font(.system(size: 17))
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.08)))
                    .onSubmit { model.send(session) }
                Button { model.send(session) } label: {
                    Image(systemName: chat.sending ? "hourglass" : "paperplane.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .padding(11)
                        .background(Circle().fill(Palette.green))
                        .foregroundStyle(.black)
                }
                .buttonStyle(.plain)
                .disabled(chat.sending)
                .keyboardShortcut(.return, modifiers: .command)
            }
            if let note = chat.note {
                Text(note).font(.system(size: 14)).foregroundStyle(chat.noteIsError ? Palette.orange : .white.opacity(0.65))
            }
            Button { model.jump(to: session) } label: {
                Label("Open in Claude", systemImage: "arrow.up.forward.app")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.14)))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.25)))
                    .foregroundStyle(.white)
                    .contentShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
        }
    }
}

/// Pin / unpin; pinned sessions stay at the top of the list, even when idle.
struct PinButton: View {
    @ObservedObject var model: DashboardModel
    let session: Session
    var size: CGFloat = 11
    var body: some View {
        let on = model.isPinned(session)
        Button { model.togglePin(session) } label: {
            Image(systemName: on ? "pin.fill" : "pin")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(on ? .white.opacity(0.9) : .white.opacity(0.35))
                .rotationEffect(.degrees(45))
                .frame(width: size + 10, height: size + 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(on ? "Unpin" : "Pin to the top")
    }
}

// MARK: - Root

struct RootView: View {
    @ObservedObject var model: DashboardModel
    let onDrag: (CGSize, Bool) -> Void

    var body: some View {
        VStack(alignment: model.growLeft ? .trailing : .leading, spacing: 8) {
            PillView(model: model, onDrag: onDrag)
            if model.expanded { CardListView(model: model) }
        }
        .padding(10)          // room for the shadow and glow
        .onExitCommand { withAnimation(.easeOut(duration: 0.15)) { model.back() } }
        .fixedSize()
        .environment(\.colorScheme, .dark)
    }
}
