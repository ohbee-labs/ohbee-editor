import AppKit
import SwiftUI
import OhbeeEditorCore

struct HighlightedTextEditor: NSViewRepresentable {
    @Binding var text: String
    let language: EditorLanguage
    let documentID: EditorDocument.ID
    var showLineNumbers: Bool = true
    var wordWrap: Bool = true
    var isLargeFile: Bool = false
    var isReadOnly: Bool = false
    var fontSize: CGFloat = NSFont.systemFontSize
    var searchOptions = SearchOptions()
    var currentSearchMatchIndex: Int?
    var searchMatchRanges: [NSRange] = []
    var onFileDrop: (([URL]) -> Void)? = nil

    /// Line numbers are disabled for large files to prevent per-keystroke full scans.
    private var effectiveShowLineNumbers: Bool { showLineNumbers && !isLargeFile }

    func makeCoordinator() -> Coordinator {
        // Large documents are not cached: holding several laid-out views of them costs too much.
        if !isLargeFile, let cached = EditorViewCache.shared.coordinator(for: documentID) {
            return cached
        }
        return Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.attachmentCount += 1
        // Resuming a tab: `updateNSView` runs next and applies whatever changed meanwhile.
        if let scrollView = context.coordinator.scrollView,
           let textView = scrollView.documentView as? SmartIndentingTextView {
            context.coordinator.needsHighlighting = true
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
            return scrollView
        }

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = !wordWrap
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        // Layer-backed so the scroll view clips its ruler and content to its own bounds,
        // preventing the gutter separator from rendering into adjacent SwiftUI views.
        scrollView.wantsLayer = true
        scrollView.layer?.masksToBounds = true

        let textView = SmartIndentingTextView()
        textView.delegate = context.coordinator
        textView.languageProvider = { [weak coordinator = context.coordinator] in
            coordinator?.language ?? .plainText
        }
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        // Logs, code, and keys must stay as typed and pasted. These follow the system settings
        // unless they are turned off here.
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        if #available(macOS 14.0, *) {
            textView.inlinePredictionType = .no
        }
        textView.allowsUndo = true
        let editorFont = EditorFont.monospaced(ofSize: fontSize, weight: .regular)
        textView.font = editorFont
        textView.applyEditorParagraphStyle(for: editorFont)
        textView.textColor = .textColor
        textView.backgroundColor = .textBackgroundColor
        textView.isEditable = !isReadOnly
        textView.insertionPointColor = isReadOnly ? .clear : .controlAccentColor
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.isVerticallyResizable = true
        textView.string = text
        textView.updateLayoutStrategy()
        textView.configureWordWrap(wordWrap, in: scrollView)
        context.coordinator.syncedText = text

        scrollView.documentView = textView
        context.coordinator.scrollView = scrollView
        context.coordinator.observeScrolling(of: scrollView)
        if !isLargeFile {
            EditorViewCache.shared.store(context.coordinator, for: documentID)
        }
        context.coordinator.documentID = documentID
        context.coordinator.language = language
        context.coordinator.isLargeFile = isLargeFile
        context.coordinator.fontSize = fontSize
        context.coordinator.wordWrap = wordWrap
        context.coordinator.searchOptions = searchOptions
        context.coordinator.currentSearchMatchIndex = currentSearchMatchIndex
        context.coordinator.searchMatchRanges = searchMatchRanges
        context.coordinator.applyHighlighting(to: textView)
        EditorTextOperationCenter.shared.register(textView: textView, documentID: documentID)
        textView.onFileDrop = onFileDrop
        var rulerRef: LineNumberRulerView?
        if effectiveShowLineNumbers {
            let ruler = LineNumberRulerView(scrollView: scrollView, textView: textView)
            scrollView.verticalRulerView = ruler
            scrollView.hasVerticalRuler = true
            scrollView.rulersVisible = true
            rulerRef = ruler
        }
        let fileURLType = NSPasteboard.PasteboardType.fileURL
        if !textView.registeredDraggedTypes.contains(fileURLType) {
            textView.registerForDraggedTypes(textView.registeredDraggedTypes + [fileURLType])
        }

        DispatchQueue.main.async {
            textView.window?.makeFirstResponder(textView)
            rulerRef?.syncCursorLine()
        }

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? SmartIndentingTextView else {
            return
        }

        textView.onFileDrop = onFileDrop
        context.coordinator.text = $text
        let documentChanged = context.coordinator.documentID != documentID
        let languageChanged = context.coordinator.language != language
        let fontSizeChanged = context.coordinator.fontSize != fontSize
        let wordWrapChanged = context.coordinator.wordWrap != wordWrap
        let searchChanged = context.coordinator.searchOptions != searchOptions
            || context.coordinator.currentSearchMatchIndex != currentSearchMatchIndex
            || context.coordinator.searchMatchRanges != searchMatchRanges
        context.coordinator.documentID = documentID
        context.coordinator.language = language
        context.coordinator.isLargeFile = isLargeFile
        context.coordinator.fontSize = fontSize
        context.coordinator.wordWrap = wordWrap
        context.coordinator.searchOptions = searchOptions
        context.coordinator.currentSearchMatchIndex = currentSearchMatchIndex
        context.coordinator.searchMatchRanges = searchMatchRanges
        EditorTextOperationCenter.shared.register(textView: textView, documentID: documentID)
        textView.isEditable = !isReadOnly
        textView.insertionPointColor = isReadOnly ? .clear : .controlAccentColor

        if wordWrapChanged {
            textView.configureWordWrap(wordWrap, in: scrollView)
            textView.refreshAfterWordWrapChange()
            DispatchQueue.main.async {
                guard textView.enclosingScrollView === scrollView else { return }
                textView.configureWordWrap(wordWrap, in: scrollView)
                textView.refreshAfterWordWrapChange()
                scrollView.verticalRulerView?.needsDisplay = true
            }
        }

        if effectiveShowLineNumbers {
            if !(scrollView.verticalRulerView is LineNumberRulerView) {
                let ruler = LineNumberRulerView(scrollView: scrollView, textView: textView)
                scrollView.verticalRulerView = ruler
                scrollView.hasVerticalRuler = true
            }
            scrollView.rulersVisible = true
            scrollView.verticalRulerView?.needsDisplay = true
        } else {
            scrollView.rulersVisible = false
        }

        if fontSizeChanged {
            let newFont = EditorFont.monospaced(ofSize: fontSize, weight: .regular)
            textView.font = newFont
            textView.applyEditorParagraphStyle(for: newFont)
            context.coordinator.applyHighlighting(to: textView)
        }

        // Comparing with the last exchanged value is instant when nothing changed, because both are
        // the same string in memory. Reading and comparing the whole view content is not.
        if context.coordinator.syncedText != text {
            let selectedRanges = textView.selectedRanges
            context.coordinator.isApplyingExternalText = true
            textView.string = text
            textView.updateLayoutStrategy()
            context.coordinator.syncedText = text
            let textLength = (text as NSString).length
            let validRanges = selectedRanges.filter { NSMaxRange($0.rangeValue) <= textLength }
            textView.selectedRanges = validRanges.isEmpty
                ? [NSValue(range: NSRange(location: 0, length: 0))]
                : validRanges
            context.coordinator.isApplyingExternalText = false
            // Recorded undo actions address ranges of the replaced text; running one could raise
            // an out-of-bounds exception.
            textView.undoManager?.removeAllActions()
            context.coordinator.applyHighlighting(to: textView)
        } else if languageChanged || context.coordinator.needsHighlighting {
            // A long text has colors of the old language in every part that was scrolled through.
            context.coordinator.applyHighlighting(to: textView, clearsWholeText: languageChanged)
        } else if searchChanged {
            context.coordinator.applySearchHighlights(to: textView)
        }

