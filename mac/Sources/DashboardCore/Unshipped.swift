import Foundation

/// Spots work still waiting to be merged, deployed, pushed or turned into / through a pull request.
public enum Unshipped {
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }

    /// In a session's latest message: "not merged yet", "hasn't been deployed", "not pushed",
    /// "waiting to be merged", "PR #12 is open", "want me to open a pull request?".
    private static let messagePatterns: [NSRegularExpression] = [
        #"(\bnot\b|n['’]t\b|\bnothing\b|\bnever\b|\bno\s+longer\b)(\W+\w+){0,4}?\W+(merged|deployed|pushed)\b"#,
        #"\bun-?(merged|deployed|pushed)\b"#,
        #"\b(waiting|wait|awaiting|pending|ready)\s+(to\s+be\s+|to\s+|for\s+(the\s+)?|on\s+(the\s+)?)?(merged|deployed|pushed|merge|deploy|deployment|push)\b"#,
        #"\b(merge|deploy|deployment|push)\s+(is\s+)?(still\s+)?(pending|not\s+done|outstanding)\b"#,
        #"\b(pull\s+request|PR)\b(\W+\w+){0,4}?\W+(is\s+|still\s+)*(open|opened|waiting|pending|ready|awaiting|in\s+review|needs?\s+(a\s+)?review|up\s+for\s+review)\b"#,
        #"\b(open|create|raise|make)\s+(a\s+|the\s+)?(pull\s+request|PR)\b"#,
    ].map(rx)

    /// In a waiting session's question (a command or tool it wants to run).
    private static let askPattern = rx(#"\b(git\s+push|push|merge|deploy\w*|pull\s+request|gh\s+pr)\b"#)

    public static func says(_ text: String) -> Bool { matches(messagePatterns, text) }
    public static func asks(_ summary: String) -> Bool { matches([askPattern], summary) }

    private static func matches(_ ps: [NSRegularExpression], _ text: String) -> Bool {
        let r = NSRange(text.startIndex..., in: text)
        return ps.contains { $0.firstMatch(in: text, range: r) != nil }
    }
}
