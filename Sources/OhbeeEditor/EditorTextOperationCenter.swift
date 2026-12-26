import AppKit
import OhbeeEditorCore

/// The exact text a sheet was opened for. Sheets apply their result later, when the selected tab,
/// the selection, or the text may have changed.
struct TextOperationTarget {
    let documentID: EditorDocument.ID
    /// Nil when the document had no editor on screen, so the whole text is meant.
    let range: NSRange?
    let text: String
}

final class EditorTextOperationCenter {
    static let shared = EditorTextOperationCenter()

    private weak var textView: NSTextView?
    private var documentID: EditorDocument.ID?

    private init() {}

    func register(textView: NSTextView, documentID: EditorDocument.ID) {
        self.textView = textView
        self.documentID = documentID
    }

    func unregister(textView: NSTextView) {
        guard self.textView === textView else {
            return
        }

        self.textView = nil
        self.documentID = nil
    }

    func applyTransform(
        named name: String,
        store: EditorStore,
        transform: (String) -> TextTransformResult
    ) {
        // The store reports why a tab without usable text, or a read-only file, cannot change.
        guard
            let document = store.selectedDocument,
            document.textUnavailableReason == nil,
            !document.isReadOnly,
            let textView = activeTextView(for: store)
        else {
            store.applyTransform(named: name, transform: transform)
            return
        }

        finalizeMarkedText(in: textView)
        let fullText = textView.string as NSString
        let targetRange = operationRange(in: textView, textLength: fullText.length)
        let originalText = fullText.substring(with: targetRange)

        switch transform(originalText) {
        case let .success(text, summary):
            guard text != originalText else {
                store.reportOperationStatus("\(name): no changes.")
                return
            }

            guard replaceText(in: textView, range: targetRange, with: text) else {
                store.reportOperationStatus("\(name): could not apply change.", tone: .warning)
                return
            }

            store.reportOperationStatus(summary)
            selectRangeAfterTransform(in: textView, originalDocument: document, replacement: text)
        case let .failure(message):
            store.reportOperationStatus("\(name)\(scopeNote(for: textView)): \(message)", tone: .warning)
        }
    }

    func inspectText(
        named name: String,
        store: EditorStore,
        inspector: (String) -> (message: String, tone: StatusMessageTone)
    ) {
        guard
            store.selectedDocument?.textUnavailableReason == nil,
            let textView = activeTextView(for: store)
        else {
            store.inspectSelectedText(named: name, inspector: inspector)
            return
        }

        finalizeMarkedText(in: textView)
        let source = textView.string as NSString
        let targetRange = operationRange(in: textView, textLength: source.length)
        let result = inspector(source.substring(with: targetRange))
        store.reportOperationStatus("\(name)\(scopeNote(for: textView)): \(result.message)", tone: result.tone)
    }

    /// Captures the selection, or the whole text, of the selected tab. Returns nil, after
    /// reporting why, when the tab has no usable text.
    func operationTarget(named name: String, store: EditorStore) -> TextOperationTarget? {
        guard let document = store.selectedDocument else { return nil }
        if let reason = document.textUnavailableReason {
            store.reportOperationStatus("\(name): \(reason)", tone: .warning)
            return nil
        }
        guard let textView = activeTextView(for: store) else {
            return TextOperationTarget(documentID: document.id, range: nil, text: document.text)
        }

        finalizeMarkedText(in: textView)
        let source = textView.string as NSString
        let targetRange = operationRange(in: textView, textLength: source.length)
        return TextOperationTarget(
            documentID: document.id,
            range: targetRange,
            text: source.substring(with: targetRange)
        )
    }

    func selectedText(store: EditorStore) -> String? {
        guard let textView = activeTextView(for: store) else {
            return nil
        }

        finalizeMarkedText(in: textView)
        let source = textView.string as NSString
        let selectedRange = textView.selectedRange()
        guard selectedRange.length > 0, NSMaxRange(selectedRange) <= source.length else {
            return nil
        }

        return source.substring(with: selectedRange)
    }