        if documentChanged {
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        // The same view may already be attached again before SwiftUI tears down its old host.
        coordinator.attachmentCount -= 1
        guard coordinator.attachmentCount == 0 else { return }

        if let textView = scrollView.documentView as? NSTextView {
            EditorTextOperationCenter.shared.unregister(textView: textView)
        }

        coordinator.cancelScheduledHighlighting()
        if coordinator.isLargeFile {
            coordinator.discardView()
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var language: EditorLanguage = .plainText
        var documentID: EditorDocument.ID?
        var isApplyingExternalText = false
        /// The value last passed between the text view and the store, in either direction.
        var syncedText = ""
        var isLargeFile: Bool = false
        var fontSize: CGFloat = NSFont.systemFontSize
        var wordWrap: Bool = true
        var searchOptions = SearchOptions()
        var currentSearchMatchIndex: Int?
        var searchMatchRanges: [NSRange] = []
        /// The view this coordinator drives, kept while its tab is in the background.
        var scrollView: NSScrollView?
        var attachmentCount = 0
        /// Set when a view is resumed, because pending highlighting is cancelled on a tab switch.
        var needsHighlighting = false

        /// Releases the view for good. Undo actions hold on to the text storage they apply to, which
        /// would otherwise keep the whole view alive.
        func discardView() {
            (scrollView?.documentView as? NSTextView)?.undoManager?.removeAllActions()
            scrollView = nil
        }

        var characterCount: Int {
            (scrollView?.documentView as? NSTextView)?.textStorage?.length ?? 0
        }

        /// The part of a long text that is highlighted now. Nil when that is unknown or outdated.
        private var highlightedRange: NSRange?
        private var scrollObserver: NSObjectProtocol?

        deinit {
            if let scrollObserver {
                NotificationCenter.default.removeObserver(scrollObserver)
            }
        }

        /// Long texts are highlighted only around the visible part, so the rest follows on scroll.
        func observeScrolling(of scrollView: NSScrollView) {
            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: nil
            ) { [weak self] _ in
                self?.highlightAfterScrolling()
            }
        }

        private func highlightAfterScrolling() {
            guard let textView = scrollView?.documentView as? NSTextView,
                  !isLargeFile,
                  pendingHighlight == nil,
                  characterCount > SimpleSyntaxHighlighter.visibleOnlyThreshold,
                  language != .plainText || !searchOptions.query.isEmpty else { return }

            scheduleHighlighting(after: 0.05) { [weak self, weak textView] in
                guard let self, let textView else { return }
                let visibleRange = textView.visibleCharacterRange()
                if let highlighted = self.highlightedRange,
                   NSUnionRange(highlighted, visibleRange) == highlighted {
                    return
                }
                self.applyHighlighting(to: textView)
            }
        }

        private let highlighter = SimpleSyntaxHighlighter()
        private var pendingHighlight: DispatchWorkItem?

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingExternalText, let textView = notification.object as? NSTextView else {
                return
            }

            highlightedRange = nil
            let newText = textView.nativeStringCopy()
            syncedText = newText
            text.wrappedValue = newText
            scheduleHighlighting(to: textView)
        }

        func applyHighlighting(to textView: NSTextView, clearsWholeText: Bool = false) {
            pendingHighlight?.cancel()
            pendingHighlight = nil
            needsHighlighting = false
            // Not `textView.font`: that is the font of the first character, which can be bold.
            let font = EditorFont.monospaced(ofSize: fontSize, weight: .regular)
            guard !isLargeFile else {
                textView.applyEditorParagraphStyle(for: font)
                textView.typingAttributes = textView.defaultEditorTypingAttributes(for: font)
                applySearchHighlights(to: textView)
                return
            }
            highlighter.apply(
                language: language,
                font: font,
                to: textView,
                visibleOnlyWhenLarge: true,
                clearsWholeText: clearsWholeText
            )
            applySearchHighlights(to: textView)
            highlightedRange = characterCount > SimpleSyntaxHighlighter.visibleOnlyThreshold
                ? textView.visibleCharacterRangeWithContext()
                : nil
        }

        func scheduleHighlighting(to textView: NSTextView) {
            guard !isLargeFile else { return }
            guard language != .plainText else {
                return
            }

            scheduleHighlighting(after: 0.15) { [weak self, weak textView] in
                guard let self, let textView else { return }
                self.applyHighlighting(to: textView)
            }
        }

        private func scheduleHighlighting(after delay: TimeInterval, action: @escaping () -> Void) {
            pendingHighlight?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                self?.pendingHighlight = nil
                action()
            }
            pendingHighlight = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        }

        func cancelScheduledHighlighting() {
            pendingHighlight?.cancel()
            pendingHighlight = nil
        }

        func applySearchHighlights(to textView: NSTextView) {
            // Temporary attributes only affect drawing. Attributes in the text storage would make
            // AppKit lay out the text again for every search and every key press.
            guard let layoutManager = textView.layoutManager else { return }

            let source = textView.string as NSString
            let fullRange = NSRange(location: 0, length: source.length)
            let shouldLimitSearchHighlights = isLargeFile || source.length > 300_000
            let limitedRange = shouldLimitSearchHighlights ? textView.visibleCharacterRangeWithContext() : fullRange
            layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: fullRange)

            guard !isLargeFile, !searchOptions.query.isEmpty else {
                return
            }

            // Highlighting mirrors the ranges the store published for every search mode, so the
            // match count in the search bar and the highlighted text cannot disagree, and no
            // matching work is repeated during view updates.
            //
            // Published ranges describe the text the store last evaluated. A deferred highlight
            // can therefore run against shorter text, so every range is intersected with the live
            // text and only the surviving part is drawn. Passing an out-of-bounds range to
            // AppKit raises an exception that Swift cannot catch.
            let ranges = searchMatchRanges.compactMap { range -> NSRange? in
                let drawable = NSIntersectionRange(range, limitedRange)
                guard drawable.length > 0, NSMaxRange(drawable) <= source.length else { return nil }
                return drawable
            }
            let maxBackgroundMatches = shouldLimitSearchHighlights ? 600 : 2_000
            for range in ranges.prefix(maxBackgroundMatches) {
                layoutManager.addTemporaryAttribute(
                    .backgroundColor,
                    value: NSColor.systemYellow.withAlphaComponent(0.22),
                    forCharacterRange: range
                )
            }

            if let currentRange = currentVisibleSearchRange(in: textView, visibleRange: limitedRange) {
                layoutManager.addTemporaryAttribute(
                    .backgroundColor,
                    value: NSColor.systemYellow.withAlphaComponent(0.55),
                    forCharacterRange: currentRange
                )
            }
        }

        /// The emphasized match comes from the store's current match index rather than from the
        /// editor selection, so it stays correct when the caret moves away from a match.
        private func currentVisibleSearchRange(in textView: NSTextView, visibleRange: NSRange) -> NSRange? {
            guard
                let index = currentSearchMatchIndex,
                searchMatchRanges.indices.contains(index)
            else {
                return nil
            }

            let range = searchMatchRanges[index]
            let source = textView.string as NSString
            guard
                NSMaxRange(range) <= source.length,
                NSIntersectionRange(range, visibleRange).length > 0
            else {
                return nil
            }

            return range
        }
    }
}

