import Foundation

/// Whether `EditorDocument.text` really holds the content of the backing file.
public enum DocumentLoadState: Equatable {
    case loaded
    /// The file is being read; `text` is an empty placeholder.
    case loading
    /// The file could not be read; `text` is an empty placeholder.
    case failed
}

public struct EditorDocument: Identifiable, Codable, Equatable {
    public let id: UUID
    public var title: String
    public var text: String
    public var fileURL: URL?
    public var isScratch: Bool
    public var isDirty: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var language: EditorLanguage?
    public var sessionTextFileName: String?
    /// Persistent access granted by a user-selected open/save panel when App Sandbox is enabled.
    public var securityScopedBookmark: Data?

    /// How the backing file stores its text. Nil means UTF-8.
    public var fileEncoding: TextFileEncoding?

    /// State of the backing file when its text was last read or written. Nil when unknown.
    public var fileVersion: FileVersion?

    /// Set to true when the file on disk exceeds LargeFilePolicy.normalByteLimit.
    /// Not persisted in the session. Defaults to false on decode.
    public var isLargeFile: Bool = false

    /// Set to true when the file on disk is not writable. Not persisted. Defaults to false on decode.
    public var isReadOnly: Bool = false

    /// Set to true when a file-backed document's backing file no longer exists on disk.
    /// Clean file-backed text is never persisted (it is re-read from disk on restore), so a
    /// missing file means the content is unrecoverable. Not persisted. Defaults to false on decode.
    public var isMissingFile: Bool = false

    /// The file may still exist, but this sandboxed process needs the user to grant access again.
    /// Runtime-only so older sessions decode without migration ceremony.
    public var requiresFileAuthorization: Bool = false

    /// Runtime-only. A buffer that is not `.loaded` must never be edited or written to disk.
    public var loadState: DocumentLoadState = .loaded

    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "bmp", "svg"]

    public var isImageFile: Bool {
        guard let ext = fileURL?.pathExtension.lowercased() else { return false }
        return Self.imageExtensions.contains(ext)
    }

    /// Why this tab has no usable text, or nil when `text` is the real content. Editing, saving,
    /// and text tools all check this, so a placeholder is never mistaken for an empty document.
    public var textUnavailableReason: String? {
        if isImageFile {
            return "images are view-only."
        }

        switch loadState {
        case .loaded:
            return nil
        case .loading:
            return "the file is still loading."
        case .failed:
            if requiresFileAuthorization {
                return "file access must be restored first."
            }
            guard sessionTextFileName == nil else {
                return "its unsaved text could not be read."
            }
            return isMissingFile
                ? "the original file was moved or deleted."
                : "the file could not be read."
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, text, fileURL, isScratch, isDirty, createdAt, updatedAt, language, sessionTextFileName, securityScopedBookmark
        case fileEncoding, fileVersion
    }

    public init(
        id: UUID,
        title: String,
        text: String,
        fileURL: URL?,
        isScratch: Bool,
        isDirty: Bool,
        createdAt: Date,
        updatedAt: Date,
        language: EditorLanguage? = nil,
        sessionTextFileName: String? = nil,
        securityScopedBookmark: Data? = nil,
        fileEncoding: TextFileEncoding? = nil,
        fileVersion: FileVersion? = nil,
        isLargeFile: Bool = false,
        isReadOnly: Bool = false,
        isMissingFile: Bool = false,
        requiresFileAuthorization: Bool = false
    ) {
        self.id = id
        self.title = title
        self.text = text
        self.fileURL = fileURL
        self.isScratch = isScratch
        self.isDirty = isDirty
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.language = language
        self.sessionTextFileName = sessionTextFileName
        self.securityScopedBookmark = securityScopedBookmark
        self.fileEncoding = fileEncoding
        self.fileVersion = fileVersion
        self.isLargeFile = isLargeFile
        self.isReadOnly = isReadOnly
        self.isMissingFile = isMissingFile
        self.requiresFileAuthorization = requiresFileAuthorization
    }

    public var effectiveLanguage: EditorLanguage {
        language ?? EditorLanguage.inferred(from: fileURL)
    }

    private static let summaryLength = 60

    /// The title and the start of the first line, to tell notes apart. For places that the user
    /// asks for: a note can hold a secret, so its text must not appear in tab or window titles.
    public var noteSummary: String {
        let start = text.prefix(1_000).drop(while: \.isWhitespace)
        let line = start.prefix(while: { !$0.isNewline })
        guard !line.isEmpty else { return title }
        return "\(title): \(line.prefix(Self.summaryLength))\(line.count > Self.summaryLength ? "…" : "")"
    }

    static func scratchTitle(index: Int) -> String {
        "Note \(index)"
    }

    public static func scratch(index: Int) -> EditorDocument {
        let now = Date()

        return EditorDocument(
            id: UUID(),
            title: scratchTitle(index: index),
            text: "",
            fileURL: nil,
            isScratch: true,
            isDirty: false,
            createdAt: now,
            updatedAt: now
        )
    }

    // Runtime file classifications are intentionally excluded from document identity. The load
    // state is included because it decides whether `text` is real content.
    public static func == (lhs: EditorDocument, rhs: EditorDocument) -> Bool {
        lhs.id == rhs.id &&
        lhs.title == rhs.title &&
        lhs.text == rhs.text &&
        lhs.fileURL == rhs.fileURL &&
        lhs.isScratch == rhs.isScratch &&
        lhs.isDirty == rhs.isDirty &&
        lhs.createdAt == rhs.createdAt &&
        lhs.updatedAt == rhs.updatedAt &&
        lhs.language == rhs.language &&
        lhs.sessionTextFileName == rhs.sessionTextFileName &&
        lhs.securityScopedBookmark == rhs.securityScopedBookmark &&
        lhs.loadState == rhs.loadState
    }
}
