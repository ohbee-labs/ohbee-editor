import Foundation

public enum JSONTools {
    public static func format(_ text: String) -> TextTransformResult {
        rewrite(text, layout: .indented, purpose: "format", summary: "Formatted JSON.")
    }

    public static func minify(_ text: String) -> TextTransformResult {
        rewrite(text, layout: .compact, purpose: "minify", summary: "Minified JSON.")
    }

    public static func validate(_ text: String) -> TextTransformResult {
        switch rewrite(text, layout: .compact, purpose: "validate", summary: "Valid JSON.") {
        case let .success(_, summary):
            return .success(text: text, summary: summary)
        case let .failure(message):
            return .failure(message: message)
        }
    }

    private static func rewrite(
        _ text: String,
        layout: JSONRewriter.Layout,
        purpose: String,
        summary: String
    ) -> TextTransformResult {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(message: "Enter JSON to \(purpose).")
        }

        do {
            var rewriter = JSONRewriter(text: text, layout: layout)
            return .success(text: try rewriter.rewrite(), summary: summary)
        } catch let error as JSONSyntaxError {
            let position = linePosition(ofByte: error.offset, in: text)
            return .failure(
                message: "Invalid JSON at line \(position.line), column \(position.column): \(error.reason)."
            )
        } catch {
            return .failure(message: "Could not \(purpose) JSON.")
        }
    }

    private static func linePosition(ofByte offset: Int, in text: String) -> (line: Int, column: Int) {
        var line = 1
        var column = 1
        let end = text.utf8.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex) ?? text.endIndex
        for character in text[..<end] {
            if character.isNewline {
                line += 1
                column = 1
            } else {
                column += 1
            }
        }
        return (line, column)
    }
}

private struct JSONSyntaxError: Error {
    let offset: Int
    let reason: String
}

/// Checks JSON and rewrites only the whitespace between its tokens. Decoding into objects and
/// encoding them again would round large numbers, reorder keys, and drop duplicate keys.
private struct JSONRewriter {
    enum Layout {
        case indented
        case compact
    }

    private enum Expectation {
        case value
        case firstItemOrEnd
        case key
        case separatorOrEnd
    }

    /// Indentation makes the output grow with the square of the depth.
    private static let maximumIndentedDepth = 512

    private let input: [UInt8]
    private let layout: Layout
    private let lineEnding: [UInt8]
    private var output: [UInt8] = []
    private var index = 0
    /// Closing bracket of every open container. A stack instead of recursion, so that deeply
    /// nested input cannot overflow the call stack.
    private var closers: [UInt8] = []

    init(text: String, layout: Layout) {
        input = Array(text.utf8)
        self.layout = layout
        lineEnding = layout == .indented
            ? Array(TextLineTools.preferredLineEnding(in: input).rawValue.utf8)
            : []
        output.reserveCapacity(input.count)
    }

    mutating func rewrite() throws -> String {
        var expectation = Expectation.value
        copyByteOrderMark()

        while true {
            skipWhitespace()

            switch expectation {
            case .value:
                expectation = try copyValue()

            case .firstItemOrEnd:
                if current == closers.last {
                    closeContainer(isEmpty: true)
                    expectation = .separatorOrEnd
                } else {
                    startLine()
                    expectation = closers.last == UInt8(ascii: "}") ? .key : .value
                }

            case .key:
                guard current == UInt8(ascii: "\"") else {
                    throw failure("expected a property name in double quotes")
                }
                try copyString()
                skipWhitespace()
                guard current == UInt8(ascii: ":") else {
                    throw failure("expected ':' after the property name")
                }
                copyByte()
                if layout == .indented {
                    output.append(UInt8(ascii: " "))
                }
                expectation = .value

            case .separatorOrEnd:
                guard let closer = closers.last else {
                    guard current == nil else {
                        throw failure("unexpected text after the JSON value")
                    }
                    appendTerminalLineEnding()
                    return String(decoding: output, as: UTF8.self)
                }

                if current == UInt8(ascii: ",") {
                    copyByte()
                    startLine()
                    expectation = closer == UInt8(ascii: "}") ? .key : .value
                } else if current == closer {
                    closeContainer(isEmpty: false)
                } else {
                    throw failure("expected ',' or '\(Character(UnicodeScalar(closer)))'")
                }
            }
        }
    }

