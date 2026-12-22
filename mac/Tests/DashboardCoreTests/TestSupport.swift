import Foundation
@testable import DashboardCore

/// A fake process table: pid -> start time.
struct FakeProcesses: ProcessChecking {
    var table: [Int32: Date]
    func startTime(of pid: Int32) -> Date? { table[pid] }
}

/// A temporary folder removed at deinit.
final class TempDir {
    let url: URL
    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("dash-test-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ name: String, _ text: String) {
        try! text.write(to: url.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
}

let utc: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
    return f
}()

/// A session file like the real ones (fields copied from a real file, values made up).
func sessionJSON(pid: Int32, id: String, status: String, start: Date, name: String = "Test",
                 cwd: String = "/Users/x/Desktop/Proj", updatedMs: Int = 1_797_540_000_000,
                 host: String? = "local_11111111-2222-3333-4444-555555555555") -> String {
    var obj: [String: Any] = [
        "pid": pid, "sessionId": id, "cwd": cwd, "startedAt": 1_797_444_414_903,
        "procStart": utc.string(from: start), "version": "2.1.347", "peerProtocol": 1,
        "peerFeatures": ["notify_idle"], "kind": "interactive", "entrypoint": "claude-desktop",
        "messagingSocketPath": "/tmp/cc-socks/\(pid).sock", "name": name,
        "status": status, "statusUpdatedAt": updatedMs, "updatedAt": updatedMs,
        "someFutureField": ["nested": true],
    ]
    if let host { obj["hostSessionId"] = host }
    let data = try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    return String(data: data, encoding: .utf8)!
}