private extension NSTextView {
    private static let editorTabWidthInSpaces = 4

    /// `string` is a bridged object that Swift reads one character at a time. A native copy makes
    /// later comparisons, counts, and searches of a long text many times faster.
    func nativeStringCopy() -> String {
        let bridged = string
        // Nil for an unpaired surrogate, which UTF-8 cannot store.
        guard let data = (bridged as NSString).data(using: String.Encoding.utf8.rawValue) else {
            return bridged
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Lets AppKit lay out only the part of a long text that is on screen.
    func updateLayoutStrategy() {
        layoutManager?.allowsNonContiguousLayout = (textStorage?.length ?? 0) > Self.fullLayoutCharacterLimit
    }

    private static let fullLayoutCharacterLimit = 200_000

    func configureWordWrap(_ isEnabled: Bool, in scrollView: NSScrollView) {
        scrollView.hasHorizontalScroller = !isEnabled
        scrollView.tile()

        let contentSize = scrollView.contentSize
        minSize = NSSize(width: 0, height: 0)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        isHorizontallyResizable = !isEnabled
        autoresizingMask = isEnabled ? [.width] : []

        guard let textContainer else { return }
        textContainer.widthTracksTextView = isEnabled
        textContainer.containerSize = NSSize(
            width: isEnabled ? max(1, contentSize.width) : CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )

        if isEnabled {
            let targetSize = NSSize(width: max(1, contentSize.width), height: max(bounds.height, contentSize.height))
            setFrameSize(targetSize)
            scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: scrollView.contentView.bounds.origin.y))
        } else {
            // A long text is laid out while it is scrolled, and the view grows with it.
            if layoutManager?.allowsNonContiguousLayout == false {
                layoutManager?.ensureLayout(for: textContainer)
            }
            let usedSize = layoutManager?.usedRect(for: textContainer).size ?? bounds.size
            let targetSize = NSSize(
                width: max(contentSize.width, ceil(usedSize.width + textContainerInset.width * 2)),
                height: max(bounds.height, contentSize.height, ceil(usedSize.height + textContainerInset.height * 2))
            )
            setFrameSize(targetSize)
        }
    }

    /// Changing the container size has already invalidated the layout.
    func refreshAfterWordWrapChange() {
        needsDisplay = true
        if let scrollView = enclosingScrollView {
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    func applyEditorParagraphStyle(for font: NSFont) {
        let paragraphStyle = editorParagraphStyle(for: font)
        defaultParagraphStyle = paragraphStyle
        typingAttributes = defaultEditorTypingAttributes(for: font)
        guard let textStorage else { return }
        textStorage.beginEditing()
        textStorage.addAttribute(
            .paragraphStyle,
            value: paragraphStyle,
            range: NSRange(location: 0, length: (string as NSString).length)
        )
        textStorage.endEditing()
    }

    func defaultEditorTypingAttributes(for font: NSFont) -> [NSAttributedString.Key: Any] {
        [
            .font: font,
            .foregroundColor: NSColor.textColor,
            .paragraphStyle: editorParagraphStyle(for: font)
        ]
    }

    private func editorParagraphStyle(for font: NSFont) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let tabWidth = Self.editorTabWidth(for: font)
        style.defaultTabInterval = tabWidth
        style.tabStops = []
        return style
    }

    private static func editorTabWidth(for font: NSFont) -> CGFloat {
        let spaces = String(repeating: " ", count: editorTabWidthInSpaces)
        return max(1, (spaces as NSString).size(withAttributes: [.font: font]).width)
    }

    func visibleCharacterRangeWithContext() -> NSRange {
        visibleCharacterRange(verticalMargin: 600)
    }

    func visibleCharacterRange(verticalMargin: CGFloat = 0) -> NSRange {
        let source = string as NSString
        guard
            let layoutManager,
            let textContainer,
            let scrollView = enclosingScrollView
        else {
            return NSRange(location: 0, length: source.length)
        }

        let visibleRect = scrollView.contentView.bounds.insetBy(dx: 0, dy: -verticalMargin)
        let glyphRange = layoutManager.glyphRange(forBoundingRect: visibleRect, in: textContainer)
        var characterRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        characterRange = source.lineRange(for: characterRange)

        let start = max(0, min(characterRange.location, source.length))
        let end = max(start, min(NSMaxRange(characterRange), source.length))
        return NSRange(location: start, length: end - start)
    }
}

final class SmartIndentingTextView: NSTextView {
    /// The window's shared undo manager would mix the history of all tabs, so Undo in one tab
    /// could silently change another. Each tab undoes only its own edits.
    private let documentUndoManager = UndoManager()

    override var undoManager: UndoManager? { documentUndoManager }

    // NSWindow answers these menu actions with its own undo manager, so the editor has to handle
    // them before they reach the window.
    @objc func undo(_ sender: Any?) {
        documentUndoManager.undo()
    }

    @objc func redo(_ sender: Any?) {
        documentUndoManager.redo()
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(undo(_:)):
            menuItem.title = documentUndoManager.undoMenuItemTitle
            return isEditable && documentUndoManager.canUndo
        case #selector(redo(_:)):
            menuItem.title = documentUndoManager.redoMenuItemTitle
            return isEditable && documentUndoManager.canRedo
        default:
            return super.validateMenuItem(menuItem)
        }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            return isEditable && documentUndoManager.canUndo
        case #selector(redo(_:)):
            return isEditable && documentUndoManager.canRedo
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    var languageProvider: (() -> EditorLanguage)?
    var onFileDrop: (([URL]) -> Void)?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if fileURLs(from: sender) != nil {
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let urls = fileURLs(from: sender), !urls.isEmpty {
            onFileDrop?(urls)
            return true
        }
        return super.performDragOperation(sender)
    }

    private func fileURLs(from info: NSDraggingInfo) -> [URL]? {
        let pb = info.draggingPasteboard
        guard let objects = pb.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !objects.isEmpty else {
            return nil
        }
        return objects
    }

    // MARK: - Column Selection

    /// Set between an Option-click and its mouse-up. Column mode itself starts with the first drag,
    /// so a plain Option-click only places the insertion point.
    private var columnAnchorPoint: NSPoint?
    private var columnRanges: [NSRange] = []
    private var isUpdatingColumnSelection = false

    /// Column mode lasts exactly as long as the ranges it recorded are still the selection and the
    /// text they were measured in. See `setSelectedRanges` and `didChangeText`.
    private var isColumnSelecting: Bool { !columnRanges.isEmpty }
    private var hasColumnText: Bool { columnRanges.contains { $0.length > 0 } }

