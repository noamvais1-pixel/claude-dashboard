import AppKit
import SwiftUI
import Combine
import DashboardCore

// `ClaudeDashboard --list` prints the sessions and exits (used for checks).
if CommandLine.arguments.contains("--list") {
    let r = SessionReader().read()
    let c = SessionCounts(r.sessions)
    print("counts working=\(c.working) needsYou=\(c.needsYou) idle=\(c.idle) pill=\"\(c.pillText)\"")
    for s in r.sessions { print("\(s.status.label)\t\(s.pid)\t\(s.projectFolder)\t\(s.name)") }
    exit(0)
}

// `ClaudeDashboard --send-check <pid> <text>`: sends through the widget's own sender
// (with the same recheck) and waits up to 90 s for the reply. Used for step 9 checks.
if let i = CommandLine.arguments.firstIndex(of: "--send-check"), i + 2 < CommandLine.arguments.count,
   let pid = Int32(CommandLine.arguments[i + 1]) {
    let text = CommandLine.arguments[i + 2]
    guard let card = SessionReader().read().sessions.first(where: { $0.pid == pid }) else { print("no live session with pid \(pid)"); exit(2) }
    print("target: \(card.name) [\(card.sessionId)] status=\(card.status.label)")
    let sentAt = Date()
    if let f = MessageSender().send(text, to: card) { print("send failed: \(f.message)"); exit(1) }
    print("sent")
    let reader = TranscriptReader()
    for _ in 0..<90 {
        Thread.sleep(forTimeInterval: 1)
        if let r = reader.reply(to: text, sessionId: card.sessionId, cwd: card.cwd, sentAt: sentAt) {
            print("reply: \(r.text)"); exit(0)
        }
    }
    print("no reply within 90 s"); exit(3)
}

