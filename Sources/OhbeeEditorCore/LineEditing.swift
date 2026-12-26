import Foundation

/// A replacement in the text and the selection to show after it.
public struct LineEdit: Equatable {
    public let range: NSRange
    public let replacement: String
    public let selection: NSRange
}

/// Duplicates or moves the lines touched by a selection. All offsets are UTF-16.
public enum LineEditing {
    public static func duplicate(in source: NSString, selection: NSRange) -> LineEdit {
        let block = Line(touching: selection, in: source)
        // The last line has no line break of its own, so the copy needs one in front.
        let separator = block.lineBreak.isEmpty
            ? TextLineTools.preferredLineEnding(in: source as String).rawValue
            : ""
        let copy = separator + block.content + block.lineBreak

        return LineEdit(
            range: NSRange(location: NSMaxRange(block.range), length: 0),
            replacement: copy,
            selection: NSRange(location: selection.location + copy.utf16.count, length: selection.length)
        )
    }

    /// Returns nil when the selection is already on the first line.
    public static func moveUp(in source: NSString, selection: NSRange) -> LineEdit? {
        let block = Line(touching: selection, in: source)
        guard block.range.location > 0 else {
            return nil
        }

        let previous = Line(touching: NSRange(location: block.range.location - 1, length: 0), in: source)
        return swap(
            previous,
            block,
            selection: NSRange(
                location: selection.location - previous.range.length,
                length: selection.length
            )
        )
    }

    /// Returns nil when the selection is already on the last line.
    public static func moveDown(in source: NSString, selection: NSRange) -> LineEdit? {
        let block = Line(touching: selection, in: source)
        guard NSMaxRange(block.range) < source.length else {
            return nil
        }

        let next = Line(touching: NSRange(location: NSMaxRange(block.range), length: 0), in: source)
        let nextLength = next.content.utf16.count
            + (next.lineBreak.isEmpty ? block.lineBreak : next.lineBreak).utf16.count
        return swap(
            block,
            next,
            selection: NSRange(location: selection.location + nextLength, length: selection.length)
        )
    }

    /// When the lower line has no line break, it takes over the one of the upper line. That keeps
    /// the style of the document and leaves the end of the text without a line break.
    private static func swap(_ upper: Line, _ lower: Line, selection: NSRange) -> LineEdit {
        let replacement = lower.lineBreak.isEmpty
            ? lower.content + upper.lineBreak + upper.content
            : lower.content + lower.lineBreak + upper.content + upper.lineBreak
        let range = NSUnionRange(upper.range, lower.range)

        return LineEdit(
            range: range,
            replacement: replacement,
            selection: NSRange(
                location: selection.location,
                length: min(selection.length, NSMaxRange(range) - selection.location)
            )
        )
    }

    private struct Line {
        let range: NSRange
        let content: String
        /// Empty on a last line without a line break.
        let lineBreak: String

        init(touching selection: NSRange, in source: NSString) {
            var start = 0
            var end = 0
            var contentEnd = 0
            source.getLineStart(&start, end: &end, contentsEnd: &contentEnd, for: selection)
            range = NSRange(location: start, length: end - start)
            content = source.substring(with: NSRange(location: start, length: contentEnd - start))
            lineBreak = source.substring(with: NSRange(location: contentEnd, length: end - contentEnd))
        }
    }
}