    override func mouseDown(with event: NSEvent) {
        columnRanges = []
        guard event.modifierFlags.contains(.option) else {
            columnAnchorPoint = nil
            super.mouseDown(with: event)
            return
        }

        window?.makeFirstResponder(self)
        let anchorPoint = convert(event.locationInWindow, from: nil)
        columnAnchorPoint = anchorPoint
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: anchorPoint), length: 0))
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor = columnAnchorPoint else {
            super.mouseDragged(with: event)
            return
        }
        refreshColumnRanges(from: anchor, to: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard columnAnchorPoint != nil else {
            super.mouseUp(with: event)
            return
        }
        // Column selection stays active until the selection or the text changes, or ESC.
        columnAnchorPoint = nil
    }

    /// Any selection the column code did not make itself (keyboard, Select All, search, a
    /// transform) ends column mode, so copy, cut, and delete never act on ranges the user no
    /// longer sees.
    override func setSelectedRanges(
        _ ranges: [NSValue],
        affinity: NSSelectionAffinity,
        stillSelecting: Bool
    ) {
        if !isUpdatingColumnSelection {
            columnRanges = []
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    }

    /// Recorded ranges describe the text they were measured in. Paste, undo, and transforms
    /// change it, after which the ranges could point past the end.
    override func didChangeText() {
        columnRanges = []
        super.didChangeText()
    }

    private func refreshColumnRanges(from anchor: NSPoint, to current: NSPoint) {
        let ns = string as NSString
        let lineMap = LineMap(string: ns)
        // Past the end of a line this returns the position before its line break, CRLF included.
        let aLC = lineMap.lineAndColumn(for: characterIndexForInsertion(at: anchor))
        let cLC = lineMap.lineAndColumn(for: characterIndexForInsertion(at: current))
        let sel = ColumnSelection(
            startLine: min(aLC.line, cLC.line),
            endLine: max(aLC.line, cLC.line),
            startCol: min(aLC.col, cLC.col),
            endCol: max(aLC.col, cLC.col)
        )
        let ranges = sel.ranges(in: ns, lineMap: lineMap)
        guard !ranges.isEmpty else { return }

        isUpdatingColumnSelection = true
        defer { isUpdatingColumnSelection = false }
        columnRanges = ranges
        selectedRanges = ranges.map { NSValue(range: $0) }
    }

    override func copy(_ sender: Any?) {
        guard hasColumnText else {
            super.copy(sender)
            return
        }
        let text = copyColumnRanges(columnRanges, from: string as NSString)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func cut(_ sender: Any?) {
        guard hasColumnText else {
            super.cut(sender)
            return
        }
        copy(sender)
        deleteColumnRanges()
    }

    private enum KeyCode {
        static let backspace: UInt16 = 51
        static let forwardDelete: UInt16 = 117
        static let escape: UInt16 = 53
        static let arrowUp: UInt16 = 126
        static let arrowDown: UInt16 = 125
    }

    override func keyDown(with event: NSEvent) {
        // Arrow key events carry more flags than the modifiers the user holds down.
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])

        // Cmd+Shift+D → duplicate current line
        if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "d" {
            duplicateLine()
            return
        }

        // Option+Up / Option+Down → move line (outside column-select mode)
        if flags == .option, !isColumnSelecting {
            switch event.keyCode {
            case KeyCode.arrowUp:
                moveLineUp()
                return
            case KeyCode.arrowDown:
                moveLineDown()
                return
            default:
                break
            }
        }

        guard isColumnSelecting else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case KeyCode.backspace, KeyCode.forwardDelete:
            guard hasColumnText else {
                // A zero-width column has nothing to delete, so the key acts on the caret.
                exitColumnMode()
                super.keyDown(with: event)
                return
            }
            deleteColumnRanges()
        case KeyCode.escape:
            exitColumnMode()
        default:
            exitColumnMode()
            super.keyDown(with: event)
        }
    }

    // MARK: - Line Operations

    func duplicateLine() {
        apply(LineEditing.duplicate(in: string as NSString, selection: selectedRange()))
    }

    func moveLineUp() {
        apply(LineEditing.moveUp(in: string as NSString, selection: selectedRange()))
    }

    func moveLineDown() {
        apply(LineEditing.moveDown(in: string as NSString, selection: selectedRange()))
    }

    private func apply(_ edit: LineEdit?) {
        guard isEditable, let edit else { return }

        undoManager?.beginUndoGrouping()
        insertText(edit.replacement, replacementRange: edit.range)
        undoManager?.endUndoGrouping()
        setSelectedRange(edit.selection)
        scrollRangeToVisible(edit.selection)
    }

    private func deleteColumnRanges() {
        // The first deletion ends column mode, so work from a copy of the ranges.
        let ranges = columnRanges
        guard isEditable, let first = ranges.first else { return }

        undoManager?.beginUndoGrouping()
        for range in ranges.reversed() where range.length > 0 {
            insertText("", replacementRange: range)
        }
        undoManager?.endUndoGrouping()
        setSelectedRange(NSRange(location: min(first.location, (string as NSString).length), length: 0))
    }

    private func exitColumnMode() {
        guard let first = columnRanges.first else { return }
        setSelectedRange(NSRange(location: min(first.location, (string as NSString).length), length: 0))
    }

    // MARK: - Smart Indentation

    override func insertNewline(_ sender: Any?) {
        guard languageProvider?() != .plainText else {
            super.insertNewline(sender)
            return
        }

        let insertion = "\n" + leadingWhitespaceForCurrentLine()
        insertText(insertion, replacementRange: selectedRange())
    }

    private func leadingWhitespaceForCurrentLine() -> String {
        let source = string as NSString
        let cursorLocation = selectedRange().location
        let safeLocation = min(cursorLocation, source.length)
        let lineRange = source.lineRange(for: NSRange(location: safeLocation, length: 0))
        var index = lineRange.location
        var indentation = ""

        while index < safeLocation {
            let character = source.character(at: index)
            if character == 32 {
                indentation.append(" ")
            } else if character == 9 {
                indentation.append("\t")
            } else {
                break
            }

            index += 1
        }

        return indentation
    }
}

private final class SimpleSyntaxHighlighter {
    private let maxHighlightedCharacters = 300_000
    /// Longer texts are highlighted only around the visible part.
    static let visibleOnlyThreshold = 80_000

    func apply(
        language: EditorLanguage,
        font: NSFont,
        to textView: NSTextView,
        visibleOnlyWhenLarge: Bool,
        clearsWholeText: Bool
    ) {
        guard let storage = textView.textStorage else {
            return
        }

        let text = textView.string
        let fullRange = NSRange(location: 0, length: (text as NSString).length)
        let defaultAttributes = textView.defaultEditorTypingAttributes(for: font)

        if visibleOnlyWhenLarge && fullRange.length > Self.visibleOnlyThreshold {
            let visibleRange = textView.visibleCharacterRangeWithContext()
            storage.beginEditing()
            storage.setAttributes(defaultAttributes, range: clearsWholeText ? fullRange : visibleRange)
            if visibleRange.length <= maxHighlightedCharacters {
                let visibleText = (text as NSString).substring(with: visibleRange)
                let partialStorage = NSTextStorage(string: visibleText, attributes: defaultAttributes)
                highlight(language: language, text: visibleText, storage: partialStorage)
                partialStorage.enumerateAttributes(
                    in: NSRange(location: 0, length: partialStorage.length)
                ) { attributes, range, _ in
                    let shiftedRange = NSRange(
                        location: visibleRange.location + range.location,
                        length: range.length
                    )
                    storage.setAttributes(attributes, range: shiftedRange)
                }
            }
            storage.endEditing()
            textView.typingAttributes = defaultAttributes
            return
        }

        storage.beginEditing()
        storage.setAttributes(defaultAttributes, range: fullRange)

        if fullRange.length <= maxHighlightedCharacters {
            highlight(language: language, text: text, storage: storage)
        }

        storage.endEditing()
        textView.typingAttributes = defaultAttributes
    }