    /// Applies a sheet's result to the text it was opened for, and to nothing else.
    func applyTransform(
        named name: String,
        to target: TextOperationTarget,
        store: EditorStore,
        transform: (String) -> TextTransformResult
    ) {
        guard store.selectedDocumentID == target.documentID else {
            store.reportOperationStatus("\(name): not applied, because another tab is selected now.", tone: .warning)
            return
        }

        if let range = target.range, let textView = activeTextView(for: store) {
            let source = textView.string as NSString
            guard NSMaxRange(range) <= source.length, source.substring(with: range) == target.text else {
                store.reportOperationStatus("\(name): not applied, because the text has changed.", tone: .warning)
                return
            }

            switch transform(target.text) {
            // Selecting the target would lose the caret, so do it only when the text changes.
            case .success(target.text, _):
                store.reportOperationStatus("\(name): no changes.")
            case let .failure(message):
                store.reportOperationStatus("\(name): \(message)", tone: .warning)
            case let result:
                textView.setSelectedRange(range)
                applyTransform(named: name, store: store) { _ in result }
            }
            return
        }

        if store.selectedDocument?.text != target.text {
            store.reportOperationStatus("\(name): not applied, because the text has changed.", tone: .warning)
            return
        }

        applyTransform(named: name, store: store, transform: transform)
    }

    /// Selects a part of a sheet's text in the editor. `range` counts from the start of that text.
    func select(_ range: NSRange, in target: TextOperationTarget, store: EditorStore) {
        store.selectDocument(target.documentID)
        // Another tab gets its editor only after the current update.
        DispatchQueue.main.async { [weak self] in
            guard let self, let textView = activeTextView(for: store) else { return }
            let selection = NSRange(location: (target.range?.location ?? 0) + range.location, length: range.length)
            guard NSMaxRange(selection) <= (textView.string as NSString).length else { return }
            textView.setSelectedRange(selection)
            textView.scrollRangeToVisible(selection)
            textView.showFindIndicator(for: selection)
            textView.window?.makeFirstResponder(textView)
        }
    }

    func focusEditor(for store: EditorStore) {
        guard let textView = activeTextView(for: store) else { return }
        textView.window?.makeFirstResponder(textView)
    }

    /// Goes to the match after or before the selection, as Find Next does in other Mac apps.
    func selectAdjacentSearchMatch(forward: Bool, store: EditorStore) {
        guard let textView = activeTextView(for: store) else { return }
        finalizeMarkedText(in: textView)
        store.selectMatch(forward: forward, from: textView.selectedRange())
        selectCurrentSearchMatch(store: store)
    }

    func selectCurrentSearchMatch(store: EditorStore) {
        guard
            let textView = activeTextView(for: store),
            store.currentMatchIndex != nil,
            let range = store.currentSearchMatchRange
        else {
            return
        }

        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
    }

    func replaceCurrentSearchMatch(store: EditorStore) {
        guard
            let textView = activeTextView(for: store),
            store.currentMatchIndex != nil
        else {
            store.replaceCurrentMatch()
            return
        }

        finalizeMarkedText(in: textView)
        // After a tab change or a click the selection can be elsewhere. Replace only what the user
        // sees selected; otherwise go to the next match first.
        let selection = textView.selectedRange()
        if store.currentSearchMatchRange != selection {
            store.selectMatch(forward: true, from: NSRange(location: selection.location, length: 0))
        }
        guard let range = store.currentSearchMatchRange else {
            store.reportOperationStatus("Search results are updating.", tone: .warning)
            return
        }
        guard range == selection else {
            selectCurrentSearchMatch(store: store)
            store.reportOperationStatus("Selected the next match. Replace again to change it.")
            return
        }

        guard let replacement = SearchReplaceEngine.replacementText(
            forMatchAt: range,
            in: textView.string,
            options: store.searchOptions
        ) else {
            store.reportOperationStatus("Replace: this match is no longer available.", tone: .warning)
            store.requestSearchSelectionAfterEvaluation()
            return
        }
        guard replaceText(in: textView, range: range, with: replacement) else {
            store.reportOperationStatus("Replace: could not apply change.", tone: .warning)
            return
        }

        store.reportOperationStatus("Replaced 1 match.")
        // Continue after the new text, which may contain the searched text itself. An empty match
        // such as `^` is still at the same place, so go past it.
        let end = range.location + (replacement as NSString).length
        store.requestSearchSelectionAfterEvaluation(from: range.length == 0 ? end + 1 : end)
    }

