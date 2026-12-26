import Foundation

public struct EditorFileMetadata: Equatable {
    public let byteCount: Int64?
    public let creationDate: Date?
    public let author: String?

    public init(byteCount: Int64?, creationDate: Date?, author: String?) {
        self.byteCount = byteCount
        self.creationDate = creationDate
        self.author = author
    }
}

public enum EditorFileError: LocalizedError {
    case unreadableText
    case tooLarge(maximumByteCount: Int)

    public var errorDescription: String? {
        switch self {
        case .unreadableText:
            return "The selected file could not be read as text."
        case let .tooLarge(maximumByteCount):
            return "The file is larger than the \(maximumByteCount / 1_048_576) MB limit."
        }
    }
}

/// Identifies the state of a file on disk, to notice that another program changed it.
public struct FileVersion: Codable, Equatable {
    let modificationTime: TimeInterval
    let byteCount: Int64
}

public struct TextFileContent {
    public let text: String
    public let encoding: TextFileEncoding
    /// Taken before the file was read, so that a change during reading is noticed later.
    public let version: FileVersion?
}

public struct EditorFileIO {
    public init() {}

    public func openDocument(from fileURL: URL) throws -> EditorDocument {
        let content = try readContent(from: fileURL)
        let now = Date()
        let fileSize = Self.byteCount(of: fileURL) ?? 0
        let isLargeFile = LargeFilePolicy.classify(byteCount: fileSize) != .normal

        return EditorDocument(
            id: UUID(),
            title: fileURL.lastPathComponent,
            text: content.text,
            fileURL: fileURL,
            isScratch: false,
            isDirty: false,
            createdAt: now,
            updatedAt: now,
            fileEncoding: content.encoding,
            fileVersion: content.version,
            isLargeFile: isLargeFile
        )
    }

    /// Writes the document in the encoding it was read with. Returns the encoding used, which is
    /// UTF-8 when the original one cannot store the text any more.
    @discardableResult
    public func save(_ document: EditorDocument, to fileURL: URL) throws -> TextFileEncoding {
        // An atomic write replaces the item at the path. Without this a symbolic link would turn
        // into a regular file and the file it points to would stay unchanged.
        let targetURL = fileURL.resolvingSymlinksInPath()

        if let encoding = document.fileEncoding, encoding != .utf8, let data = encoding.encode(document.text) {
            let wasRecorded = getxattr(targetURL.path, Self.encodingAttribute, nil, 0, 0, 0) >= 0
            try data.write(to: targetURL, options: .atomic)
            // An atomic write creates a new file. Without this attribute an encoding such as
            // Shift-JIS could not be recognized when the file is opened again.
            if wasRecorded || encoding.needsRecording, let name = encoding.recordedName {
                Self.setExtendedAttribute(Self.encodingAttribute, to: Data(name.utf8), of: targetURL)
            }
            return encoding
        }

        try document.text.write(to: targetURL, atomically: true, encoding: .utf8)
        return .utf8
    }

    private static let encodingAttribute = "com.apple.TextEncoding"

    private static func setExtendedAttribute(_ name: String, to value: Data, of fileURL: URL) {
        _ = value.withUnsafeBytes {
            setxattr(fileURL.path, name, $0.baseAddress, value.count, 0, 0)
        }
    }

    public func readText(from fileURL: URL) throws -> String {
        try readContent(from: fileURL).text
    }

    public func readContent(from fileURL: URL) throws -> TextFileContent {
        let version = Self.version(of: fileURL)
        let data = try Data(contentsOf: fileURL)
        if let decoded = TextFileEncoding.decode(data) {
            return TextFileContent(text: decoded.text, encoding: decoded.encoding, version: version)
        }

        // Uses the encoding that another app recorded in the file's metadata, if any.
        var recordedEncoding = String.Encoding.utf8
        if let text = try? String(contentsOf: fileURL, usedEncoding: &recordedEncoding) {
            return TextFileContent(text: text, encoding: TextFileEncoding(recorded: recordedEncoding, text: text, data: data), version: version)
        }

        if let decoded = TextFileEncoding.decodeAsWindowsLatin(data) {
            return TextFileContent(text: decoded.text, encoding: decoded.encoding, version: version)
        }

        throw EditorFileError.unreadableText
    }

    /// Returns nil when the file is missing or its attributes cannot be read.
    public static func version(of fileURL: URL) -> FileVersion? {
        let path = fileURL.resolvingSymlinksInPath().path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let modificationDate = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? NSNumber else {
            return nil
        }

        return FileVersion(
            modificationTime: modificationDate.timeIntervalSinceReferenceDate,
            byteCount: size.int64Value
        )
    }

    /// Returns the file size in bytes, or nil if the file attributes cannot be read.
    public static func byteCount(of fileURL: URL) -> Int? {
        guard let byteCount = metadata(for: fileURL)?.byteCount else { return nil }
        return Int(byteCount)
    }

    /// Returns local filesystem metadata for a file-backed document, or nil when the file is unavailable.
    public static func metadata(for fileURL: URL) -> EditorFileMetadata? {
        // `attributesOfItem` describes a symbolic link itself, not the file it points to.
        let path = fileURL.resolvingSymlinksInPath().path
        guard FileManager.default.fileExists(atPath: path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return nil
        }

        let size = (attrs[.size] as? NSNumber)?.int64Value
        let created = attrs[.creationDate] as? Date
        let ownerName = (attrs[.ownerAccountName] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = ownerName.flatMap { $0.isEmpty ? nil : $0 }

        return EditorFileMetadata(
            byteCount: size,
            creationDate: created,
            author: author
        )
    }

    /// Detects SVG content independently of the filename so a renamed SVG cannot bypass
    /// the stricter vector-image size policy before AppKit parses it.
    public static func isLikelySVG(at fileURL: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4096), !data.isEmpty else { return false }
        var prefix = String(decoding: data, as: UTF8.self)
        if prefix.hasPrefix("\u{feff}") { prefix.removeFirst() }
        let lowered = prefix.lowercased()
        return lowered.contains("<svg")
            || (lowered.contains("<?xml") && lowered.contains("svg"))
    }
}
