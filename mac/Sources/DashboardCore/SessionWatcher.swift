import Foundation

/// Watches the sessions folder and reports a new reading whenever it changes.
/// Folder events give near-instant updates; a timer re-reads every `interval`
/// seconds as well, because a file rewritten in place does not touch the folder.
public final class SessionWatcher: @unchecked Sendable {
    public typealias Handler = @Sendable (SessionReader.Result) -> Void

    private let reader: SessionReader
    private let interval: TimeInterval
    private let queue = DispatchQueue(label: "SessionWatcher")
    private var timer: DispatchSourceTimer?
    private var folderSource: DispatchSourceFileSystemObject?
    private var last: SessionReader.Result?
    private let handler: Handler

    public init(reader: SessionReader = SessionReader(), interval: TimeInterval = 1.0, handler: @escaping Handler) {
        self.reader = reader
        self.interval = interval
        self.handler = handler
    }

    deinit { stopOnQueue() }

    public func start() {
        queue.async { [self] in
            refresh(force: true)
            startFolderSource()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(100))
            t.setEventHandler { [weak self] in
                guard let self else { return }
                if self.folderSource == nil { self.startFolderSource() }
                self.refresh(force: false)
            }
            t.resume()
            timer = t
        }
    }

    public func stop() { queue.sync { stopOnQueue() } }

    /// Read now and report, even if nothing changed.
    public func refreshNow() { queue.async { [self] in refresh(force: true) } }

    private func stopOnQueue() {
        timer?.cancel(); timer = nil
        folderSource?.cancel(); folderSource = nil
    }

    private func startFolderSource() {
        let fd = open(reader.directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .extend], queue: queue)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            if src.data.contains(.delete) || src.data.contains(.rename) {
                // The folder itself went away or moved: re-open it on the next tick.
                self.folderSource?.cancel(); self.folderSource = nil
            }
            self.refresh(force: false)
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        folderSource = src
    }

    private func refresh(force: Bool) {
        let r = reader.read()
        if force || r != last {
            last = r
            handler(r)
        }
    }
}