    func replaceAllSearchMatches(store: EditorStore) {
        guard let textView = activeTextView(for: store) else {
            store.replaceAllMatches()
            return
        }

        finalizeMarkedText(in: textView)
        switch SearchReplaceEngine.replaceAll(in: textView.string, options: store.searchOptions) {
        case let .success(text, replacementCount):
            guard replacementCount > 0, text != textView.string else {
                store.reportOperationStatus("No matches replaced.")
                return
            }

            let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
            guard replaceText(in: textView, range: fullRange, with: text) else {
                store.reportOperationStatus("Replace All: could not apply change.", tone: .warning)
                return
            }

            store.reportOperationStatus(replacementCount == 1
                ? "Replaced 1 match."
                : "Replaced \(replacementCount) matches.")
            store.requestSearchSelectionAfterEvaluation()
        case let .failure(message):
            store.reportOperationStatus(message, tone: .warning)
        }
    }

    func duplicateLineInActiveEditor() {
        guard let textView = textView as? SmartIndentingTextView else { return }
        textView.duplicateLine()
    }

    func moveLineInActiveEditor(up: Bool) {
        guard let textView = textView as? SmartIndentingTextView else { return }
        if up {
            textView.moveLineUp()
        } else {
            textView.moveLineDown()
        }
    }

    private func activeTextView(for store: EditorStore) -> NSTextView? {
        guard
            let textView,
            documentID == store.selectedDocumentID
        else {
            return nil
        }

        return textView
    }

    /// Positions in messages count from the start of the selection.
    private func scopeNote(for textView: NSTextView) -> String {
        textView.selectedRange().length > 0 ? " (selection)" : ""
    }

    private func operationRange(in textView: NSTextView, textLength: Int) -> NSRange {
        let selectedRange = textView.selectedRange()
        guard selectedRange.length > 0 else {
            return NSRange(location: 0, length: textLength)
        }

        guard selectedRange.location + selectedRange.length <= textLength else {
            return NSRange(location: 0, length: textLength)
        }

        return selectedRange
    }

    private func replaceText(in textView: NSTextView, range: NSRange, with replacement: String) -> Bool {
        guard textView.isEditable else {
            return false
        }

        finalizeMarkedText(in: textView)

        guard let textStorage = textView.textStorage,
              textView.shouldChangeText(in: range, replacementString: replacement) else {
            return false
        }

        textView.breakUndoCoalescing()
        textView.undoManager?.beginUndoGrouping()
        textStorage.replaceCharacters(in: range, with: replacement)
        textView.didChangeText()
        textView.undoManager?.endUndoGrouping()
        return true
    }

    func commitPendingInput() {
        if let textView {
            finalizeMarkedText(in: textView)
        }
    }

    private func finalizeMarkedText(in textView: NSTextView) {
        guard textView.hasMarkedText() else { return }
        textView.unmarkText()
        // Keeps the input method from continuing with a word that is already in the text.
        textView.inputContext?.discardMarkedText()
    }

    private func selectRangeAfterTransform(
        in textView: NSTextView,
        originalDocument: EditorDocument,
        replacement: String
    ) {
        guard originalDocument.id == documentID else {
            return
        }

        let insertionLocation = textView.selectedRange().location
        let replacementLength = (replacement as NSString).length
        let selectionLocation = max(0, insertionLocation - replacementLength)
        let selection = NSRange(location: selectionLocation, length: replacementLength)
        textView.setSelectedRange(selection)
        textView.scrollRangeToVisible(selection)
    }
}
