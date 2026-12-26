import Foundation

public enum URLTools {
    private static let urlPattern = #"https?://[^\s<>"']+"#

    public static let trackingParameters: Set<String> = [
        "utm_source",
        "utm_medium",
        "utm_campaign",
        "utm_term",
        "utm_content",
        "fbclid",
        "gclid",
        "msclkid"
    ]

    public static func encode(_ text: String) -> TextTransformResult {
        guard let encoded = text.addingPercentEncoding(withAllowedCharacters: urlComponentAllowedCharacters) else {
            return .failure(message: "Could not URL encode text.")
        }

        return .success(text: encoded, summary: "URL encoded text.")
    }

    public static func decode(_ text: String) -> TextTransformResult {
        guard let decoded = text.removingPercentEncoding else {
            return .failure(message: "Could not URL decode text.")
        }

        return .success(text: decoded, summary: "URL decoded text.")
    }

    public static func removeTrackingParameters(_ text: String) -> TextTransformResult {
        var removedCount = 0
        let cleanedText = replaceURLMatches(in: text) { urlText in
            let cleaned = cleanURLString(urlText)
            removedCount += cleaned.removedCount
            return cleaned.text
        }

        let summary = removedCount == 1
            ? "Removed 1 tracking parameter."
            : "Removed \(removedCount) tracking parameters."

        return .success(text: cleanedText, summary: summary)
    }

    public static func extractURLStrings(in text: String) -> [String] {
        urlMatches(in: text).map(\.url)
    }

    private static func cleanURLString(_ text: String) -> (text: String, removedCount: Int) {
        let fragmentStart = text.firstIndex(of: "#") ?? text.endIndex
        guard let queryMark = text[..<fragmentStart].firstIndex(of: "?") else {
            return (text, 0)
        }

        // Works on the original characters. Rebuilding the URL from decoded query items would
        // re-encode the parameters that stay, and `%2B` or `%3B` would change meaning.
        let items = text[text.index(after: queryMark)..<fragmentStart]
            .split(separator: "&", omittingEmptySubsequences: false)
        let keptItems = items.filter { !isTrackingParameter($0) }
        let removedCount = items.count - keptItems.count
        guard removedCount > 0 else {
            return (text, 0)
        }

        let query = keptItems.isEmpty ? "" : "?" + keptItems.joined(separator: "&")
        return (text[..<queryMark] + query + text[fragmentStart...], removedCount)
    }

    private static func isTrackingParameter(_ item: Substring) -> Bool {
        let name = item.prefix { $0 != "=" }
        return trackingParameters.contains((name.removingPercentEncoding ?? String(name)).lowercased())
    }

    private static func replaceURLMatches(in text: String, transform: (String) -> String) -> String {
        let matches = urlMatches(in: text)
        guard !matches.isEmpty else {
            return text
        }

        let source = text as NSString
        let result = NSMutableString()
        var end = 0
        for match in matches {
            result.append(source.substring(with: NSRange(location: end, length: match.range.location - end)))
            result.append(transform(match.url) + match.trailingText)
            end = NSMaxRange(match.range)
        }

        result.append(source.substring(from: end))
        return result as String
    }

    private static func urlMatches(in text: String) -> [(url: String, trailingText: String, range: NSRange)] {
        guard let regex = try? NSRegularExpression(pattern: urlPattern) else {
            return []
        }

        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length))
            .map { match in
                let raw = source.substring(with: match.range)
                let parts = trimmedURLMatch(raw)
                return (url: parts.url, trailingText: parts.trailingText, range: match.range)
            }
    }

    private static func trimmedURLMatch(_ raw: String) -> (url: String, trailingText: String) {
        // Closing brackets belong to the URL only while they have an opening partner.
        var unmatchedParentheses = 0
        var unmatchedBrackets = 0
        for character in raw {
            switch character {
            case ")": unmatchedParentheses += 1
            case "(": unmatchedParentheses -= 1
            case "]": unmatchedBrackets += 1
            case "[": unmatchedBrackets -= 1
            default: break
            }
        }

        var end = raw.endIndex
        trimming: while end > raw.startIndex {
            let previous = raw.index(before: end)
            switch raw[previous] {
            case ".", ",", ";":
                break
            case ")" where unmatchedParentheses > 0:
                unmatchedParentheses -= 1
            case "]" where unmatchedBrackets > 0:
                unmatchedBrackets -= 1
            default:
                break trimming
            }
            end = previous
        }

        return (String(raw[..<end]), String(raw[end...]))
    }

    private static var urlComponentAllowedCharacters: CharacterSet {
        CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    }
}
