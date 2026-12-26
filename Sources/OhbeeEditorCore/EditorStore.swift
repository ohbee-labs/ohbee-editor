import Foundation
import OSLog
import SwiftUI

private final class SearchEvaluationCancellation {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

public enum StatusMessageTone {
    case neutral
    case success
    case warning
}

public struct SaveAllResult: Equatable {
    public let savedCount: Int
    public let skippedScratchCount: Int
    public let skippedCleanCount: Int
    public let skippedReadOnlyCount: Int
    public let skippedUnauthorizedCount: Int
    public let failedCount: Int
    /// Saved files whose original encoding could not store the text any more.
    public let convertedToUTF8Count: Int
    /// Files that another program changed. They are saved one by one, after a warning.
    public let skippedChangedCount: Int

    public init(
        savedCount: Int,
        skippedScratchCount: Int,
        skippedCleanCount: Int,
        skippedReadOnlyCount: Int,
        skippedUnauthorizedCount: Int = 0,
        failedCount: Int,
        convertedToUTF8Count: Int = 0,
        skippedChangedCount: Int = 0
    ) {
        self.savedCount = savedCount
        self.skippedScratchCount = skippedScratchCount
        self.skippedCleanCount = skippedCleanCount
        self.skippedReadOnlyCount = skippedReadOnlyCount
        self.skippedUnauthorizedCount = skippedUnauthorizedCount
        self.failedCount = failedCount
        self.convertedToUTF8Count = convertedToUTF8Count
        self.skippedChangedCount = skippedChangedCount
    }
}

public final class EditorStore: ObservableObject {
    public static let maxDocumentCount = 50
    private static let recentFilesKey = "ohbee.recentFiles"
    private static let recentFileRecordsKey = "ohbee.recentFileRecords"
    private static let maxRecentFiles = 10
    private static let maxRecentlyClosedFiles = 10

    @Published public private(set) var documents: [EditorDocument]
    @Published public var selectedDocumentID: EditorDocument.ID? {
        willSet {
            if newValue != selectedDocumentID { commitPendingInput?() }
        }
    }
    /// Asks the editor to finish a word that an input method is still composing. Until then the
    /// word is only on screen, so saving, quitting, or leaving the tab would lose it.
    public var commitPendingInput: (() -> Void)?
    @Published public private(set) var statusMessage: String?
    @Published public private(set) var statusMessageTone: StatusMessageTone = .neutral
    /// A result in the status message that is worth copying, such as a checksum.
    @Published public private(set) var statusCopyText: String?
    @Published public var searchOptions = SearchOptions()
    @Published public private(set) var currentMatchIndex: Int?
    @Published public private(set) var recentFiles: [URL]
    @Published public private(set) var recentlyClosedFileURLs: [URL] = []
    @Published public private(set) var searchSummary = SearchSummary(matchCount: 0, currentMatchIndex: nil)
    /// Changes only when a search action should move the editor selection to a result.
    @Published public private(set) var searchSelectionRequest = 0

    private let sessionStore: SessionPersisting
    private let fileIO: EditorFileIO
    private let sessionSaveDebounceInterval: TimeInterval
    private let sessionPersistenceQueue = DispatchQueue(
        label: "link.ohbee.editor.session-persistence",
        qos: .utility
    )
    private var pendingSessionSave: DispatchWorkItem?
    private var activeSecurityScopedURLs = Set<URL>()
    private var inFlightFileAccessCounts: [URL: Int] = [:]
    private var recentFileBookmarks: [String: Data]
    private var cachedSearchRanges: [NSRange] = []
    /// True from an edit or a new query until its results are in.
    public private(set) var isSearchUpdating = false
    private var searchEvaluationGeneration = 0
    private var pendingSearchEvaluation: DispatchWorkItem?
    private var pendingSearchCancellation: SearchEvaluationCancellation?
    private var didReportBookmarkFailure = false

    private static let logger = Logger(subsystem: "link.ohbee.editor", category: "file-access")

    private struct RecentFileRecord: Codable {
        let path: String
        let bookmark: Data?
    }

    public init(
        documents: [EditorDocument]? = nil,
        selectedDocumentID: EditorDocument.ID? = nil,
        sessionStore: SessionPersisting = LocalSessionStore(),
        fileIO: EditorFileIO = EditorFileIO(),
        sessionSaveDebounceInterval: TimeInterval = 0.5
    ) {
        self.sessionStore = sessionStore
        self.fileIO = fileIO
        self.sessionSaveDebounceInterval = sessionSaveDebounceInterval

        let records = Self.loadRecentFileRecords()
        let legacyPaths = UserDefaults.standard.stringArray(forKey: Self.recentFilesKey) ?? []
        let paths = records.isEmpty ? legacyPaths : records.map(\.path)
        var seenRecentFileKeys = Set<String>()
        self.recentFiles = paths.compactMap { path in
            let url = URL(fileURLWithPath: path)
            return seenRecentFileKeys.insert(Self.urlKey(url)).inserted ? url : nil
        }
        var bookmarks: [String: Data] = [:]
        for record in records {
            let key = Self.urlKey(URL(fileURLWithPath: record.path))
            // Keep the first usable bookmark because records are stored newest first. Building
            // this with Dictionary(uniqueKeysWithValues:) traps when older app data contains
            // duplicate paths, preventing the app from launching at all.
            if bookmarks[key] == nil, let bookmark = record.bookmark {
                bookmarks[key] = bookmark
            }
        }
        self.recentFileBookmarks = bookmarks

        let restoreOutcome = Self.restoreSession(using: sessionStore)
        let restoredSession = restoreOutcome.session
        let requestedDocuments = documents ?? restoredSession?.documents
        let initialDocuments: [EditorDocument]
        if let requestedDocuments, !requestedDocuments.isEmpty {
            initialDocuments = requestedDocuments
        } else {
            initialDocuments = [EditorDocument.scratch(index: 1)]
        }

        self.documents = initialDocuments
        self.selectedDocumentID = selectedDocumentID
            ?? restoredSession?.selectedDocumentID
            ?? initialDocuments[0].id

        if self.selectedDocument == nil {
            self.selectedDocumentID = initialDocuments[0].id
        }

        if let warning = restoreOutcome.warning {
            self.statusMessage = warning
            self.statusMessageTone = .warning
        }

        // Resolve persistent user grants before touching restored file URLs in a sandbox.
        restoreSecurityScopedAccess()
        // Flag file-backed tabs whose backing file no longer exists. Synchronous and cheap
        // (a stat per document) so missing tabs render marked immediately, with no flash.
        markMissingBackingFiles()
        // Flag tabs that still need their text before anything can edit or save them.
        markDocumentsAwaitingText()

        // Restore text for file-backed documents whose text was not persisted in the session.
        // Deferred so init completes before async work begins.
        // Only the tabs that exist now: one opened before this runs is already being read, and a
        // second read could finish first and swallow the result of the first.
        let restoredIDs = Set(self.documents.map(\.id))
        DispatchQueue.main.async { [weak self] in
            self?.reloadFileBackedDocuments(restoredIDs)
            self?.scheduleSearchEvaluation(resetCurrentIndex: true)
        }
    }

    deinit {
        flushPendingSessionSave()
        for url in activeSecurityScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
    }

    public var selectedDocument: EditorDocument? {
        guard let selectedDocumentID else {
            return documents.first
        }

        return documents.first { $0.id == selectedDocumentID }
    }

    public var canCreateScratchDocument: Bool {
        documents.count < Self.maxDocumentCount
    }

    public var selectedLanguage: EditorLanguage {
        selectedDocument?.effectiveLanguage ?? .plainText
    }

