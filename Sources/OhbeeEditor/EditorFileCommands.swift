import AppKit
import OhbeeEditorCore

/// The single implementation of file and tab-close commands. Both the menu bar
/// (`OhbeeEditorApp`) and the in-window controls (`ContentView`) route through this type so the
/// two surfaces cannot drift apart on save prompts, unsaved-change warnings, or panel behavior.
struct EditorFileCommands {
    let store: EditorStore

    func openFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true

        guard panel.runModal() == .OK else {
            return
        }

        for url in panel.urls {
            store.openDocument(from: url)
        }
    }

    @discardableResult
    func save() -> Bool {
        // An image, or a file that is still loading or unreadable, has nothing to write. The store
        // refuses it with a status message; a Save As panel would only lead to the same refusal.
        if !store.canSaveSelectedDocument {
            return store.saveSelectedDocument()
        }

        if let document = store.selectedDocument, store.selectedDocumentChangedOnDisk {
            let decision = ChangedFileWarning.decision(for: document)
            guard reselect(document.id) else {
                return false
            }

            switch decision {
            case .saveAs:
                return saveAs()
            case .overwrite:
                return store.saveSelectedDocument(overwritingChangesOnDisk: true)
            case .cancel:
                return false
            }
        }

        if store.saveSelectedDocument() {
            return true
        }

        return saveAs()
    }

    @discardableResult
    func saveAs() -> Bool {
        guard let document = store.selectedDocument else {
            return false
        }

        if !store.canSaveSelectedDocument {
            return store.saveSelectedDocument()
        }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = document.title

        guard panel.runModal() == .OK, let fileURL = panel.url, reselect(document.id) else {
            return false
        }

        return store.saveSelectedDocument(to: fileURL)
    }

    /// Opening a file from Finder can switch tabs while an alert or panel is up. The answer is
    /// about the tab that the alert or panel was shown for.
    private func reselect(_ id: EditorDocument.ID) -> Bool {
        store.selectDocument(id)
        return store.selectedDocument?.id == id
    }

    func saveAll() {
        store.saveAllDocuments()
    }

    /// Shortcuts reach the menu items also while a sheet or panel is open. The tab behind it must
    /// stay, because the sheet still refers to it.
    private var isTabBehindSheetOrPanel: Bool {
        NSApp.modalWindow != nil || NSApp.windows.contains { $0.attachedSheet != nil }
    }

    func selectAdjacentTab(forward: Bool) {
        guard !isTabBehindSheetOrPanel else {
            return
        }

        store.selectAdjacentDocument(forward: forward)
    }

    func selectTab(at index: Int) {
        guard !isTabBehindSheetOrPanel, store.documents.indices.contains(index) else {
            return
        }

        store.selectDocument(store.documents[index].id)
    }

    func selectLastTab() {
        selectTab(at: store.documents.count - 1)
    }

    func closeSelectedTab() {
        guard !isTabBehindSheetOrPanel else {
            return
        }

        guard let selectedDocumentID = store.selectedDocumentID else {
            return
        }

        closeTab(selectedDocumentID)
    }

    func closeTab(_ id: EditorDocument.ID) {
        store.commitPendingInput?()
        guard let document = store.documents.first(where: { $0.id == id }) else {
            return
        }

        // Edits of a file that is gone exist only in this tab, so those need the warning below.
        if document.isMissingFile, !document.isDirty {
            store.discardMissingDocument(id)
            return
        }

        closeDocumentsWithWarning([document]) {
            store.closeDocument(id)
        }
    }

    func closeOtherTabs(keeping id: EditorDocument.ID) {
        store.commitPendingInput?()
        let closingDocuments = store.documents.filter { $0.id != id }
        closeDocumentsWithWarning(closingDocuments) {
            store.closeOtherDocuments(keeping: id)
        }
    }

    func closeTabsToRight(of id: EditorDocument.ID) {
        store.commitPendingInput?()
        guard let index = store.documents.firstIndex(where: { $0.id == id }) else {
            return
        }

        let closingDocuments = Array(store.documents.suffix(from: index + 1))
        closeDocumentsWithWarning(closingDocuments) {
            store.closeDocumentsToRight(of: id)
        }
    }

    func closeAllTabs() {
        store.commitPendingInput?()
        closeDocumentsWithWarning(store.documents) {
            store.closeAllDocuments()
        }
    }

    func hasTabsToRight(of id: EditorDocument.ID) -> Bool {
        guard let index = store.documents.firstIndex(where: { $0.id == id }) else {
            return false
        }

        return index < store.documents.count - 1
    }

    private func closeDocumentsWithWarning(_ documents: [EditorDocument], close: () -> Void) {
        switch UnsavedTabWarning.closeDecision(for: documents) {
        case .closeWithoutSaving:
            close()
        case .saveThenClose, .saveAllThenClose:
            guard let warnings = saveDirtyDocuments(in: documents) else {
                return
            }

            close()
            // Closing reports its own status, which would hide what the user needs to know.
            if !warnings.isEmpty {
                store.reportOperationStatus(warnings.joined(separator: " "), tone: .warning)
            }
        case .cancel:
            return
        }
    }

    /// Saves every dirty document that is about to close. Unsaved notes go through Save As so
    /// the user decides where new files land. A cancelled or failed save aborts the close, so a
    /// buffer is never discarded because part of the batch could not be written.
    /// Returns warnings about files that were saved, or nil when the close must not go on.
    private func saveDirtyDocuments(in documents: [EditorDocument]) -> [String]? {
        let previousSelectionID = store.selectedDocumentID
        var warnings: [String] = []

        for document in documents where document.isDirty {
            store.selectDocument(document.id)
            guard save() else {
                if let previousSelectionID {
                    store.selectDocument(previousSelectionID)
                }
                store.reportOperationStatus(
                    "Close cancelled: \(document.title) was not saved.",
                    tone: .warning
                )
                return nil
            }

            if store.statusMessageTone == .warning, let warning = store.statusMessage {
                warnings.append(warning)
            }
        }

        return warnings
    }
}