// `ClaudeDashboard --snapshot <dir>` renders the pill and the card list (sample data) to PNG files.
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
    let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        let model = DashboardModel()
        if CommandLine.arguments.contains("--real") {
            model.loadReal()      // the real sessions, read once
        } else {
            model.loadDemo(now: Date())
        }
        @MainActor func save(_ view: some View, _ name: String) {
            let r = ImageRenderer(content: view.background(Color(red: 0.12, green: 0.13, blue: 0.16)).environment(\.colorScheme, .dark).environment(\.snapshotMode, true))
            r.scale = 2
            guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { print("render failed: \(name)"); return }
            try? png.write(to: dir.appendingPathComponent(name))
            print("wrote \(name) \(Int(img.size.width))x\(Int(img.size.height))")
        }
        model.expanded = false
        save(RootView(model: model, onDrag: { _, _ in }), "pill.png")
        model.expanded = true
        let open = model.openCard
        model.openCard = nil
        save(RootView(model: model, onDrag: { _, _ in }), "cards.png")
        model.openCard = open
        if open != nil { save(RootView(model: model, onDrag: { _, _ in }), "cards-open.png") }
    }
    exit(0)
}

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }      // the chat text field needs keys
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = DashboardModel()
    var panel: FloatingPanel!
    var hosting: NSHostingView<RootView>!
    var cancellables = Set<AnyCancellable>()
    var dragStartOrigin: NSPoint?
    var dragStartMouse: NSPoint?
    var lastSize: NSSize = .zero
    var lastHiddenLog = Date.distantPast
    var pillWidth: CGFloat = 0          // width of the collapsed panel, to keep the pill still when the list opens
    let defaults = UserDefaults(suiteName: "io.github.claude-dashboard") ?? .standard

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)
        panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 60),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        // canJoinAllApplications + auxiliary: stay visible whichever app is in front (also with Stage Manager).
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
                                    .canJoinAllApplications, .auxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false            // moved by our own drag, so a click still opens the list
        panel.becomesKeyOnlyIfNeeded = true
        panel.appearance = NSAppearance(named: .darkAqua)

        hosting = NSHostingView(rootView: RootView(model: model, onDrag: { [weak self] t, ended in self?.drag(t, ended: ended) }))
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hosting

        model.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.fitToContent() }
            .store(in: &cancellables)

        fitToContent()
        panel.setFrameTopLeftPoint(savedTopLeft())
        keepOnScreen()
        panel.orderFrontRegardless()
        model.start()
        updateGrowDirection()
        // A click anywhere outside the widget closes the open list.
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.model.expanded, !self.panel.frame.contains(NSEvent.mouseLocation) else { return }
                self.model.close()
            } }
        }

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepOnScreen(); self?.reshow(reason: "screens changed") }
        }
        // macOS can take the panel off screen after sleep, lock or a desktop switch: put it back.
        let ws = NSWorkspace.shared.notificationCenter
        for (name, reason) in [(NSWorkspace.didWakeNotification, "wake"),
                               (NSWorkspace.screensDidWakeNotification, "screens woke"),
                               (NSWorkspace.sessionDidBecomeActiveNotification, "session active"),
                               (NSWorkspace.activeSpaceDidChangeNotification, "desktop switched")] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reshow(reason: reason) }
            }
        }
        // Safety net: every 2 s, if the pill isn't showing, show it again.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.panel.isVisible || self.panel.windowNumber <= 0 || !self.isOnScreenNow() else { return }
                self.reshow(reason: "found hidden by check")
            }
        }
    }

    /// True when the window server reports the panel as drawn on the current screen.
    func isOnScreenNow() -> Bool {
        let id = CGWindowID(panel.windowNumber)
        guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let w = info.first else { return false }
        return (w[kCGWindowIsOnscreen as String] as? Bool) ?? false
    }

    func reshow(reason: String) {
        let wasShowing = panel.isVisible && isOnScreenNow()
        panel.orderFrontRegardless()
        if !wasShowing, Date().timeIntervalSince(lastHiddenLog) > 60 {
            lastHiddenLog = Date()
            Self.log("pill was hidden (\(reason)); shown again, on screen now: \(isOnScreenNow())")
        }
    }

    /// ~/Library/Logs/ClaudeDashboard.log, to see what hides the pill.
    static func log(_ line: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ClaudeDashboard.log")
        let text = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? text.write(to: url, atomically: true, encoding: .utf8) }
    }

    // MARK: Size and position

    /// The pill's top-left corner stays where she put it; the list grows below it.
    func fitToContent() {
        // objectWillChange fires before the view updates: measure on the next pass, and once more shortly after.
        DispatchQueue.main.async { [self] in resize() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [self] in resize() }
    }

    func resize() {
        let size = hosting.intrinsicContentSize.width > 0 ? hosting.intrinsicContentSize : hosting.fittingSize
        guard size != lastSize, size.width > 0 else { return }
        lastSize = size
        if !model.expanded { pillWidth = size.width }
        let saved = savedTopLeft()
        let topLeft = dragStartOrigin == nil ? saved : NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        // Opening toward the left keeps the pill's right edge where it was.
        let x = (model.expanded && model.growLeft && pillWidth > 0) ? topLeft.x + pillWidth - size.width : topLeft.x
        panel.setFrame(NSRect(x: x, y: topLeft.y - size.height, width: size.width, height: size.height), display: true)
        keepOnScreen()
    }

    /// The list opens toward the side of the screen with more room.
    func updateGrowDirection() {
        let saved = savedTopLeft()
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: saved.x + 1, y: saved.y - 1)) } ?? NSScreen.main
        guard let f = screen?.visibleFrame else { return }
        let grow = saved.x + max(pillWidth, 140) / 2 > f.midX
        if model.growLeft != grow { model.growLeft = grow }
    }

    /// Moves the panel with the real mouse position in screen coordinates (the SwiftUI
    /// translation is measured in the window, which itself moves during the drag).
    func drag(_ t: CGSize, ended: Bool) {
        let mouse = NSEvent.mouseLocation
        if dragStartOrigin == nil {
            dragStartOrigin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
            dragStartMouse = mouse
        }
        guard let start = dragStartOrigin, let m0 = dragStartMouse else { return }
        let dx = mouse.x - m0.x, dy = mouse.y - m0.y
        panel.setFrameTopLeftPoint(NSPoint(x: start.x + dx, y: start.y + dy))
        if ended {
            dragStartOrigin = nil
            dragStartMouse = nil
            if hypot(dx, dy) >= 4 { keepOnScreen(); saveTopLeft(); updateGrowDirection() }
        }
    }

    func savedTopLeft() -> NSPoint {
        if defaults.object(forKey: "pillX") != nil {
            return NSPoint(x: defaults.double(forKey: "pillX"), y: defaults.double(forKey: "pillY"))
        }
        let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: vf.maxX - 300, y: vf.maxY - 12)
    }

    func saveTopLeft() {
        defaults.set(panel.frame.minX, forKey: "pillX")
        defaults.set(panel.frame.maxY, forKey: "pillY")
    }

    /// Pull the panel back onto a screen if it is (partly) off every screen.
    func keepOnScreen() {
        let f = panel.frame
        let screen = NSScreen.screens.first { $0.visibleFrame.intersects(f) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let vf = screen?.visibleFrame else { return }
        var o = f.origin
        o.x = min(max(o.x, vf.minX), vf.maxX - f.width)
        o.y = min(max(o.y, vf.minY), vf.maxY - f.height)
        if o != f.origin { panel.setFrameOrigin(o) }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