    /// False when the selected tab has no text buffer that could be written to a file.
    public var canSaveSelectedDocument: Bool {
        guard let selectedDocument else {
            return false
        }

        return selectedDocument.textUnavailableReason == nil
    }

    public var selectedDocumentSupportsJSONTools: Bool {
        guard let selectedDocument else {
            return false
        }

        return supportsTools(for: .json, in: selectedDocument)
    }

    public var selectedDocumentSupportsXMLTools: Bool {
        guard let selectedDocument else {
            return false
        }

        return supportsTools(for: .xml, in: selectedDocument)
    }

    /// Plain text counts too: pasting JSON or XML into a new note is the usual way to use these
    /// tools, and they leave the text alone when it does not parse.
    private func supportsTools(for language: EditorLanguage, in document: EditorDocument) -> Bool {
        guard document.textUnavailableReason == nil else {
            return false
        }

        return [language, .plainText].contains(document.effectiveLanguage)
            || EditorLanguage.inferred(from: document.fileURL) == language
    }

    public var windowTitle: String {
        let documentTitle = selectedDocument.map(displayTitleForWindow) ?? "Untitled"
        return "Ohbee Editor - \(documentTitle)"
    }

    public var canReopenClosedFile: Bool {
        !recentlyClosedFileURLs.isEmpty && documents.count < Self.maxDocumentCount
    }

    public func createScratchDocument() {
        guard canCreateScratchDocument else {
            setStatus("Maximum \(Self.maxDocumentCount) tabs reached.", tone: .warning)
            return
        }

        let document = EditorDocument.scratch(index: unusedNoteNumber)

        documents.append(document)
        selectedDocumentID = document.id
        currentMatchIndex = nil
        scheduleSearchEvaluation(resetCurrentIndex: true)
        setStatus("Created \(document.title).")
        saveSession()
    }

    public func openDiffTab(baseID: EditorDocument.ID, changedID: EditorDocument.ID) {
        commitPendingInput?()
        guard let base = documents.first(where: { $0.id == baseID }),
              let changed = documents.first(where: { $0.id == changedID }) else {
            setStatus("Could not find documents to compare.", tone: .warning)
            return
        }

        guard base.textUnavailableReason == nil, changed.textUnavailableReason == nil else {
            setStatus("Cannot compare tabs whose text is not available.", tone: .warning)
            return
        }

        guard !base.isLargeFile && !changed.isLargeFile else {
            setStatus("Cannot diff large files.", tone: .warning)
            return
        }

        let baseLineCount = base.text.components(separatedBy: "\n").count
        let changedLineCount = changed.text.components(separatedBy: "\n").count
        guard baseLineCount * changedLineCount <= DiffTools.maxDiffCells else {
            setStatus(
                "Documents too large to diff (\(baseLineCount) × \(changedLineCount) lines).",
                tone: .warning
            )
            return
        }

        guard canCreateScratchDocument else {
            setStatus("Maximum \(Self.maxDocumentCount) tabs reached.", tone: .warning)
            return
        }

        let diffText = DiffTools.annotatedText(
            baseTitle: base.title,
            changedTitle: changed.title,
            base: base.text,
            changed: changed.text
        )

        var doc = EditorDocument.scratch(index: unusedNoteNumber)
        doc.title = "Diff: \(base.title) → \(changed.title)"
        doc.text = diffText
        documents.append(doc)
        selectedDocumentID = doc.id
        scheduleSearchEvaluation(resetCurrentIndex: true)
        saveSession()
        setStatus("Diff opened in new tab.")
    }

    public func moveDocument(from source: IndexSet, to destination: Int) {
        documents.move(fromOffsets: source, toOffset: destination)
        saveSession()
    }

    /// Counting the open notes would name two notes the same after one in the middle was closed.
    private var unusedNoteNumber: Int {
        let titles = Set(documents.map(\.title))
        return (1...).first { !titles.contains(EditorDocument.scratchTitle(index: $0)) } ?? 1
    }

    /// Moves the selection to a neighbouring tab, going around at the ends.
    public func selectAdjacentDocument(forward: Bool) {
        guard documents.count > 1, let index = selectedDocumentIndex else {
            return
        }

        let step = forward ? 1 : documents.count - 1
        selectDocument(documents[(index + step) % documents.count].id)
    }

    public func selectDocument(_ id: EditorDocument.ID) {
        guard documents.contains(where: { $0.id == id }) else {
            return
        }

        selectedDocumentID = id
        // Coming back to a tab must not move its caret to the first match.
        scheduleSearchEvaluation(resetCurrentIndex: true, selectOnCompletion: false)
        saveSession()
    }

    public func closeSelectedDocument() {
        guard let selectedDocumentID else {
            return
        }

        closeDocument(selectedDocumentID)
    }

    public func closeDocument(_ id: EditorDocument.ID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else {
            return
        }

        let wasSelected = selectedDocumentID == id
        let document = documents[index]
        let closedTitle = document.title
        recordClosedFileIfNeeded(document)
        documents.remove(at: index)

        if documents.isEmpty {
            let document = EditorDocument.scratch(index: 1)
            documents = [document]
            selectedDocumentID = document.id
        } else if selectedDocumentID == id {
            let nextIndex = min(index, documents.count - 1)
            selectedDocumentID = documents[nextIndex].id
        }
        reconcileSecurityScopedAccess()

        if wasSelected {
            scheduleSearchEvaluation(resetCurrentIndex: true)
        } else {
            refreshCurrentMatch()
        }
        setStatus("Closed \(closedTitle).")
        saveSession()
    }

    /// Removes a tab whose backing file no longer exists. The original content was never
    /// persisted (clean file-backed text is re-read from disk), so there is nothing to keep
    /// and no copy is written anywhere. The file is not recorded as recently closed because
    /// it cannot be reopened.
    public func discardMissingDocument(_ id: EditorDocument.ID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else {
            return
        }
        let wasSelected = selectedDocumentID == id
        let removedTitle = documents[index].title
        documents.remove(at: index)

        if documents.isEmpty {
            let document = EditorDocument.scratch(index: 1)
            documents = [document]
            selectedDocumentID = document.id
        } else if selectedDocumentID == id {
            let nextIndex = min(index, documents.count - 1)
            selectedDocumentID = documents[nextIndex].id
        }
        reconcileSecurityScopedAccess()

        if wasSelected {
            scheduleSearchEvaluation(resetCurrentIndex: true)
        } else {
            refreshCurrentMatch()
        }
        setStatus("Removed \(removedTitle): original file was deleted.", tone: .warning)
        saveSession()
    }

    public func closeOtherDocuments(keeping id: EditorDocument.ID) {
        guard let document = documents.first(where: { $0.id == id }) else {
            return
        }

        let changesSelection = selectedDocumentID != id
        recordClosedFilesIfNeeded(documents.filter { $0.id != id })
        let closedCount = max(documents.count - 1, 0)
        documents = [document]
        reconcileSecurityScopedAccess()
        selectedDocumentID = document.id
        if changesSelection {
            scheduleSearchEvaluation(resetCurrentIndex: true)
        } else {
            refreshCurrentMatch()
        }
        setStatus(closedCount == 1 ? "Closed 1 other tab." : "Closed \(closedCount) other tabs.")
        saveSession()
    }

