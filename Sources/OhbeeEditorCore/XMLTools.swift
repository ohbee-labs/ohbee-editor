import Foundation

public enum XMLTools {
    /// Indentation makes the output grow with the square of the depth.
    private static let maximumDepth = 512
    private static let declarationMessage = "XML document type and entity declarations are not supported."

    public static func format(_ text: String) -> TextTransformResult {
        rewrite(text, purpose: "format", options: .nodePrettyPrint, summary: "Formatted XML.")
    }

    public static func minify(_ text: String) -> TextTransformResult {
        rewrite(text, purpose: "minify", options: [], summary: "Minified XML.")
    }

    private static func rewrite(
        _ text: String,
        purpose: String,
        options: XMLNode.Options,
        summary: String
    ) -> TextTransformResult {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(message: "Enter XML to \(purpose).")
        }
        if let problem = unsupportedFeature(in: text) {
            return .failure(message: problem)
        }

        do {
            // The scan above can disagree with the real parser, so external entities are also
            // turned off here and any document type the parser found is refused.
            let document = try XMLDocument(xmlString: text, options: [.nodeLoadExternalEntitiesNever])
            guard document.dtd == nil else {
                return .failure(message: declarationMessage)
            }
            return .success(text: document.xmlString(options: options), summary: summary)
        } catch {
            return .failure(message: "Invalid XML: \(error.localizedDescription)")
        }
    }

    /// Looks for declarations and excessive nesting before any of the text reaches the parser.
    /// Comments, CDATA sections and processing instructions are skipped, because markup inside
    /// them has no meaning.
    private static func unsupportedFeature(in text: String) -> String? {
        let bytes = Array(text.utf8)
        var index = 0
        var depth = 0

        func hasPrefix(_ prefix: String, at start: Int) -> Bool {
            bytes[start...].starts(with: prefix.utf8)
        }

        func endOfSection(from start: Int, terminator: String) -> Int {
            var position = start
            while position < bytes.count {
                if hasPrefix(terminator, at: position) {
                    return position + terminator.utf8.count
                }
                position += 1
            }
            return bytes.count
        }

        while index < bytes.count {
            guard bytes[index] == UInt8(ascii: "<") else {
                index += 1
                continue
            }

            if hasPrefix("<!--", at: index) {
                // XML forbids "--" inside a comment. The parser reports one error for each pair,
                // so a long line of hyphens could use gigabytes of memory.
                index = endOfSection(from: index + 4, terminator: "--")
                guard index == bytes.count || bytes[index] == UInt8(ascii: ">") else {
                    return "Invalid XML: a comment cannot contain \"--\"."
                }
            } else if hasPrefix("<![CDATA[", at: index) {
                index = endOfSection(from: index + 9, terminator: "]]>")
            } else if hasPrefix("<?", at: index) {
                index = endOfSection(from: index + 2, terminator: "?>")
            } else if hasPrefix("<!", at: index) {
                return declarationMessage
            } else if hasPrefix("</", at: index) {
                depth -= 1
                index += 2
            } else {
                let end = endOfTag(in: bytes, from: index + 1)
                if end <= bytes.count, bytes[end - 1] == UInt8(ascii: ">"), bytes[end - 2] != UInt8(ascii: "/") {
                    depth += 1
                }
                guard depth <= maximumDepth else {
                    return "XML nested more than \(maximumDepth) levels deep is not supported."
                }
                index = end
            }
        }

        return nil
    }

    /// Index just past the `>` that closes a tag. A `>` inside a quoted attribute does not count.
    private static func endOfTag(in bytes: [UInt8], from start: Int) -> Int {
        var quote: UInt8?
        var index = start
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if let openQuote = quote {
                if byte == openQuote {
                    quote = nil
                }
            } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                quote = byte
            } else if byte == UInt8(ascii: ">") {
                break
            }
        }
        return index
    }
}
