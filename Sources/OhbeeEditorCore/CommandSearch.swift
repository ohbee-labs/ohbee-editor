import Foundation

/// Finds commands by the words that a person types.
public enum CommandSearch {
    /// Returns the indices of the commands that contain every word of the query, best match first.
    /// Commands that match equally well keep their order.
    ///
    /// The title counts for more than the other text, so that typing the name of a command always
    /// selects that command: "duplicate line" must not run "Remove Duplicate Lines".
    public static func rankedIndices(of commands: [(title: String, otherText: String)], query: String) -> [Int] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else {
            return Array(commands.indices)
        }

        let phrase = words.joined(separator: " ")
        let ranked = commands.indices.compactMap { index -> (rank: Int, index: Int)? in
            let command = commands[index]
            return rank(title: command.title, otherText: command.otherText, phrase: phrase, words: words)
                .map { (rank: $0, index: index) }
        }
        return ranked.sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.map(\.index)
    }

    private static func rank(title: String, otherText: String, phrase: String, words: [String]) -> Int? {
        if let range = find(phrase, in: title) {
            if range == title.startIndex..<title.endIndex { return 0 }
            return range.lowerBound == title.startIndex ? 1 : 2
        }
        if words.allSatisfy({ find($0, in: title) != nil }) { return 3 }

        let wholeText = "\(title) \(otherText)"
        return words.allSatisfy { find($0, in: wholeText) != nil } ? 4 : nil
    }

    private static func find(_ text: String, in other: String) -> Range<String.Index>? {
        other.range(of: text, options: [.caseInsensitive, .diacriticInsensitive])
    }
}