    public func closeDocumentsToRight(of id: EditorDocument.ID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else {
            return
        }

        let closedCount = documents.count - index - 1
        guard closedCount > 0 else {
            setStatus("No tabs to the right.")
            return
        }

        let changesSelection = selectedDocumentID != id
        recordClosedFilesIfNeeded(Array(documents.suffix(from: index + 1)))
        documents.removeSubrange((index + 1)..<documents.count)
        reconcileSecurityScopedAccess()
        selectedDocumentID = id
        if changesSelection {
            scheduleSearchEvaluation(resetCurrentIndex: true)
        } else {
            refreshCurrentMatch()
        }
        setStatus(closedCount == 1 ? "Closed 1 tab to the right." : "Closed \(closedCount) tabs to the right.")
        saveSession()
    }

    public func closeAllDocuments() {
        let closedCount = documents.count
        recordClosedFilesIfNeeded(documents)
        let document = EditorDocument.scratch(index: 1)
        documents = [document]
        reconcileSecurityScopedAccess()
        selectedDocumentID = document.id
        currentMatchIndex = nil
        scheduleSearchEvaluation(resetCurrentIndex: true)
        setStatus(closedCount == 1 ? "Closed 1 tab." : "Closed \(closedCount) tabs.")
        saveSession()
    }

    public func reopenLastClosedFile() {
        guard canCreateScratchDocument else {
            setStatus("Maximum \(Self.maxDocumentCount) tabs reached.", tone: .warning)
            return
        }

        while let fileURL = recentlyClosedFileURLs.first {
            recentlyClosedFileURLs.removeFirst()

            guard recentFileExists(fileURL) else {
                continue
            }

            openDocument(from: fileURL)
            return
        }

        setStatus("No recently closed files to reopen.", tone: .warning)
    }

    public func setSelectedLanguage(_ language: EditorLanguage) {
        guard let index = selectedDocumentIndex else {
            return
        }

        var document = documents[index]
        document.language = language
        document.updatedAt = Date()
        documents[index] = document
        setStatus("Language: \(language.displayName).")
        saveSession()
    }

    public func textBinding(for id: EditorDocument.ID) -> Binding<String> {
        Binding(
            get: { [weak self] in
                self?.documents.first { $0.id == id }?.text ?? ""
            },
            set: { [weak self] newText in
                self?.updateDocumentText(id, text: newText)
            }
        )
    }

    private func updateDocumentText(_ id: EditorDocument.ID, text: String) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else {
            return
        }

        // Text typed into a placeholder would be replaced by the file content when it arrives,
        // or saved over a file that was never shown.
        guard documents[index].textUnavailableReason == nil else {
            return
        }

        guard documents[index].text != text else {
            return
        }

        var document = documents[index]
        document.text = text
        document.isDirty = true
        document.updatedAt = Date()
        documents[index] = document
        refreshCurrentMatch()
        scheduleSessionSave()
    }

