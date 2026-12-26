import Foundation

/// How a file stores its text, kept so that saving writes it back the same way.
public struct TextFileEncoding: Codable, Equatable {
    public static let utf8 = TextFileEncoding(.utf8)

    private static let withByteOrderMark: [(mark: [UInt8], encoding: String.Encoding)] = [
        ([0xEF, 0xBB, 0xBF], .utf8),
        // UTF-32 LE starts with the UTF-16 LE mark, so it has to be checked first.
        ([0xFF, 0xFE, 0x00, 0x00], .utf32LittleEndian),
        ([0x00, 0x00, 0xFE, 0xFF], .utf32BigEndian),
        ([0xFF, 0xFE], .utf16LittleEndian),
        ([0xFE, 0xFF], .utf16BigEndian)
    ]

    private let rawValue: UInt
    private let hasByteOrderMark: Bool

    init(_ encoding: String.Encoding, hasByteOrderMark: Bool = false) {
        rawValue = encoding.rawValue
        self.hasByteOrderMark = hasByteOrderMark
    }

    private var encoding: String.Encoding {
        String.Encoding(rawValue: rawValue)
    }

    public var displayName: String {
        switch encoding {
        case .utf8:
            return hasByteOrderMark ? "UTF-8 with BOM" : "UTF-8"
        case .utf16LittleEndian:
            return "UTF-16 LE"
        case .utf16BigEndian:
            return "UTF-16 BE"
        case .utf32LittleEndian:
            return "UTF-32 LE"
        case .utf32BigEndian:
            return "UTF-32 BE"
        default:
            return String.localizedName(of: encoding)
        }
    }

    /// Whether the bytes alone do not tell how to read them. Windows Latin is what this app assumes
    /// for unknown files, so it is left out: recording it would present a guess as a fact.
    var needsRecording: Bool {
        !hasByteOrderMark && encoding != .utf8 && encoding != .windowsCP1252
    }

    /// The value macOS apps keep in a file's `com.apple.TextEncoding` attribute, "name;number".
    var recordedName: String? {
        var recorded = encoding
        if hasByteOrderMark {
            // The mark gives the byte order. Naming it too would make other apps show the mark as text.
            switch encoding {
            case .utf16LittleEndian, .utf16BigEndian: recorded = .utf16
            case .utf32LittleEndian, .utf32BigEndian: recorded = .utf32
            default: break
            }
        }

        let number = CFStringConvertNSStringEncodingToEncoding(recorded.rawValue)
        guard number != kCFStringEncodingInvalidId,
              let name = CFStringConvertEncodingToIANACharSetName(number) else {
            return nil
        }
        return "\(name);\(number)"
    }

    /// Decodes a file that is UTF-8 or starts with a byte order mark.
    static func decode(_ data: Data) -> (text: String, encoding: TextFileEncoding)? {
        for (mark, encoding) in withByteOrderMark where data.starts(with: mark) {
            let fileEncoding = TextFileEncoding(encoding, hasByteOrderMark: true)
            // Foundation ignores an incomplete character at the end, and saving would drop it.
            if let text = String(data: data.dropFirst(mark.count), encoding: encoding),
               fileEncoding.encode(text) == data {
                return (text, fileEncoding)
            }
        }

        return String(data: data, encoding: .utf8).map { ($0, .utf8) }
    }

    /// For text that Foundation decoded with help of the file's metadata. "UTF-16" alone does not
    /// say which byte order the file uses, so this finds the encoding that gives the same bytes.
    init(recorded encoding: String.Encoding, text: String, data: Data) {
        let candidates = [encoding, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian]
            .map { TextFileEncoding($0) }
        self = candidates.first { $0.encode(text) == data } ?? TextFileEncoding(encoding)
    }

    /// Last resort for old single-byte files. Every accepted byte maps to one character, so an
    /// unedited save writes the same bytes even when the guess is wrong. A NUL means binary data.
    static func decodeAsWindowsLatin(_ data: Data) -> (text: String, encoding: TextFileEncoding)? {
        guard !data.contains(0), let text = String(data: data, encoding: .windowsCP1252) else {
            return nil
        }

        let encoding = TextFileEncoding(.windowsCP1252)
        return encoding.encode(text) == data ? (text, encoding) : nil
    }

    /// Nil when the text has characters that this encoding cannot store.
    func encode(_ text: String) -> Data? {
        guard let body = text.data(using: encoding, allowLossyConversion: false) else {
            return nil
        }

        let mark = hasByteOrderMark
            ? Self.withByteOrderMark.first { $0.encoding == encoding }?.mark ?? []
            : []
        return Data(mark) + body
    }
}
