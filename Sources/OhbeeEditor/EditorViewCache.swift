import AppKit
import OhbeeEditorCore

/// Keeps the editor view of each open tab alive while another tab is shown.
///
/// SwiftUI builds a new view on every tab switch, but caret, scroll position, and undo history all
/// live in the AppKit text view: undo actions act on the text storage they were recorded for. The
/// coordinator already remembers which settings its view was last updated with, so handing the
/// same coordinator back is enough to resume a tab. Main thread only.
final class EditorViewCache {
    static let shared = EditorViewCache()

    /// Text layout costs far more memory than the text itself, so the least recently used views
    /// are dropped beyond this many characters. A dropped tab keeps its text and loses only its
    /// caret, scroll position, and undo history.
    private static let maximumCharacterCount = 20_000_000

    /// Least recently used first.
    private var entries: [(id: EditorDocument.ID, coordinator: HighlightedTextEditor.Coordinator)] = []

    private init() {}

    func coordinator(for id: EditorDocument.ID) -> HighlightedTextEditor.Coordinator? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let entry = entries.remove(at: index)
        entries.append(entry)
        return entry.coordinator
    }

    func store(_ coordinator: HighlightedTextEditor.Coordinator, for id: EditorDocument.ID) {
        entries.removeAll { $0.id == id }
        entries.append((id, coordinator))
        trim()
    }

    /// Drops the views of closed tabs.
    func retainOnly(_ ids: Set<EditorDocument.ID>) {
        for entry in entries where !ids.contains(entry.id) {
            entry.coordinator.discardView()
        }
        entries.removeAll { !ids.contains($0.id) }
    }

    private func trim() {
        var characterCount = entries.reduce(0) { $0 + $1.coordinator.characterCount }
        while characterCount > Self.maximumCharacterCount, entries.count > 1 {
            let evicted = entries.removeFirst().coordinator
            characterCount -= evicted.characterCount
            evicted.discardView()
        }
    }
}