    private func highlight(language: EditorLanguage, text: String, storage: NSTextStorage) {
        switch language {
        case .plainText:
            return
        case .json:
            highlightJSON(text: text, storage: storage)
        case .html:
            highlightHTML(text: text, storage: storage)
        case .xml:
            highlightXML(text: text, storage: storage)
        case .sql:
            highlightSQL(text: text, storage: storage)
        case .css:
            highlightCSS(text: text, storage: storage)
        case .yaml:
            highlightYAML(text: text, storage: storage)
        case .markdown:
            highlightMarkdown(text: text, storage: storage)
        case .java:
            highlightJava(text: text, storage: storage)
        case .javascript, .c, .cSharp, .cPlusPlus, .swift, .python, .shell:
            highlightCode(definition: codeDefinition(for: language), text: text, storage: storage)
        }
    }

    private func highlightJSON(text: String, storage: NSTextStorage) {
        add(pattern: #""(?:\\.|[^"\\])*""#, color: .systemBlue, text: text, storage: storage)
        add(pattern: #"(?<![\w.])-?\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#, color: .systemGreen, text: text, storage: storage)
        addBold(pattern: #"\b(?:true|false|null)\b"#, color: .systemBlue, text: text, storage: storage)
        add(pattern: #""(?:\\.|[^"\\])*"(?=\s*:)"#, color: .systemRed, text: text, storage: storage)
    }

    private func highlightHTML(text: String, storage: NSTextStorage) {
        let commentRanges = highlightMarkupBase(text: text, storage: storage)
        let scriptStyleRanges = addAndReturnRanges(
            pattern: #"(?is)<(script|style)\b[^>]*>[\s\S]*?</\1>"#,
            color: .systemOrange,
            text: text,
            storage: storage,
            excludedRanges: commentRanges
        )
        let protectedRanges = commentRanges + scriptStyleRanges
        highlightMarkupTokens(text: text, storage: storage, protectedRanges: protectedRanges)
        add(pattern: #"&[A-Za-z0-9#]+;"#, color: .systemTeal, text: text, storage: storage, excludedRanges: protectedRanges)
    }

    private func highlightXML(text: String, storage: NSTextStorage) {
        let commentRanges = highlightMarkupBase(text: text, storage: storage)
        let protectedRanges = commentRanges
            + addAndReturnRanges(pattern: #"<!\[CDATA\[[\s\S]*?\]\]>"#, color: .secondaryLabelColor, text: text, storage: storage, excludedRanges: commentRanges)
        highlightMarkupTokens(text: text, storage: storage, protectedRanges: protectedRanges)
        add(pattern: #"&[A-Za-z0-9#]+;"#, color: .systemTeal, text: text, storage: storage, excludedRanges: protectedRanges)
    }

    private func highlightMarkupBase(text: String, storage: NSTextStorage) -> [NSRange] {
        addAndReturnRanges(pattern: #"<!--[\s\S]*?-->"#, color: .secondaryLabelColor, text: text, storage: storage)
            + addAndReturnRanges(pattern: #"<!(?:DOCTYPE|doctype)\b[^>]*>"#, color: .secondaryLabelColor, text: text, storage: storage)
            + addAndReturnRanges(pattern: #"<\?[\s\S]*?\?>"#, color: .secondaryLabelColor, text: text, storage: storage)
    }

    private func highlightMarkupTokens(text: String, storage: NSTextStorage, protectedRanges: [NSRange]) {
        let stringRanges = addAndReturnRanges(
            pattern: #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#,
            color: .systemGreen,
            text: text,
            storage: storage,
            excludedRanges: protectedRanges
        )
        let excludedRanges = protectedRanges + stringRanges

        add(pattern: #"</?[A-Za-z_:][A-Za-z0-9:._-]*"#, color: .systemBlue, text: text, storage: storage, excludedRanges: excludedRanges)
        add(pattern: #"/?>"#, color: .systemBlue, text: text, storage: storage, excludedRanges: excludedRanges)
        add(pattern: #"\s[A-Za-z_:][A-Za-z0-9:._-]*(?=\s*=)"#, color: .systemPurple, text: text, storage: storage, excludedRanges: excludedRanges)
        add(pattern: #"(?<=\=)\s*(?:true|false|null|\d+(?:\.\d+)?)\b"#, color: .systemOrange, text: text, storage: storage, excludedRanges: excludedRanges)
    }

    private func highlightSQL(text: String, storage: NSTextStorage) {
        for token in SQLSyntaxTokenizer.tokens(in: text) {
            storage.addAttribute(.foregroundColor, value: sqlColor(for: token.kind), range: token.range)
        }
    }

    private func sqlColor(for kind: SQLTokenKind) -> NSColor {
        switch kind {
        case .keyword:
            return .systemBlue
        case .function:
            return .systemTeal
        case .type:
            return .systemPurple
        case .string:
            return .systemGreen
        case .number:
            return .systemOrange
        case .comment:
            return .secondaryLabelColor
        case .operatorToken, .punctuation:
            return .secondaryLabelColor
        case .identifier:
            return .systemPurple
        }
    }

    private func highlightCSS(text: String, storage: NSTextStorage) {
        let commentRanges = addAndReturnRanges(
            pattern: #"/\*[\s\S]*?\*/"#,
            color: .secondaryLabelColor,
            text: text,
            storage: storage
        )
        let stringRanges = addAndReturnRanges(
            pattern: #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#,
            color: .systemGreen,
            text: text,
            storage: storage,
            excludedRanges: commentRanges
        )
        let protectedRanges = commentRanges + stringRanges

        add(pattern: #"@[A-Za-z-]+\b"#, color: .systemTeal, text: text, storage: storage, excludedRanges: protectedRanges)
        add(pattern: #"(?:^|[{};,]\s*)(?:[.#]?[A-Za-z_][A-Za-z0-9_-]*|[A-Za-z_][A-Za-z0-9_-]*\[[^\]]+\]|[A-Za-z_][A-Za-z0-9_-]*:[A-Za-z-]+)(?=[^{]*\{)"#, color: .systemPurple, text: text, storage: storage, excludedRanges: protectedRanges)
        add(pattern: #"#[A-Fa-f0-9]{3,8}\b"#, color: .systemPurple, text: text, storage: storage, excludedRanges: protectedRanges)
        add(pattern: #"[A-Za-z-]+(?=\s*:)"#, color: .systemBlue, text: text, storage: storage, excludedRanges: protectedRanges)
        add(pattern: #"(?<=:\s)[^;{}\n]+(?=;|\})"#, color: .systemOrange, text: text, storage: storage, excludedRanges: protectedRanges)
        add(pattern: #"(?<![\w.])-?\b\d+(?:\.\d+)?(?:px|em|rem|vh|vw|%|s|ms|deg|fr)?\b"#, color: .systemOrange, text: text, storage: storage, excludedRanges: protectedRanges)
    }

    private func highlightYAML(text: String, storage: NSTextStorage) {
        let commentRanges = addAndReturnRanges(pattern: #"#.*$"#, color: .secondaryLabelColor, text: text, storage: storage, options: [.anchorsMatchLines])
        let stringRanges = addAndReturnRanges(
            pattern: #""(?:\\.|[^"\\])*"|'(?:''|[^'])*'"#,
            color: .systemGreen,
            text: text,
            storage: storage,
            excludedRanges: commentRanges
        )
        let protectedRanges = commentRanges + stringRanges

        add(pattern: #"(?m)^\s*[-?]?\s*[A-Za-z0-9_.-]+\s*:"#, color: .systemBlue, text: text, storage: storage, excludedRanges: protectedRanges)
        add(pattern: #"(?m)^\s*---|\.\.\.\s*$"#, color: .secondaryLabelColor, text: text, storage: storage, excludedRanges: protectedRanges)
        add(pattern: #"(?<![\w.])(?:true|false|null|yes|no|on|off)\b"#, color: .systemTeal, text: text, storage: storage, options: [.caseInsensitive], excludedRanges: protectedRanges)
        add(pattern: #"(?<![\w.])-?\b\d+(?:\.\d+)?\b"#, color: .systemOrange, text: text, storage: storage, excludedRanges: protectedRanges)
        add(pattern: #"(?m)^\s*-\s"#, color: .systemPurple, text: text, storage: storage, excludedRanges: protectedRanges)
        add(pattern: #"[&*][A-Za-z0-9_-]+\b|![A-Za-z0-9!/_-]+\b"#, color: .systemPurple, text: text, storage: storage, excludedRanges: protectedRanges)
    }

    private func highlightMarkdown(text: String, storage: NSTextStorage) {
        let fencedCodeRanges = addAndReturnRanges(pattern: #"(?ms)^```[\s\S]*?^```"#, color: .secondaryLabelColor, text: text, storage: storage)
        let inlineCodeRanges = addAndReturnRanges(pattern: #"`[^`\n]+`"#, color: .systemPurple, text: text, storage: storage, excludedRanges: fencedCodeRanges)
        let protectedRanges = fencedCodeRanges + inlineCodeRanges

        addBold(pattern: #"(?m)^\s{0,3}#{1,6}\s.*$"#, color: .systemBlue, text: text, storage: storage, options: [.anchorsMatchLines], excludedRanges: protectedRanges)
        add(pattern: #"(?m)^\s{0,3}(?:[-*+]|\d+\.)\s+"#, color: .systemPurple, text: text, storage: storage, excludedRanges: protectedRanges)
        add(pattern: #"(?m)^\s{0,3}>\s?.*$"#, color: .secondaryLabelColor, text: text, storage: storage, options: [.anchorsMatchLines], excludedRanges: protectedRanges)
        add(pattern: #"\[[^\]\n]+\]\([^) \n]+(?:\s+"[^"]*")?\)"#, color: .systemTeal, text: text, storage: storage, excludedRanges: protectedRanges)
        add(pattern: #"https?://[^\s)]+|mailto:[^\s)]+"#, color: .systemTeal, text: text, storage: storage, excludedRanges: protectedRanges)
        add(pattern: #"(?<!\*)\*\*[^*\n]+\*\*(?!\*)|__[^_\n]+__"#, color: .systemBlue, text: text, storage: storage, excludedRanges: protectedRanges)
        add(pattern: #"(?<!\*)\*[^*\n]+\*(?!\*)|_[^_\n]+_"#, color: .systemGreen, text: text, storage: storage, excludedRanges: protectedRanges)
    }

    private func highlightJava(text: String, storage: NSTextStorage) {
        let commentRanges = addAndReturnRanges(
            pattern: #"/\*[\s\S]*?\*/"#,
            color: .secondaryLabelColor,
            text: text,
            storage: storage
        ) + addAndReturnRanges(
            pattern: #"//.*$"#,
            color: .secondaryLabelColor,
            text: text,
            storage: storage,
            options: [.anchorsMatchLines]
        )

        let stringRanges = addAndReturnRanges(
            pattern: #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])'"#,
            color: .systemGreen,
            text: text,
            storage: storage,
            excludedRanges: commentRanges
        )
        let protectedRanges = commentRanges + stringRanges

        add(
            pattern: #"@\b(?:Override|Deprecated|SuppressWarnings|FunctionalInterface)\b"#,
            color: .systemTeal,
            text: text,
            storage: storage,
            excludedRanges: protectedRanges
        )
        addKeywordPattern(
            javaKeywords,
            color: .systemBlue,
            text: text,
            storage: storage,
            excludedRanges: protectedRanges
        )
        addKeywordPattern(
            javaBuiltinTypes,
            color: .systemPurple,
            text: text,
            storage: storage,
            excludedRanges: protectedRanges
        )
        add(
            pattern: #"(?<![\w.])(?:0[xX][0-9A-Fa-f_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d[\d_]*)?[fFdDlL]?)(?![\w.])"#,
            color: .systemOrange,
            text: text,
            storage: storage,
            excludedRanges: protectedRanges
        )
    }

    private var javaKeywords: [String] {
        [
            "abstract", "assert", "boolean", "break", "byte", "case", "catch", "char", "class", "const",
            "continue", "default", "do", "double", "else", "enum", "extends", "final", "finally", "float",
            "for", "goto", "if", "implements", "import", "instanceof", "int", "interface", "long", "native",
            "new", "package", "private", "protected", "public", "return", "short", "static", "strictfp",
            "super", "switch", "synchronized", "this", "throw", "throws", "transient", "try", "void",
            "volatile", "while", "var", "record", "sealed", "permits", "non-sealed", "yield", "true",
            "false", "null"
        ]
    }

    private var javaBuiltinTypes: [String] {
        [
            "String", "Object", "Integer", "Long", "Double", "Float", "Boolean", "Character", "Byte",
            "Short", "System", "Math", "List", "ArrayList", "Map", "HashMap", "Set", "HashSet",
            "Optional", "Date", "LocalDate", "LocalDateTime", "BigDecimal", "BigInteger", "Exception",
            "RuntimeException"
        ]
    }

    private struct CodeHighlightDefinition {
        let keywords: [String]
        let builtins: [String]
        let annotations: [String]
        let lineCommentPattern: String?
        let blockCommentPattern: String?
        let stringPattern: String
        let numberPattern: String
    }

    private func highlightCode(definition: CodeHighlightDefinition, text: String, storage: NSTextStorage) {
        var commentRanges: [NSRange] = []
        if let blockCommentPattern = definition.blockCommentPattern {
            commentRanges += addAndReturnRanges(
                pattern: blockCommentPattern,
                color: .secondaryLabelColor,
                text: text,
                storage: storage
            )
        }
        if let lineCommentPattern = definition.lineCommentPattern {
            commentRanges += addAndReturnRanges(
                pattern: lineCommentPattern,
                color: .secondaryLabelColor,
                text: text,
                storage: storage,
                options: [.anchorsMatchLines]
            )
        }

        let stringRanges = addAndReturnRanges(
            pattern: definition.stringPattern,
            color: .systemGreen,
            text: text,
            storage: storage,
            excludedRanges: commentRanges
        )
        let protectedRanges = commentRanges + stringRanges

        addKeywordPattern(definition.keywords, color: .systemBlue, text: text, storage: storage, excludedRanges: protectedRanges)
        addKeywordPattern(definition.builtins, color: .systemPurple, text: text, storage: storage, excludedRanges: protectedRanges)
        addKeywordPattern(definition.annotations, color: .systemTeal, text: text, storage: storage, excludedRanges: protectedRanges)
        add(pattern: definition.numberPattern, color: .systemOrange, text: text, storage: storage, excludedRanges: protectedRanges)
    }

    private func codeDefinition(for language: EditorLanguage) -> CodeHighlightDefinition {
        switch language {
        case .c:
            return CodeHighlightDefinition(
                keywords: [
                    "auto", "break", "case", "char", "const", "continue", "default", "do", "double",
                    "else", "enum", "extern", "float", "for", "goto", "if", "inline", "int", "long",
                    "register", "restrict", "return", "short", "signed", "sizeof", "static", "struct",
                    "switch", "typedef", "union", "unsigned", "void", "volatile", "while",
                    "NULL", "true", "false"
                ],
                builtins: [
                    "size_t", "ptrdiff_t", "int8_t", "int16_t", "int32_t", "int64_t",
                    "uint8_t", "uint16_t", "uint32_t", "uint64_t", "FILE", "stdin", "stdout", "stderr",
                    "printf", "fprintf", "sprintf", "scanf", "fopen", "fclose", "fread", "fwrite",
                    "malloc", "calloc", "realloc", "free", "memcpy", "memset", "strlen", "strcmp",
                    "strcpy", "strcat", "exit", "abort"
                ],
                annotations: [],
                lineCommentPattern: #"//.*$"#,
                blockCommentPattern: #"/\*[\s\S]*?\*/"#,
                stringPattern: #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#,
                numberPattern: #"(?<![\w.])(?:0[xX][0-9A-Fa-f_]+|0[bB][01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d[\d_]*)?[fFlLuU]*)(?![\w.])"#
            )
        case .javascript:
            return CodeHighlightDefinition(
                keywords: [
                    "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger",
                    "default", "delete", "do", "else", "export", "extends", "finally", "for", "from",
                    "function", "if", "import", "in", "instanceof", "let", "new", "of", "return", "static",
                    "super", "switch", "this", "throw", "try", "typeof", "var", "void", "while", "with",
                    "yield", "true", "false", "null", "undefined"
                ],
                builtins: [
                    "Array", "Object", "String", "Number", "Boolean", "BigInt", "Symbol", "Date", "Math",
                    "JSON", "Promise", "Map", "Set", "WeakMap", "WeakSet", "Error", "RegExp", "console",
                    "window", "document", "localStorage", "fetch", "URL", "Intl"
                ],
                annotations: [],
                lineCommentPattern: #"//.*$"#,
                blockCommentPattern: #"/\*[\s\S]*?\*/"#,
                stringPattern: #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`"#,
                numberPattern: #"(?<![\w.])(?:0[xX][0-9A-Fa-f_]+|0[bB][01_]+|0[oO][0-7_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d[\d_]*)?n?)(?![\w.])"#
            )
        case .cSharp:
            return CodeHighlightDefinition(
                keywords: [
                    "abstract", "as", "base", "bool", "break", "byte", "case", "catch", "char", "checked",
                    "class", "const", "continue", "decimal", "default", "delegate", "do", "double", "else",
                    "enum", "event", "explicit", "extern", "false", "finally", "fixed", "float", "for",
                    "foreach", "goto", "if", "implicit", "in", "int", "interface", "internal", "is", "lock",
                    "long", "namespace", "new", "null", "object", "operator", "out", "override", "params",
                    "private", "protected", "public", "readonly", "record", "ref", "return", "sbyte",
                    "sealed", "short", "sizeof", "stackalloc", "static", "string", "struct", "switch",
                    "this", "throw", "true", "try", "typeof", "uint", "ulong", "unchecked", "unsafe",
                    "ushort", "using", "var", "virtual", "void", "volatile", "while", "async", "await",
                    "yield"
                ],
                builtins: [
                    "String", "Object", "Int32", "Int64", "Double", "Single", "Boolean", "Char", "Byte",
                    "Decimal", "DateTime", "Guid", "Console", "Math", "List", "Dictionary", "HashSet",
                    "IEnumerable", "Task", "Exception", "ArgumentException", "InvalidOperationException"
                ],
                annotations: [],
                lineCommentPattern: #"//.*$"#,
                blockCommentPattern: #"/\*[\s\S]*?\*/"#,
                stringPattern: #"@?"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])'"#,
                numberPattern: #"(?<![\w.])(?:0[xX][0-9A-Fa-f_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d[\d_]*)?[fFdDmMlLuU]?)(?![\w.])"#
            )
        case .cPlusPlus:
            return CodeHighlightDefinition(
                keywords: [
                    "alignas", "alignof", "and", "asm", "auto", "bitand", "bitor", "bool", "break", "case",
                    "catch", "char", "char8_t", "char16_t", "char32_t", "class", "compl", "concept",
                    "const", "consteval", "constexpr", "constinit", "const_cast", "continue", "co_await",
                    "co_return", "co_yield", "decltype", "default", "delete", "do", "double", "dynamic_cast",
                    "else", "enum", "explicit", "export", "extern", "false", "float", "for", "friend",
                    "goto", "if", "inline", "int", "long", "mutable", "namespace", "new", "noexcept",
                    "not", "nullptr", "operator", "or", "private", "protected", "public", "register",
                    "reinterpret_cast", "requires", "return", "short", "signed", "sizeof", "static",
                    "static_assert", "static_cast", "struct", "switch", "template", "this", "thread_local",
                    "throw", "true", "try", "typedef", "typeid", "typename", "union", "unsigned", "using",
                    "virtual", "void", "volatile", "wchar_t", "while"
                ],
                builtins: [
                    "std", "string", "wstring", "vector", "map", "unordered_map", "set", "unordered_set",
                    "optional", "variant", "tuple", "array", "unique_ptr", "shared_ptr", "weak_ptr",
                    "size_t", "uint8_t", "uint16_t", "uint32_t", "uint64_t", "int8_t", "int16_t",
                    "int32_t", "int64_t", "cout", "cin", "cerr", "endl", "exception", "runtime_error"
                ],
                annotations: [],
                lineCommentPattern: #"//.*$"#,
                blockCommentPattern: #"/\*[\s\S]*?\*/"#,
                stringPattern: #"R"\([^)]*\)[^"]*"|u8?"(?:\\.|[^"\\])*"|U"(?:\\.|[^"\\])*"|L"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#,
                numberPattern: #"(?<![\w.])(?:0[xX][0-9A-Fa-f_]+|0[bB][01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d[\d_]*)?[fFlLuU]*)(?![\w.])"#
            )
        case .swift:
            return CodeHighlightDefinition(
                keywords: [
                    "associatedtype", "break", "case", "catch", "class", "continue", "default", "defer",
                    "deinit", "do", "else", "enum", "extension", "fallthrough", "false", "fileprivate",
                    "for", "func", "guard", "if", "import", "in", "init", "inout", "internal", "is",
                    "let", "nil", "open", "operator", "private", "protocol", "public", "repeat", "return",
                    "rethrows", "self", "Self", "static", "struct", "subscript", "super", "switch",
                    "throw", "throws", "true", "try", "typealias", "var", "where", "while", "async", "await"
                ],
                builtins: [
                    "String", "Int", "Double", "Float", "Bool", "Character", "Array", "Dictionary", "Set",
                    "Optional", "Result", "URL", "Date", "UUID", "Data", "Error", "Any", "AnyObject",
                    "Never", "Void", "Task", "MainActor"
                ],
                annotations: [
                    "@available", "@discardableResult", "@escaping", "@MainActor", "@Published", "@State",
                    "@Binding", "@ObservedObject", "@StateObject", "@Environment", "@ViewBuilder"
                ],
                lineCommentPattern: #"//.*$"#,
                blockCommentPattern: #"/\*[\s\S]*?\*/"#,
                stringPattern: ##"#{0,3}"""[\s\S]*?"""#{0,3}|#{0,3}"(?:\\.|[^"\\])*"#{0,3}|'(?:\\.|[^'\\])*'"##,
                numberPattern: #"(?<![\w.])(?:0[xX][0-9A-Fa-f_]+|0[bB][01_]+|0[oO][0-7_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d[\d_]*)?)(?![\w.])"#
            )
        case .python:
            return CodeHighlightDefinition(
                keywords: [
                    "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class",
                    "continue", "def", "del", "elif", "else", "except", "finally", "for", "from", "global",
                    "if", "import", "in", "is", "lambda", "nonlocal", "not", "or", "pass", "raise",
                    "return", "try", "while", "with", "yield", "match", "case"
                ],
                builtins: [
                    "str", "int", "float", "bool", "list", "dict", "set", "tuple", "object", "Exception",
                    "ValueError", "TypeError", "RuntimeError", "print", "len", "range", "enumerate", "zip",
                    "map", "filter", "sum", "min", "max", "open", "super", "self", "dataclass", "Path"
                ],
                annotations: [
                    "@staticmethod", "@classmethod", "@property", "@dataclass", "@abstractmethod", "@pytest"
                ],
                lineCommentPattern: #"#.*$"#,
                blockCommentPattern: nil,
                stringPattern: #"(?i)(?:r|u|b|f|fr|rf)?"""[\s\S]*?"""|(?:r|u|b|f|fr|rf)?'''[\s\S]*?'''|(?:r|u|b|f|fr|rf)?"(?:\\.|[^"\\])*"|(?:r|u|b|f|fr|rf)?'(?:\\.|[^'\\])*'"#,
                numberPattern: #"(?<![\w.])(?:0[xX][0-9A-Fa-f_]+|0[bB][01_]+|0[oO][0-7_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d[\d_]*)?j?)(?![\w.])"#
            )
        case .shell:
            return CodeHighlightDefinition(
                keywords: [
                    "if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case",
                    "esac", "function", "select", "in", "time", "coproc", "return", "break", "continue",
                    "true", "false"
                ],
                builtins: [
                    "echo", "printf", "read", "cd", "pwd", "export", "unset", "local", "declare", "typeset",
                    "source", "alias", "unalias", "test", "eval", "exec", "trap", "shift", "getopts",
                    "set", "exit", "mkdir", "rm", "cp", "mv", "grep", "sed", "awk", "find", "xargs"
                ],
                annotations: [],
                lineCommentPattern: #"#.*$"#,
                blockCommentPattern: nil,
                stringPattern: #""(?:\\.|[^"\\])*"|'[^']*'|`[^`]*`"#,
                numberPattern: #"(?<![\w.])\d+(?![\w.])"#
            )
        default:
            return CodeHighlightDefinition(
                keywords: [],
                builtins: [],
                annotations: [],
                lineCommentPattern: nil,
                blockCommentPattern: nil,
                stringPattern: #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#,
                numberPattern: #"(?!)"#
            )
        }
    }

    private func addKeywordPattern(
        _ keywords: [String],
        color: NSColor,
        text: String,
        storage: NSTextStorage,
        excludedRanges: [NSRange] = []
    ) {
        guard !keywords.isEmpty else {
            return
        }

        let escaped = keywords
            .sorted { $0.count > $1.count }
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: "|")
        add(
            pattern: "(?<![A-Za-z0-9_-])(?:\(escaped))(?![A-Za-z0-9_-])",
            color: color,
            text: text,
            storage: storage,
            excludedRanges: excludedRanges
        )
    }

    private func add(
        pattern: String,
        color: NSColor,
        text: String,
        storage: NSTextStorage,
        options: NSRegularExpression.Options = [],
        excludedRanges: [NSRange] = []
    ) {
        _ = addAndReturnRanges(
            pattern: pattern,
            color: color,
            text: text,
            storage: storage,
            options: options,
            excludedRanges: excludedRanges
        )
    }

    private func addAndReturnRanges(
        pattern: String,
        color: NSColor,
        text: String,
        storage: NSTextStorage,
        options: NSRegularExpression.Options = [],
        excludedRanges: [NSRange] = []
    ) -> [NSRange] {
        do {
            let regex = try NSRegularExpression(pattern: pattern, options: options)
            let range = NSRange(location: 0, length: (text as NSString).length)
            var appliedRanges: [NSRange] = []
            var covered = CoveredRanges(excludedRanges)
            for match in regex.matches(in: text, range: range) {
                guard !covered.intersects(match.range) else {
                    continue
                }

                storage.addAttribute(.foregroundColor, value: color, range: match.range)
                appliedRanges.append(match.range)
            }

            return appliedRanges
        } catch {
            return []
        }
    }

    private func addBold(
        pattern: String,
        color: NSColor,
        text: String,
        storage: NSTextStorage,
        options: NSRegularExpression.Options = [],
        excludedRanges: [NSRange] = []
    ) {
        guard storage.length > 0 else { return }

        do {
            let regex = try NSRegularExpression(pattern: pattern, options: options)
            let range = NSRange(location: 0, length: (text as NSString).length)
            let baseSize = (storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize
            let font = EditorFont.monospaced(ofSize: baseSize ?? NSFont.systemFontSize, weight: .bold)
            var covered = CoveredRanges(excludedRanges)
            for match in regex.matches(in: text, range: range) {
                guard !covered.intersects(match.range) else {
                    continue
                }

                storage.addAttributes([
                    .foregroundColor: color,
                    .font: font
                ], range: match.range)
            }
        } catch {}
    }

    /// Character positions covered by a list of ranges. Matches arrive in order, so testing them
    /// needs one pass over both lists instead of comparing every match with every range.
    private struct CoveredRanges {
        private let ranges: [NSRange]
        private var next = 0

        init(_ ranges: [NSRange]) {
            var merged: [NSRange] = []
            for range in ranges.sorted(by: { $0.location < $1.location }) where range.length > 0 {
                if let last = merged.last, range.location <= NSMaxRange(last) {
                    merged[merged.count - 1] = NSUnionRange(last, range)
                } else {
                    merged.append(range)
                }
            }
            self.ranges = merged
        }

        /// Call with ranges in ascending order.
        mutating func intersects(_ range: NSRange) -> Bool {
            while next < ranges.count, NSMaxRange(ranges[next]) <= range.location {
                next += 1
            }
            return next < ranges.count && NSIntersectionRange(range, ranges[next]).length > 0
        }
    }
}
