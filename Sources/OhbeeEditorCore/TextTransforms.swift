import Foundation

public enum TextTransformResult: Equatable {
    case success(text: String, summary: String)
    case failure(message: String)
}

public enum BasicTextTransforms {
    public static func trimWhitespace(_ text: String) -> TextTransformResult {
        let lines = TextLineTools.contentLines(in: text)
        let trimmedLines = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let changedLineCount = zip(lines, trimmedLines).filter { $0 != $1 }.count

        return .success(
            text: TextLineTools.joinLinesPreservingTerminalLineEnding(trimmedLines, originalText: text),
            summary: lineSummary("Trimmed whitespace", count: changedLineCount)
        )
    }

    public static func trimTrailingWhitespace(_ text: String) -> TextTransformResult {
        let lines = TextLineTools.contentLines(in: text)
        let trimmedLines = lines.map(removingTrailingBlanks)
        let changedLineCount = zip(lines, trimmedLines).filter { $0 != $1 }.count
        let summary = changedLineCount == 1
            ? "Trimmed trailing whitespace on 1 line."
            : "Trimmed trailing whitespace on \(changedLineCount) lines."

        return .success(
            text: TextLineTools.joinLinesPreservingTerminalLineEnding(trimmedLines, originalText: text),
            summary: summary
        )
    }

    public static func removeEmptyLines(_ text: String) -> TextTransformResult {
        let lines = TextLineTools.contentLines(in: text)
        let keptLines = lines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let removedCount = lines.count - keptLines.count

        return .success(
            text: TextLineTools.joinLinesPreservingTerminalLineEnding(keptLines, originalText: text),
            summary: lineSummary("Removed empty", count: removedCount)
        )
    }

    public static func removeDuplicateLines(_ text: String) -> TextTransformResult {
        var seen = Set<String>()
        let lines = TextLineTools.contentLines(in: text)
        let keptLines = lines.filter { line in
            if seen.contains(line) {
                return false
            }

            seen.insert(line)
            return true
        }

        return .success(
            text: TextLineTools.joinLinesPreservingTerminalLineEnding(keptLines, originalText: text),
            summary: lineSummary("Removed duplicate", count: lines.count - keptLines.count)
        )
    }

    public static func sortLines(_ text: String) -> TextTransformResult {
        sorted(text, ascending: true, summaryVerb: "Sorted")
    }

    public static func sortLinesDescending(_ text: String) -> TextTransformResult {
        sorted(text, ascending: false, summaryVerb: "Sorted descending")
    }

    private static func sorted(
        _ text: String,
        ascending: Bool,
        summaryVerb: String
    ) -> TextTransformResult {
        let lines = TextLineTools.contentLines(in: text)
        let expectedOrder: ComparisonResult = ascending ? .orderedAscending : .orderedDescending
        let sortedLines = lines.sorted { $0.localizedStandardCompare($1) == expectedOrder }

        return .success(
            text: TextLineTools.joinLinesPreservingTerminalLineEnding(sortedLines, originalText: text),
            summary: lineSummary(summaryVerb, count: lines.count)
        )
    }

    public static func joinLines(_ text: String) -> TextTransformResult {
        let lines = TextLineTools.contentLines(in: text)
        let joined = lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        return .success(
            text: joined,
            summary: lineSummary("Joined", count: lines.count)
        )
    }

    public static func lowercase(_ text: String) -> TextTransformResult {
        .success(text: text.lowercased(), summary: "Converted text to lowercase.")
    }

    public static func uppercase(_ text: String) -> TextTransformResult {
        .success(text: text.uppercased(), summary: "Converted text to uppercase.")
    }

    public static func titleCase(_ text: String) -> TextTransformResult {
        .success(text: text.localizedCapitalized, summary: "Converted text to Title Case.")
    }

    public static func snakeCase(_ text: String) -> TextTransformResult {
        .success(
            text: convertingEachLine(of: text) { $0.joined(separator: "_") },
            summary: "Converted text to snake_case."
        )
    }

    public static func kebabCase(_ text: String) -> TextTransformResult {
        .success(
            text: convertingEachLine(of: text) { $0.joined(separator: "-") },
            summary: "Converted text to kebab-case."
        )
    }

    public static func camelCase(_ text: String) -> TextTransformResult {
        .success(
            text: convertingEachLine(of: text) { words in
                (words.prefix(1) + words.dropFirst().map(\.capitalized)).joined()
            },
            summary: "Converted text to camelCase."
        )
    }

    public static func pascalCase(_ text: String) -> TextTransformResult {
        .success(
            text: convertingEachLine(of: text) { $0.map(\.capitalized).joined() },
            summary: "Converted text to PascalCase."
        )
    }

    /// Makes one identifier per line, so a list of names stays a list. Indentation and line
    /// endings are kept. `makeIdentifier` gets the words of a line in lowercase.
    private static func convertingEachLine(
        of text: String,
        makeIdentifier: ([String]) -> String
    ) -> String {
        var result = ""
        var remaining = text[...]
        while !remaining.isEmpty {
            let line = remaining.prefix { !$0.isNewline }
            let indentation = line.prefix(while: \.isWhitespace)
            result += indentation
            result += makeIdentifier(words(in: line[indentation.endIndex...]))
            remaining = remaining[line.endIndex...]
            if let lineEnding = remaining.popFirst() {
                result.append(lineEnding)
            }
        }
        return result
    }

    public static func cleanAIOutput(_ text: String) -> TextTransformResult {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let withoutFence = removeSurroundingCodeFence(normalized)
        let trailingTrimmed = TextLineTools.splitLines(withoutFence)
            .map(removingTrailingBlanks)
            .joined(separator: "\n")
        let compactedBlankLines = trailingTrimmed.replacingOccurrences(
            of: #"\n{3,}"#,
            with: "\n\n",
            options: .regularExpression
        )

        return .success(
            text: compactedBlankLines.trimmingCharacters(in: .whitespacesAndNewlines),
            summary: "Cleaned AI output."
        )
    }

    /// Scans from the end of the line. The regex `[ \t]+$` retries at every space of an inner
    /// run, which takes quadratic time on wide, space-padded lines.
    private static func removingTrailingBlanks(_ line: String) -> String {
        let space = UInt8(ascii: " ")
        let tab = UInt8(ascii: "\t")
        guard let last = line.utf8.last, last == space || last == tab else {
            return line
        }

        guard let lastKept = line.utf8.lastIndex(where: { $0 != space && $0 != tab }) else {
            return ""
        }

        return String(line[..<line.utf8.index(after: lastKept)])
    }

    private static func lineSummary(_ verb: String, count: Int) -> String {
        count == 1 ? "\(verb) 1 line." : "\(verb) \(count) lines."
    }

    private static func words(in text: Substring) -> [String] {
        var result: [String] = []
        var current = ""

        for scalar in text.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                result.append(current)
                current = ""
            }
        }

        if !current.isEmpty {
            result.append(current)
        }

        return result.map { $0.lowercased() }
    }

    private static func removeSurroundingCodeFence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = TextLineTools.splitLines(trimmed)

        guard
            lines.count >= 2,
            lines.first?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true,
            lines.last?.trimmingCharacters(in: .whitespaces) == "```"
        else {
            return text
        }

        return lines.dropFirst().dropLast().joined(separator: "\n")
    }
}