    private mutating func copyValue() throws -> Expectation {
        switch current {
        case UInt8(ascii: "{"):
            try openContainer(closer: UInt8(ascii: "}"))
            return .firstItemOrEnd
        case UInt8(ascii: "["):
            try openContainer(closer: UInt8(ascii: "]"))
            return .firstItemOrEnd
        case UInt8(ascii: "\""):
            try copyString()
        case let byte where byte == UInt8(ascii: "-") || isDigit(byte):
            try copyNumber()
        default:
            guard copyLiteral("true") || copyLiteral("false") || copyLiteral("null") else {
                throw failure("expected a value")
            }
        }
        return .separatorOrEnd
    }

    // MARK: Containers and layout

    private mutating func openContainer(closer: UInt8) throws {
        guard layout == .compact || closers.count < Self.maximumIndentedDepth else {
            throw failure("nested more than \(Self.maximumIndentedDepth) levels deep, which is too deep to format")
        }
        copyByte()
        closers.append(closer)
    }

    private mutating func closeContainer(isEmpty: Bool) {
        closers.removeLast()
        if !isEmpty {
            startLine()
        }
        copyByte()
    }

    private mutating func startLine() {
        guard layout == .indented else {
            return
        }
        output.append(contentsOf: lineEnding)
        output.append(contentsOf: repeatElement(UInt8(ascii: " "), count: closers.count * 2))
    }

    private mutating func appendTerminalLineEnding() {
        if layout == .indented, input.last == Self.newline || input.last == Self.carriageReturn {
            output.append(contentsOf: lineEnding)
        }
    }

    // MARK: Scalars

    private mutating func copyLiteral(_ literal: StaticString) -> Bool {
        let length = literal.utf8CodeUnitCount
        let bytes = UnsafeBufferPointer(start: literal.utf8Start, count: length)
        guard input[index...].starts(with: bytes) else {
            return false
        }
        output.append(contentsOf: bytes)
        index += length
        return true
    }

    private mutating func copyNumber() throws {
        if current == UInt8(ascii: "-") {
            copyByte()
        }
        if current == UInt8(ascii: "0") {
            copyByte()
            if isDigit(current) {
                throw failure("a number cannot start with 0")
            }
        } else {
            try copyDigits()
        }
        if current == UInt8(ascii: ".") {
            copyByte()
            try copyDigits()
        }
        if current == UInt8(ascii: "e") || current == UInt8(ascii: "E") {
            copyByte()
            if current == UInt8(ascii: "+") || current == UInt8(ascii: "-") {
                copyByte()
            }
            try copyDigits()
        }
    }

    private mutating func copyDigits() throws {
        guard isDigit(current) else {
            throw failure("expected a digit")
        }
        while isDigit(current) {
            copyByte()
        }
    }

    private mutating func copyString() throws {
        let start = index
        copyByte()
        while let byte = current {
            switch byte {
            case UInt8(ascii: "\""):
                copyByte()
                return
            case UInt8(ascii: "\\"):
                try copyEscape()
            case 0..<0x20:
                throw failure("line breaks and control characters must be escaped inside a string")
            default:
                copyByte()
            }
        }
        throw JSONSyntaxError(offset: start, reason: "this string is not closed")
    }

    private mutating func copyEscape() throws {
        let start = index
        copyByte()
        guard let kind = current, #""\/bfnrtu"#.utf8.contains(kind) else {
            throw JSONSyntaxError(offset: start, reason: "unknown escape sequence")
        }
        copyByte()
        guard kind == UInt8(ascii: "u") else {
            return
        }
        for _ in 0..<4 {
            guard let byte = current, UnicodeScalar(byte).properties.isASCIIHexDigit else {
                throw JSONSyntaxError(offset: start, reason: "\\u needs four hexadecimal digits")
            }
            copyByte()
        }
    }

    // MARK: Input

    private static let newline = UInt8(ascii: "\n")
    private static let carriageReturn = UInt8(ascii: "\r")

    private var current: UInt8? {
        index < input.count ? input[index] : nil
    }

    private func isDigit(_ byte: UInt8?) -> Bool {
        guard let byte else {
            return false
        }
        return (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    private mutating func copyByte() {
        output.append(input[index])
        index += 1
    }

    /// Pasted text can start with this invisible character. It is not part of the JSON.
    private mutating func copyByteOrderMark() {
        let mark: [UInt8] = [0xEF, 0xBB, 0xBF]
        if input.starts(with: mark) {
            output.append(contentsOf: mark)
            index = mark.count
        }
    }

    private mutating func skipWhitespace() {
        while let byte = current,
              byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t")
                || byte == Self.newline || byte == Self.carriageReturn {
            index += 1
        }
    }

    private func failure(_ reason: String) -> JSONSyntaxError {
        JSONSyntaxError(offset: index, reason: index < input.count ? reason : "the text ends too early, \(reason)")
    }
}