    /// Opens a file asynchronously. A placeholder tab appears immediately while the
    /// file is read on a background thread, then the text is delivered on the main thread.
    /// Image files (png/jpg/jpeg/webp/bmp/svg) skip text loading and are shown in ImageViewerView.
    public func openDocument(from requestedURL: URL) {
        let fileURL = resolvedRecentFileURL(for: requestedURL) ?? requestedURL
        if let existing = documents.first(where: { $0.fileURL == fileURL }) {
            selectedDocumentID = existing.id
            currentMatchIndex = nil
            scheduleSearchEvaluation(resetCurrentIndex: true)
            if existing.loadState == .failed, !existing.requiresFileAuthorization {
                retryLoadingDocument(existing.id)
            } else {
                setStatus("Switched to \(existing.title).")
            }
            return
        }

        guard canCreateScratchDocument else {
            setStatus("Maximum \(Self.maxDocumentCount) tabs reached.", tone: .warning)
            return
        }

        retainSecurityScopedAccess(for: fileURL)

        let isImageFile = EditorDocument.imageExtensions.contains(fileURL.pathExtension.lowercased())
        let isReadOnly = !FileManager.default.isWritableFile(atPath: fileURL.path)
        let fileSize = EditorFileIO.byteCount(of: fileURL) ?? 0

        var isLargeFile = false
        if isImageFile {
            let limit = LargeFilePolicy.maximumImageByteLimit(for: fileURL)
            guard fileSize <= limit else {
                setStatus(
                    "\(fileURL.lastPathComponent) exceeds the \(limit / 1_048_576) MB image safety limit.",
                    tone: .warning
                )
                reconcileSecurityScopedAccess()
                return
            }
        } else {
            let category = LargeFilePolicy.classify(byteCount: fileSize)

            if category == .tooLarge {
                setStatus(
                    "\(fileURL.lastPathComponent) exceeds \(LargeFilePolicy.maximumByteLimit / 1_048_576) MB. " +
                    "Ohbee Editor is not designed for files this large.",
                    tone: .warning
                )
                reconcileSecurityScopedAccess()
                return
            }

            isLargeFile = category != .normal
        }

        let now = Date()
        let placeholder = EditorDocument(
            id: UUID(),
            title: fileURL.lastPathComponent,
            text: "",
            fileURL: fileURL,
            isScratch: false,
            isDirty: false,
            createdAt: now,
            updatedAt: now,
            securityScopedBookmark: makeSecurityScopedBookmark(for: fileURL),
            isLargeFile: isLargeFile,
            isReadOnly: isReadOnly
        )

        documents.append(placeholder)
        selectedDocumentID = placeholder.id
        currentMatchIndex = nil
        scheduleSearchEvaluation(resetCurrentIndex: true)

        if isImageFile {
            setStatus("Opened \(fileURL.lastPathComponent).")
            addRecentFile(fileURL)
            saveSession()
            return
        }

        if isLargeFile {
            setStatus(
                "Opening large file: \(fileURL.lastPathComponent). " +
                "Syntax highlighting and line numbers will be disabled.",
                tone: .warning
            )
        } else {
            setStatus("Opening \(fileURL.lastPathComponent)...")
        }

        loadText(for: placeholder.id, from: fileURL) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                if isLargeFile {
                    self.setStatus(
                        "Opened \(fileURL.lastPathComponent). " +
                        "Large-file mode: syntax highlighting and line numbers are disabled.",
                        tone: .warning
                    )
                } else {
                    let encoding = self.documents.first { $0.id == placeholder.id }?.fileEncoding ?? .utf8
                    self.setStatus(encoding == .utf8
                        ? "Opened \(fileURL.lastPathComponent)."
                        : "Opened \(fileURL.lastPathComponent) as \(encoding.displayName).")
                }
                self.saveSession()
                self.addRecentFile(fileURL)
            case let .failure(error):
                self.removeUnopenedDocument(placeholder.id)
                // If the file no longer exists, clean it from recents
                if !FileManager.default.fileExists(atPath: fileURL.path) {
                    self.removeRecentFile(fileURL)
                }
                self.setStatus("Could not open file: \(error.localizedDescription)", tone: .warning)
            }
        }
    }

    /// Reads a tab's backing file on a background queue and delivers the text on the main thread.
    /// The tab stays `.loading`, which blocks editing and saving, until the result arrives.
    /// A result that no longer matches the tab (closed, or relinked to another file) is dropped.
    /// Every attempt looks at the file again, because it may have been restored, replaced, or have
    /// grown since the tab was last read.
    private func loadText(
        for id: EditorDocument.ID,
        from fileURL: URL,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        beginFileOperation(at: fileURL)
        let sizeCategory = LargeFilePolicy.classify(byteCount: EditorFileIO.byteCount(of: fileURL) ?? 0)
        documents[index].loadState = .loading
        documents[index].isLargeFile = sizeCategory != .normal
        documents[index].isReadOnly = FileManager.default.fileExists(atPath: fileURL.path)
            && !FileManager.default.isWritableFile(atPath: fileURL.path)

        let fileIO = fileIO
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { () throws -> TextFileContent in
                guard sizeCategory != .tooLarge else {
                    throw EditorFileError.tooLarge(maximumByteCount: LargeFilePolicy.maximumByteLimit)
                }
                return try fileIO.readContent(from: fileURL)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.endFileOperation(at: fileURL) }
                guard let index = self.documents.firstIndex(where: { $0.id == id }),
                      self.documents[index].loadState == .loading,
                      self.documents[index].fileURL == fileURL else { return }

                switch result {
                case let .success(content):
                    var document = self.documents[index]
                    document.text = content.text
                    document.fileEncoding = content.encoding
                    document.fileVersion = content.version
                    document.loadState = .loaded
                    document.isMissingFile = false
                    document.updatedAt = Date()
                    self.documents[index] = document
                    if self.selectedDocumentID == id {
                        self.scheduleSearchEvaluation(resetCurrentIndex: true)
                    }
                    completion(.success(()))
                case let .failure(error):
                    self.documents[index].loadState = .failed
                    self.documents[index].isMissingFile = !self.documents[index].requiresFileAuthorization
                        && !FileManager.default.fileExists(atPath: fileURL.path)
                    completion(.failure(error))
                }
            }
        }
    }

    /// Tries again to read a tab whose file could not be read.
    public func retryLoadingDocument(_ id: EditorDocument.ID) {
        guard let document = documents.first(where: { $0.id == id }),
              document.loadState == .failed else { return }

        // Reading the file instead would silently drop the unsaved edits.
        if document.sessionTextFileName != nil {
            retryRestoringUnsavedText(of: document)
            return
        }

        guard let fileURL = document.fileURL else { return }

        setStatus("Opening \(document.title)...")
        loadText(for: id, from: fileURL) { [weak self] result in
            switch result {
            case .success:
                self?.setStatus("Opened \(fileURL.lastPathComponent).")
            case let .failure(error):
                self?.setStatus("Could not read file: \(error.localizedDescription)", tone: .warning)
            }
        }
    }

    private func retryRestoringUnsavedText(of document: EditorDocument) {
        guard let index = documents.firstIndex(where: { $0.id == document.id }),
              let text = sessionStore.recoverText(of: document) else {
            setStatus("The unsaved text of \(document.title) could not be read.", tone: .warning)
            return
        }

        documents[index].text = text
        documents[index].loadState = .loaded
        documents[index].sessionTextFileName = nil
        documents[index].isLargeFile = LargeFilePolicy.classify(byteCount: text.utf8.count) != .normal
        if selectedDocumentID == document.id {
            scheduleSearchEvaluation(resetCurrentIndex: true)
        }
        setStatus("Restored the unsaved text of \(document.title).")
        saveSession()
    }

    /// Drops the placeholder of a file that could not be opened. The window always keeps a tab.
    private func removeUnopenedDocument(_ id: EditorDocument.ID) {
        documents.removeAll { $0.id == id }
        if documents.isEmpty {
            documents = [EditorDocument.scratch(index: 1)]
        }
        reconcileSecurityScopedAccess()
        if selectedDocument == nil {
            selectedDocumentID = documents.last?.id
            scheduleSearchEvaluation(resetCurrentIndex: true)
        }
    }

    public func reauthorizeDocument(_ id: EditorDocument.ID, with selectedURL: URL) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        let expectedFileName = documents[index].fileURL?.lastPathComponent ?? documents[index].title
        guard selectedURL.lastPathComponent == expectedFileName else {
            setStatus(
                "Select \(expectedFileName) to restore access. Use Save As to write this buffer to a different file.",
                tone: .warning
            )
            return
        }
        retainSecurityScopedAccess(for: selectedURL)
        guard FileManager.default.fileExists(atPath: selectedURL.path) else {
            reconcileSecurityScopedAccess()
            setStatus("Could not access the selected file.", tone: .warning)
            return
        }

        documents[index].fileURL = selectedURL
        documents[index].title = selectedURL.lastPathComponent
        documents[index].securityScopedBookmark = makeSecurityScopedBookmark(for: selectedURL)
        documents[index].requiresFileAuthorization = false
        documents[index].isMissingFile = false
        addRecentFile(selectedURL)
        saveSession()
        if documents[index].sessionTextFileName != nil {
            retryLoadingDocument(id)
        } else if documents[index].isDirty {
            setStatus("Access restored for \(selectedURL.lastPathComponent); unsaved edits were preserved.")
        } else {
            reloadDocumentTextIfNeeded(id: id)
        }
    }

    public func clearRecentFiles() {
        recentFiles = []
        recentFileBookmarks = [:]
        UserDefaults.standard.removeObject(forKey: Self.recentFilesKey)
        UserDefaults.standard.removeObject(forKey: Self.recentFileRecordsKey)
    }

    public func removeMissingRecentFiles() {
        let originalCount = recentFiles.count
        let existing = recentFiles.filter(recentFileExists)
        recentFiles = existing
        persistRecentFiles()

        let removedCount = originalCount - existing.count
        if removedCount == 0 {
            setStatus("No missing recent files.")
        } else {
            setStatus(removedCount == 1
                ? "Removed 1 missing recent file."
                : "Removed \(removedCount) missing recent files.")
        }
    }

    public func recentFileExists(_ url: URL) -> Bool {
        let resolved = resolvedRecentFileURL(for: url, migratePath: false) ?? url
        let wasActive = activeSecurityScopedURLs.contains(resolved.standardizedFileURL)
        if !wasActive { retainSecurityScopedAccess(for: resolved) }
        let exists = FileManager.default.fileExists(atPath: resolved.path)
        if !wasActive { stopSecurityScopedAccess(for: resolved) }
        return exists
    }

    private func removeRecentFile(_ url: URL) {
        let key = Self.urlKey(url)
        let updated = recentFiles.filter { Self.urlKey($0) != key }
        recentFiles = updated
        recentFileBookmarks.removeValue(forKey: key)
        persistRecentFiles()
    }

    private func addRecentFile(_ url: URL) {
        let key = Self.urlKey(url)
        var updated = recentFiles.filter { Self.urlKey($0) != key }
        updated.insert(url, at: 0)
        if updated.count > Self.maxRecentFiles {
            updated = Array(updated.prefix(Self.maxRecentFiles))
        }
        recentFiles = updated
        if let bookmark = makeSecurityScopedBookmark(for: url) {
            recentFileBookmarks[key] = bookmark
        }
        persistRecentFiles()
    }

    /// True when another program changed the selected tab's file after its text was read, so that
    /// saving would discard that change.
    public var selectedDocumentChangedOnDisk: Bool {
        selectedDocument.map(isChangedOnDisk) ?? false
    }

    /// A deleted file does not count: saving creates it again and discards nothing.
    private func isChangedOnDisk(_ document: EditorDocument) -> Bool {
        guard let fileURL = document.fileURL,
              let knownVersion = document.fileVersion,
              let currentVersion = EditorFileIO.version(of: fileURL) else {
            return false
        }

        return currentVersion != knownVersion
    }

    /// Saves to the tab's own file. Refuses when another program changed the file, unless the user
    /// chose to overwrite that change.
    public func saveSelectedDocument(overwritingChangesOnDisk: Bool = false) -> Bool {
        commitPendingInput?()
        guard let document = selectedDocument else {
            return false
        }

        guard let fileURL = document.fileURL else {
            return false
        }

        if !overwritingChangesOnDisk, isChangedOnDisk(document) {
            setStatus("Not saved: \(document.title) was changed by another app.", tone: .warning)
            return false
        }

        return saveSelectedDocument(to: fileURL)
    }

    public func saveSelectedDocument(to fileURL: URL) -> Bool {
        commitPendingInput?()
        guard let index = selectedDocumentIndex else {
            return false
        }

        // An image tab, or a file that is still loading or could not be read, has only an empty
        // placeholder buffer. Writing it would leave a 0-byte file at the original or new path.
        if let reason = documents[index].textUnavailableReason {
            setStatus("Cannot save \(documents[index].title): \(reason)", tone: .warning)
            return false
        }

        // Block overwriting the original read-only file; Save As to a new path is always allowed.
        if documents[index].isReadOnly, fileURL == documents[index].fileURL {
            setStatus("Cannot save: \(documents[index].title) is read-only.", tone: .warning)
            return false
        }

        // Same rule as Save All: a tab whose sandbox grant is gone is not written back to its
        // original path. Save As to a path the user just picked in a panel is still allowed,
        // because that selection is itself the grant.
        if documents[index].requiresFileAuthorization, fileURL == documents[index].fileURL {
            setStatus(
                "Cannot save \(documents[index].title): restore file access first, or use Save As.",
                tone: .warning
            )
            return false
        }

        retainSecurityScopedAccess(for: fileURL)
        do {
            let writtenEncoding = try fileIO.save(documents[index], to: fileURL)

            var document = documents[index]
            let replacedEncoding = document.fileEncoding.flatMap { $0 == writtenEncoding ? nil : $0 }
            document.fileEncoding = writtenEncoding
            document.fileVersion = EditorFileIO.version(of: fileURL)
            document.fileURL = fileURL
            document.securityScopedBookmark = makeSecurityScopedBookmark(for: fileURL)
            document.title = fileURL.lastPathComponent
            document.isScratch = false
            document.isDirty = false
            document.isReadOnly = false
            // The write succeeded against this URL, so access is resolved for it. Leaving the
            // flag set would make Save All skip the tab forever.
            document.requiresFileAuthorization = false
            document.isMissingFile = false
            document.updatedAt = Date()
            documents[index] = document
            reconcileSecurityScopedAccess()
            addRecentFile(fileURL)
            if let replacedEncoding {
                setStatus(
                    "Saved \(document.title) as UTF-8, because "
                        + "\(replacedEncoding.displayName) cannot store some of its characters.",
                    tone: .warning
                )
            } else {
                setStatus("Saved \(document.title).")
            }
            saveSession()
            return true
        } catch {
            reconcileSecurityScopedAccess()
            setStatus("Could not save file: \(error.localizedDescription)", tone: .warning)
            return false
        }
    }

    @discardableResult
    public func saveAllDocuments() -> SaveAllResult {
        commitPendingInput?()
        var savedCount = 0
        var skippedScratchCount = 0
        var skippedCleanCount = 0
        var skippedReadOnlyCount = 0
        var skippedUnauthorizedCount = 0
        var failedCount = 0
        var convertedToUTF8Count = 0
        var skippedChangedCount = 0

        for index in documents.indices {
            guard documents[index].isDirty else {
                skippedCleanCount += 1
                continue
            }

            guard let fileURL = documents[index].fileURL else {
                skippedScratchCount += 1
                continue
            }

            guard !documents[index].isReadOnly, documents[index].textUnavailableReason == nil else {
                skippedReadOnlyCount += 1
                continue
            }

            // A tab that lost its sandbox grant must not be written blindly; the user
            // reauthorizes it explicitly, and the dirty buffer stays intact meanwhile.
            guard !documents[index].requiresFileAuthorization else {
                skippedUnauthorizedCount += 1
                continue
            }

            // Save All runs outside the open/save panel flow, so it needs the same scoped
            // access lease that saving the selected document takes.
            retainSecurityScopedAccess(for: fileURL)
            guard !isChangedOnDisk(documents[index]) else {
                skippedChangedCount += 1
                continue
            }

            do {
                let writtenEncoding = try fileIO.save(documents[index], to: fileURL)
                if let encoding = documents[index].fileEncoding, encoding != writtenEncoding {
                    convertedToUTF8Count += 1
                }
                documents[index].fileEncoding = writtenEncoding
                documents[index].fileVersion = EditorFileIO.version(of: fileURL)
                documents[index].isDirty = false
                documents[index].updatedAt = Date()
                savedCount += 1
            } catch {
                Self.logger.error(
                    "Save All could not write \(fileURL.lastPathComponent, privacy: .private): \(error.localizedDescription, privacy: .private)"
                )
                failedCount += 1
            }
        }

        if savedCount > 0 {
            saveSession()
        }

        let result = SaveAllResult(
            savedCount: savedCount,
            skippedScratchCount: skippedScratchCount,
            skippedCleanCount: skippedCleanCount,
            skippedReadOnlyCount: skippedReadOnlyCount,
            skippedUnauthorizedCount: skippedUnauthorizedCount,
            failedCount: failedCount,
            convertedToUTF8Count: convertedToUTF8Count,
            skippedChangedCount: skippedChangedCount
        )
        let hasWarning = result.failedCount > 0
            || result.skippedUnauthorizedCount > 0
            || result.convertedToUTF8Count > 0
            || result.skippedChangedCount > 0
        setStatus(saveAllStatus(for: result), tone: hasWarning ? .warning : .neutral)
        return result
    }

    public func applyTransform(
        named name: String,
        transform: (String) -> TextTransformResult
    ) {
        guard let index = selectedDocumentIndex else {
            return
        }

        if let reason = documents[index].textUnavailableReason {
            setStatus("\(name): \(reason)", tone: .warning)
            return
        }
        guard !documents[index].isReadOnly else {
            setStatus("\(name): this file is read-only. Use Save As to edit a copy.", tone: .warning)
            return
        }

        // Fallback path used when no NSTextView is registered (no focused editor surface, or a
        // document that is not on screen). Selection-aware transforms and native undo live in
        // EditorTextOperationCenter, which is the path every menu and button uses.
        let originalText = documents[index].text

        switch transform(originalText) {
        case let .success(text, summary):
            guard text != originalText else {
                setStatus("\(name): no changes.")
                return
            }

            var document = documents[index]
            document.text = text
            document.isDirty = true
            document.updatedAt = Date()
            documents[index] = document
            refreshCurrentMatch()
            setStatus(summary)
            scheduleSessionSave()
        case let .failure(message):
            setStatus("\(name): \(message)", tone: .warning)
        }
    }

    public func inspectSelectedText(named name: String, inspector: (String) -> (message: String, tone: StatusMessageTone)) {
        guard let selectedDocument else {
            return
        }

        if let reason = selectedDocument.textUnavailableReason {
            setStatus("\(name): \(reason)", tone: .warning)
            return
        }

        let result = inspector(selectedDocument.text)
        setStatus("\(name): \(result.message)", tone: result.tone)
    }

    public func reportOperationStatus(
        _ message: String,
        tone: StatusMessageTone = .neutral,
        copyText: String? = nil
    ) {
        setStatus(message, tone: tone)
        statusCopyText = copyText
    }

    public func beginFileAccessOperation(at url: URL) {
        beginFileOperation(at: url)
    }

    public func endFileAccessOperation(at url: URL) {
        endFileOperation(at: url)
    }

    public var currentSearchMatchRange: NSRange? {
        guard let currentMatchIndex, cachedSearchRanges.indices.contains(currentMatchIndex) else { return nil }
        return cachedSearchRanges[currentMatchIndex]
    }

    /// Cached ranges from the latest generation-checked evaluation. The editor consumes
    /// these for highlighting so regex matching is never repeated during SwiftUI updates.
    public var searchMatchRanges: [NSRange] {
        cachedSearchRanges
    }

    public func updateSearchQuery(_ query: String) {
        searchOptions.query = query
        scheduleSearchEvaluation(resetCurrentIndex: true, selectOnCompletion: true)
    }

    public func updateReplacement(_ replacement: String) {
        searchOptions.replacement = replacement
    }

    public func setRegexSearchEnabled(_ enabled: Bool) {
        searchOptions.usesRegex = enabled
        scheduleSearchEvaluation(resetCurrentIndex: true, selectOnCompletion: true)
    }

    public func setCaseSensitiveSearchEnabled(_ enabled: Bool) {
        searchOptions.isCaseSensitive = enabled
        scheduleSearchEvaluation(resetCurrentIndex: true, selectOnCompletion: true)
    }

    public func setWholeWordSearchEnabled(_ enabled: Bool) {
        searchOptions.isWholeWord = enabled
        scheduleSearchEvaluation(resetCurrentIndex: true, selectOnCompletion: true)
    }

    /// Selects the match after or before `selection`, going around at the ends.
    public func selectMatch(forward: Bool, from selection: NSRange) {
        guard !cachedSearchRanges.isEmpty else { currentMatchIndex = nil; return }
        let count = cachedSearchRanges.count
        if let currentMatchIndex, cachedSearchRanges[currentMatchIndex] == selection {
            self.currentMatchIndex = (currentMatchIndex + (forward ? 1 : count - 1)) % count
        } else if forward {
            let end = NSMaxRange(selection)
            currentMatchIndex = firstMatchIndex { $0.location >= end } % count
        } else {
            currentMatchIndex = (firstMatchIndex { NSMaxRange($0) > selection.location } + count - 1) % count
        }
        updateCachedSearchSummaryIndex()
    }

    /// The matches are in text order, so a condition that stays true once it holds can be found by
    /// halving. Returns the number of matches when it never holds.
    private func firstMatchIndex(where condition: (NSRange) -> Bool) -> Int {
        var low = 0
        var high = cachedSearchRanges.count
        while low < high {
            let middle = (low + high) / 2
            if condition(cachedSearchRanges[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    public func replaceCurrentMatch() {
        guard !(selectedDocument?.isLargeFile == true) else {
            setStatus("Replace is not available for large files.", tone: .warning)
            return
        }
        guard let index = selectedDocumentIndex else {
            return
        }
        guard canReplaceText(in: documents[index]) else { return }
        guard currentSearchMatchRange != nil else {
            setStatus("Search results are updating.", tone: .warning)
            return
        }

        switch SearchReplaceEngine.replaceCurrent(
            in: documents[index].text,
            options: searchOptions,
            currentMatchIndex: currentMatchIndex
        ) {
        case let .success(text, replacementCount):
            applySearchReplacement(text: text, replacementCount: replacementCount)
        case let .failure(message):
            setStatus(message, tone: .warning)
        }
    }

    public func replaceAllMatches() {
        guard !(selectedDocument?.isLargeFile == true) else {
            setStatus("Replace is not available for large files.", tone: .warning)
            return
        }
        guard let index = selectedDocumentIndex else {
            return
        }

        guard canReplaceText(in: documents[index]) else { return }

        switch SearchReplaceEngine.replaceAll(
            in: documents[index].text,
            options: searchOptions
        ) {
        case let .success(text, replacementCount):
            applySearchReplacement(text: text, replacementCount: replacementCount)
        case let .failure(message):
            setStatus(message, tone: .warning)
        }
    }

    private func canReplaceText(in document: EditorDocument) -> Bool {
        if let reason = document.textUnavailableReason {
            setStatus("Replace: \(reason)", tone: .warning)
            return false
        }
        if document.isReadOnly {
            setStatus("Replace: this file is read-only. Use Save As to edit a copy.", tone: .warning)
            return false
        }
        return true
    }

    private var selectedDocumentIndex: Int? {
        guard let selectedDocumentID else {
            return documents.indices.first
        }

        return documents.firstIndex { $0.id == selectedDocumentID }
    }

    private func displayTitleForWindow(_ document: EditorDocument) -> String {
        guard let fileURL = document.fileURL else {
            return document.title
        }

        let matchingNameCount = documents.filter { otherDocument in
            otherDocument.fileURL?.lastPathComponent == fileURL.lastPathComponent
        }.count

        guard matchingNameCount > 1 else {
            return fileURL.lastPathComponent
        }

        return compactPath(for: fileURL)
    }

    private func recordClosedFilesIfNeeded(_ documents: [EditorDocument]) {
        for document in documents.reversed() {
            recordClosedFileIfNeeded(document)
        }
    }

    private func recordClosedFileIfNeeded(_ document: EditorDocument) {
        guard let fileURL = document.fileURL else {
            return
        }

        var updated = recentlyClosedFileURLs.filter { $0 != fileURL }
        updated.insert(fileURL, at: 0)
        if updated.count > Self.maxRecentlyClosedFiles {
            updated = Array(updated.prefix(Self.maxRecentlyClosedFiles))
        }
        recentlyClosedFileURLs = updated
    }

    private func saveAllStatus(for result: SaveAllResult) -> String {
        if result.savedCount == 0 && result.failedCount == 0 {
            if result.skippedChangedCount > 0 {
                return "No files saved. Some were changed by another app; save them one by one."
            }
            if result.skippedUnauthorizedCount > 0 {
                return "No files saved. Some tabs need file access restored first."
            }
            if result.skippedScratchCount > 0 {
                return "No file-backed changes to save. Unsaved notes need Save As."
            }
            if result.skippedReadOnlyCount > 0 {
                return "No writable file-backed changes to save."
            }
            return "No file-backed changes to save."
        }

        var parts: [String] = []
        if result.savedCount > 0 {
            parts.append(result.savedCount == 1 ? "Saved 1 file" : "Saved \(result.savedCount) files")
        }
        if result.skippedScratchCount > 0 {
            parts.append(result.skippedScratchCount == 1 ? "skipped 1 unsaved note" : "skipped \(result.skippedScratchCount) unsaved notes")
        }
        if result.skippedReadOnlyCount > 0 {
            parts.append(result.skippedReadOnlyCount == 1 ? "skipped 1 read-only file" : "skipped \(result.skippedReadOnlyCount) read-only files")
        }
        if result.skippedUnauthorizedCount > 0 {
            parts.append(result.skippedUnauthorizedCount == 1
                ? "skipped 1 file needing access"
                : "skipped \(result.skippedUnauthorizedCount) files needing access")
        }
        if result.failedCount > 0 {
            parts.append(result.failedCount == 1 ? "failed 1 file" : "failed \(result.failedCount) files")
        }

        if result.skippedChangedCount > 0 {
            parts.append(result.skippedChangedCount == 1
                ? "skipped 1 file changed by another app"
                : "skipped \(result.skippedChangedCount) files changed by another app")
        }
        if result.convertedToUTF8Count > 0 {
            parts.append("\(result.convertedToUTF8Count) now UTF-8 because the original encoding cannot store the text")
        }

        return parts.joined(separator: ", ") + "."
    }

    private func compactPath(for fileURL: URL) -> String {
        let path = fileURL.standardizedFileURL.path
        guard path.count > 72 else {
            return path
        }

        let components = fileURL.standardizedFileURL.pathComponents
        guard components.count >= 4 else {
            return path
        }

        let start = NSString.path(withComponents: Array(components.prefix(3)))
        let parent = components.dropLast().last ?? ""
        let fileName = components.last ?? fileURL.lastPathComponent

        return "\(start)/.../\(parent)/\(fileName)"
    }

    private func refreshCurrentMatch() {
        scheduleSearchEvaluation(resetCurrentIndex: false)
    }

    /// Selects a match once the results are up to date: the first one at or after `location`, or
    /// the current one.
    public func requestSearchSelectionAfterEvaluation(from location: Int? = nil) {
        scheduleSearchEvaluation(resetCurrentIndex: false, selectOnCompletion: true, selectionStart: location)
    }

    private func scheduleSearchEvaluation(
        resetCurrentIndex: Bool,
        selectOnCompletion: Bool? = nil,
        selectionStart: Int? = nil
    ) {
        pendingSearchEvaluation?.cancel()
        pendingSearchCancellation?.cancel()
        searchEvaluationGeneration += 1
        let generation = searchEvaluationGeneration
        let previousIndex = currentMatchIndex
        // Results are valid only for the exact document text and search criteria that
        // produced them. Invalidate synchronously before the debounced evaluation starts.
        cachedSearchRanges = []
        currentMatchIndex = nil
        isSearchUpdating = false
        searchSummary = SearchSummary(matchCount: 0, currentMatchIndex: nil)
        guard let document = selectedDocument, !searchOptions.query.isEmpty else {
            return
        }

        guard !document.isLargeFile else {
            searchSummary.errorMessage = "Search is off for files over \(LargeFilePolicy.normalByteLimit / 1_048_576) MB"
            return
        }

        isSearchUpdating = true
        let documentID = document.id
        let text = document.text
        let options = searchOptions
        let requestedIndex = resetCurrentIndex ? nil : previousIndex
        let shouldSelectOnCompletion = selectOnCompletion ?? resetCurrentIndex
        let cancellation = SearchEvaluationCancellation()
        let workItem = DispatchWorkItem { [weak self] in
            guard !cancellation.isCancelled else { return }
            let evaluation = SearchReplaceEngine.evaluate(
                in: text,
                options: options,
                currentMatchIndex: requestedIndex,
                isCancelled: { cancellation.isCancelled }
            )
            DispatchQueue.main.async {
                guard let self,
                      generation == self.searchEvaluationGeneration,
                      self.selectedDocumentID == documentID,
                      Self.hasSameSearchCriteria(self.searchOptions, options) else { return }
                self.isSearchUpdating = false
                self.cachedSearchRanges = evaluation.ranges
                self.currentMatchIndex = evaluation.summary.currentMatchIndex
                self.searchSummary = evaluation.summary
                if let selectionStart {
                    self.selectMatch(forward: true, from: NSRange(location: selectionStart, length: 0))
                }
                if shouldSelectOnCompletion, evaluation.summary.currentMatchIndex != nil {
                    self.searchSelectionRequest &+= 1
                }
            }
        }
        pendingSearchCancellation = cancellation
        pendingSearchEvaluation = workItem
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.08, execute: workItem)
    }

    private func updateCachedSearchSummaryIndex() {
        searchSummary = SearchSummary(
            matchCount: cachedSearchRanges.count,
            currentMatchIndex: currentMatchIndex,
            hasInvalidRegex: searchSummary.hasInvalidRegex,
            errorMessage: searchSummary.errorMessage
        )
    }

    private static func hasSameSearchCriteria(_ lhs: SearchOptions, _ rhs: SearchOptions) -> Bool {
        lhs.query == rhs.query
            && lhs.usesRegex == rhs.usesRegex
            && lhs.isCaseSensitive == rhs.isCaseSensitive
            && lhs.isWholeWord == rhs.isWholeWord
    }

    private func applySearchReplacement(text: String, replacementCount: Int) {
        guard let index = selectedDocumentIndex else {
            return
        }

        guard replacementCount > 0, documents[index].text != text else {
            setStatus("No matches replaced.")
            return
        }

        var document = documents[index]
        document.text = text
        document.isDirty = true
        document.updatedAt = Date()
        documents[index] = document
        requestSearchSelectionAfterEvaluation()
        setStatus(replacementCount == 1
            ? "Replaced 1 match."
            : "Replaced \(replacementCount) matches.")
        scheduleSessionSave()
    }

    public func flushPendingSessionSave() {
        commitPendingInput?()
        let hadPendingSave = pendingSessionSave != nil
        pendingSessionSave?.cancel()
        pendingSessionSave = nil

        if hadPendingSave {
            persistSession(makeSessionSnapshot(), waitUntilFinished: true)
        } else {
            // Drain an already-enqueued save before the app becomes inactive or the store dies.
            let drain = DispatchGroup()
            drain.enter()
            sessionPersistenceQueue.async {
                drain.leave()
            }
            drain.wait()
        }
    }

    private func setStatus(_ message: String, tone: StatusMessageTone = .neutral) {
        statusMessage = message
        statusMessageTone = tone
        statusCopyText = nil
    }

    private func saveSession() {
        pendingSessionSave?.cancel()
        pendingSessionSave = nil

        persistSession(makeSessionSnapshot(), waitUntilFinished: false)
    }

    private func makeSessionSnapshot() -> EditorSession {
        let docsToSave = documents.map { sessionDocumentRecord(from: $0) }
        return EditorSession(
            selectedDocumentID: selectedDocumentID,
            documents: docsToSave
        )
    }

    private func persistSession(_ session: EditorSession, waitUntilFinished: Bool) {
        let sessionStore = sessionStore
        let operation = { [weak self] in
            do {
                try sessionStore.saveSession(session)
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.setStatus("Could not save session: \(error.localizedDescription)", tone: .warning)
                }
            }
        }

        if waitUntilFinished {
            let completion = DispatchGroup()
            completion.enter()
            sessionPersistenceQueue.async {
                operation()
                completion.leave()
            }
            completion.wait()
        } else {
            sessionPersistenceQueue.async(execute: operation)
        }
    }

    private func scheduleSessionSave() {
        pendingSessionSave?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            self?.pendingSessionSave = nil
            self?.saveSession()
        }
        pendingSessionSave = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + sessionSaveDebounceInterval, execute: workItem)
    }

    /// Returns a copy of the document with text stripped where it is safe to omit from the session.
    /// Clean file-backed documents store no text; the file on disk is the source of truth.
    /// Scratch and dirty file-backed documents preserve their text. LocalSessionStore keeps
    /// large buffers in local sidecar files so the session JSON stays lightweight.
    private func sessionDocumentRecord(from document: EditorDocument) -> EditorDocument {
        var record = document
        record.text = LargeFilePolicy.sessionText(for: document)
        // Set only while a tab's saved text could not be read; it is the way back to that text.
        record.sessionTextFileName = document.loadState == .loaded ? nil : document.sessionTextFileName
        return record
    }

    /// Persistent file access depends on app-scoped bookmarks, which require the
    /// `com.apple.security.files.bookmarks.app-scope` entitlement in a sandboxed build.
    /// Swallowing this failure silently degrades the app to per-launch reauthorization,
    /// so it is logged and surfaced once instead.
    private func makeSecurityScopedBookmark(for url: URL) -> Data? {
        do {
            return try url.bookmarkData(options: .withSecurityScope)
        } catch {
            reportBookmarkFailureOnce(error, for: url)
            return nil
        }
    }

    private func reportBookmarkFailureOnce(_ error: Error, for url: URL) {
        Self.logger.error(
            "Could not create a security-scoped bookmark for \(url.lastPathComponent, privacy: .private): \(error.localizedDescription, privacy: .private)"
        )
        guard !didReportBookmarkFailure else { return }
        didReportBookmarkFailure = true
        setStatus(
            "File access will not persist after quitting: \(error.localizedDescription)",
            tone: .warning
        )
    }

    private func retainSecurityScopedAccess(for url: URL) {
        let standardized = url.standardizedFileURL
        guard !activeSecurityScopedURLs.contains(standardized) else { return }
        if standardized.startAccessingSecurityScopedResource() {
            activeSecurityScopedURLs.insert(standardized)
        }
    }

    private func stopSecurityScopedAccess(for url: URL) {
        let standardized = url.standardizedFileURL
        guard activeSecurityScopedURLs.remove(standardized) != nil else { return }
        standardized.stopAccessingSecurityScopedResource()
    }

    private func reconcileSecurityScopedAccess() {
        let documentURLs = Set(documents.compactMap { $0.fileURL?.standardizedFileURL })
        let operationURLs = Set(inFlightFileAccessCounts.compactMap { $0.value > 0 ? $0.key : nil })
        let required = documentURLs.union(operationURLs)
        for url in Array(activeSecurityScopedURLs) where !required.contains(url) {
            stopSecurityScopedAccess(for: url)
        }
    }

    private func restoreSecurityScopedAccess() {
        for index in documents.indices {
            guard documents[index].fileURL != nil else { continue }
            guard let bookmark = documents[index].securityScopedBookmark else {
                if Self.isRunningInAppSandbox {
                    documents[index].requiresFileAuthorization = true
                }
                continue
            }
            var isStale = false
            guard let resolvedURL = try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else {
                documents[index].requiresFileAuthorization = Self.isRunningInAppSandbox
                continue
            }
            documents[index].fileURL = resolvedURL
            retainSecurityScopedAccess(for: resolvedURL)
            documents[index].requiresFileAuthorization = false
            if isStale {
                documents[index].securityScopedBookmark = makeSecurityScopedBookmark(for: resolvedURL)
            }
        }
    }

    private func beginFileOperation(at url: URL) {
        let standardized = url.standardizedFileURL
        retainSecurityScopedAccess(for: standardized)
        inFlightFileAccessCounts[standardized, default: 0] += 1
    }

    private func endFileOperation(at url: URL) {
        let standardized = url.standardizedFileURL
        let remaining = max((inFlightFileAccessCounts[standardized] ?? 1) - 1, 0)
        if remaining == 0 {
            inFlightFileAccessCounts.removeValue(forKey: standardized)
        } else {
            inFlightFileAccessCounts[standardized] = remaining
        }
        reconcileSecurityScopedAccess()
    }

    private func resolvedRecentFileURL(for url: URL, migratePath: Bool = true) -> URL? {
        guard let bookmark = recentFileBookmarks[Self.urlKey(url)] else { return nil }
        var isStale = false
        guard let resolved = try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope, .withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return nil }
        let oldKey = Self.urlKey(url)
        let newKey = Self.urlKey(resolved)
        let refreshed: Data?
        if isStale {
            let didStart = resolved.startAccessingSecurityScopedResource()
            defer { if didStart { resolved.stopAccessingSecurityScopedResource() } }
            refreshed = makeSecurityScopedBookmark(for: resolved)
        } else {
            refreshed = bookmark
        }
        if migratePath, oldKey != newKey {
            guard let refreshed else { return resolved }
            recentFiles.removeAll { Self.urlKey($0) == oldKey || Self.urlKey($0) == newKey }
            recentFiles.insert(resolved, at: 0)
            recentFileBookmarks.removeValue(forKey: oldKey)
            recentFileBookmarks[newKey] = refreshed
            persistRecentFiles()
        } else if isStale, let refreshed {
            recentFileBookmarks[oldKey] = refreshed
            persistRecentFiles()
        }
        return resolved
    }

    private func persistRecentFiles() {
        let records = recentFiles.map { url in
            RecentFileRecord(path: url.path, bookmark: recentFileBookmarks[Self.urlKey(url)])
        }
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: Self.recentFileRecordsKey)
        }
        UserDefaults.standard.set(recentFiles.map(\.path), forKey: Self.recentFilesKey)
    }

    private static func loadRecentFileRecords() -> [RecentFileRecord] {
        guard let data = UserDefaults.standard.data(forKey: recentFileRecordsKey) else { return [] }
        return (try? JSONDecoder().decode([RecentFileRecord].self, from: data)) ?? []
    }

    private static func urlKey(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    private static var isRunningInAppSandbox: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    public struct SessionRestoreOutcome {
        public let session: EditorSession?
        public let warning: String?
    }

    /// A failed restore is never silent: the session store keeps the unreadable manifest and
    /// any unsaved sidecar text on disk, and the reason is reported in the status bar.
    public static func restoreSession(using sessionStore: SessionPersisting) -> SessionRestoreOutcome {
        do {
            let session = try sessionStore.loadSession()
            guard let session, !session.documents.isEmpty else {
                return SessionRestoreOutcome(session: nil, warning: sessionStore.recoveryNotice)
            }

            return SessionRestoreOutcome(session: session, warning: sessionStore.recoveryNotice)
        } catch {
            return SessionRestoreOutcome(
                session: nil,
                warning: sessionStore.recoveryNotice ?? error.localizedDescription
            )
        }
    }

    /// Flags file-backed documents whose backing file no longer exists on disk.
    /// Only clean, empty-text documents are flagged: their content was never persisted
    /// (clean file-backed text is re-read from disk), so a deleted file means the content
    /// is unrecoverable. Dirty documents keep their in-session content and are never flagged.
    private func markMissingBackingFiles() {
        for index in documents.indices {
            let document = documents[index]
            guard let fileURL = document.fileURL, !document.isDirty, document.text.isEmpty else {
                continue
            }
            guard !document.requiresFileAuthorization else { continue }
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                documents[index].isMissingFile = true
            }
        }
    }

    /// Clean file-backed tabs are stored without text. Until the file has been read again their
    /// buffer is a placeholder, so mark them before the first event can reach Save. A missing file
    /// counts too: it may come back, for example when its volume is mounted again.
    private func markDocumentsAwaitingText() {
        for index in documents.indices where needsTextFromDisk(documents[index]) {
            let document = documents[index]
            documents[index].loadState = document.requiresFileAuthorization || document.isMissingFile
                ? .failed
                : .loading
        }
    }

    private func needsTextFromDisk(_ document: EditorDocument) -> Bool {
        document.fileURL != nil
            && !document.isDirty
            && document.text.isEmpty
            && !document.isImageFile
    }

    /// Reads the text of every tab flagged by `markDocumentsAwaitingText`.
    private func reloadFileBackedDocuments(_ ids: Set<EditorDocument.ID>) {
        for document in documents
        where ids.contains(document.id) && document.loadState == .loading && needsTextFromDisk(document) {
            guard let fileURL = document.fileURL else { continue }

            loadText(for: document.id, from: fileURL) { [weak self] result in
                guard case let .failure(error) = result else { return }
                self?.setStatus(
                    "Could not read \(fileURL.lastPathComponent): \(error.localizedDescription)",
                    tone: .warning
                )
            }
        }
    }

    private func reloadDocumentTextIfNeeded(id: EditorDocument.ID) {
        guard let document = documents.first(where: { $0.id == id }),
              let fileURL = document.fileURL,
              !document.isImageFile else { return }

        loadText(for: id, from: fileURL) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.setStatus("Access restored for \(fileURL.lastPathComponent).")
            case let .failure(error):
                if let index = self.documents.firstIndex(where: { $0.id == id }) {
                    self.documents[index].requiresFileAuthorization = true
                }
                self.setStatus("Could not read file: \(error.localizedDescription)", tone: .warning)
            }
        }
    }
}
