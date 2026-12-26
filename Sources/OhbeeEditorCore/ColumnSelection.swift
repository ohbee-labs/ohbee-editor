import Foundation

/// Maps line numbers to character index ranges within an NSString.
/// Built once per operation from newline scanning; O(n) construction, O(log n) lookup.
public struct LineMap {
    private let ns: NSString
    private let lineStarts: [Int]  // UTF-16 index of first character on each line

    public init(string ns: NSString) {
        self.ns = ns
        var starts = [0]
        var idx = 0
        let len = ns.length
        while idx < len {
            if ns.character(at: idx) == 10 { // '\n'
                starts.append(idx + 1)
            }
            idx += 1
        }
        lineStarts = starts
    }

    public var lineCount: Int { lineStarts.count }

    public func lineStart(_ line: Int) -> Int {
        guard line >= 0, line < lineStarts.count else { return ns.length }
        return lineStarts[line]
    }

    /// Number of characters on the line, excluding the trailing newline.
    public func lineContentLength(_ line: Int) -> Int {
        let start = lineStart(line)
        guard start < ns.length else { return 0 }
        var contentsEnd = 0
        ns.getLineStart(nil, end: nil, contentsEnd: &contentsEnd,
                        for: NSRange(location: start, length: 0))
        return max(0, contentsEnd - start)
    }

    public func lineAndColumn(for charIdx: Int) -> (line: Int, col: Int) {
        var lo = 0
        var hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= charIdx { lo = mid } else { hi = mid - 1 }
        }
        return (lo, charIdx - lineStarts[lo])
    }
}

/// A rectangular text selection defined by line and character-column boundaries.
public struct ColumnSelection {
    public let startLine: Int
    public let endLine: Int
    public let startCol: Int
    public let endCol: Int

    public init(startLine: Int, endLine: Int, startCol: Int, endCol: Int) {
        self.startLine = startLine
        self.endLine = endLine
        self.startCol = startCol
        self.endCol = endCol
    }

    /// Returns one NSRange per line in the rectangle.
    /// Lines shorter than startCol get an empty range at their content end (no virtual space).
    public func ranges(in ns: NSString, lineMap: LineMap) -> [NSRange] {
        guard startLine <= endLine, startCol <= endCol else { return [] }
        return (startLine...endLine).map { line in
            let start = lineMap.lineStart(line)
            let len = lineMap.lineContentLength(line)
            let colA = min(startCol, len)
            let colB = min(endCol, len)
            return Self.snappedToCharacters(NSRange(location: start + colA, length: colB - colA), in: ns)
        }
    }

    /// Columns are UTF-16 offsets, so a boundary can fall inside an emoji or a combining sequence
    /// on some lines. Deleting half of one would corrupt the text, so a partly covered character
    /// is included whole, and an empty range moves to the start of the character.
    private static func snappedToCharacters(_ range: NSRange, in ns: NSString) -> NSRange {
        guard range.location < ns.length else { return range }
        guard range.length > 0 else {
            return NSRange(location: ns.rangeOfComposedCharacterSequence(at: range.location).location, length: 0)
        }
        return ns.rangeOfComposedCharacterSequences(for: range)
    }
}

/// Extracts text from each range and joins with newlines, preserving the rectangular shape.
/// Ranges are clamped to the text because an out-of-bounds substring raises an exception that
/// Swift cannot catch.
public func copyColumnRanges(_ ranges: [NSRange], from ns: NSString) -> String {
    let bounds = NSRange(location: 0, length: ns.length)
    return ranges.map { range in
        guard range.location <= ns.length else { return "" }
        return ns.substring(with: NSIntersectionRange(range, bounds))
    }.joined(separator: "\n")
}
