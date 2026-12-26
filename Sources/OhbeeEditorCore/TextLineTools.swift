import Foundation

enum TextLineTools {
    enum LineEnding: String {
        case lf = "\n"
        case crlf = "\r\n"
        case cr = "\r"
    }

    static func splitLines(_ text: String) -> [String] {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    static func preferredLineEnding(in text: String) -> LineEnding {
        var text = text
        text.makeContiguousUTF8()
        return preferredLineEnding(in: text.utf8)
    }

    static func preferredLineEnding<Bytes: Sequence>(in bytes: Bytes) -> LineEnding where Bytes.Element == UInt8 {
        var crlfCount = 0
        var lfCount = 0
        var crCount = 0
        var isAfterCarriageReturn = false
        for byte in bytes {
            if byte == UInt8(ascii: "\n") {
                if isAfterCarriageReturn {
                    crlfCount += 1
                    crCount -= 1
                } else {
                    lfCount += 1
                }
            }
            isAfterCarriageReturn = byte == UInt8(ascii: "\r")
            if isAfterCarriageReturn {
                crCount += 1
            }
        }

        if crlfCount >= lfCount && crlfCount >= crCount && crlfCount > 0 {
            return .crlf
        }

        if crCount > lfCount {
            return .cr
        }

        return .lf
    }

    /// Scalar comparison is required: `"\r\n"` is a single Swift `Character`, so
    /// `hasSuffix("\n")` is false for CRLF text and would drop its terminal line ending.
    static func hasTerminalLineEnding(_ text: String) -> Bool {
        guard let lastScalar = text.unicodeScalars.last else {
            return false
        }

        return lastScalar == "\n" || lastScalar == "\r"
    }

    /// Lines without the empty element that a terminal line ending produces. Transforms work
    /// on these so a trailing newline is never sorted, deduplicated, or counted as a line, and
    /// is restored by `joinLinesPreservingTerminalLineEnding`.
    static func contentLines(in text: String) -> [String] {
        var lines = splitLines(text)
        if hasTerminalLineEnding(text), lines.last == "" {
            lines.removeLast()
        }

        return lines
    }

    static func joinLinesPreservingTerminalLineEnding(_ lines: [String], originalText: String) -> String {
        let lineEnding = preferredLineEnding(in: originalText).rawValue
        let joined = lines.joined(separator: lineEnding)
        guard !joined.isEmpty, hasTerminalLineEnding(originalText) else {
            return joined
        }

        return joined + lineEnding
    }
}
