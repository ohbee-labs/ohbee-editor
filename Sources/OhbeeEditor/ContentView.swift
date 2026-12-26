import SwiftUI
import AppKit
import UniformTypeIdentifiers
import OhbeeEditorCore

struct ContentView: View {
    @ObservedObject var store: EditorStore
    @Binding var isSearchVisible: Bool
    @Binding var searchFocusRequest: Int
    @Binding var isSafeShareReviewVisible: Bool
    @Binding var isCommandPaletteVisible: Bool
    @Binding var isCompareVisible: Bool
    @Binding var requestedLineFilter: LineFilterMode?
    @AppStorage("ohbee.lineNumbers") private var showLineNumbers = true
    @AppStorage("ohbee.wordWrap") private var wordWrap = true
    @Environment(\.colorScheme) private var colorScheme
    @State private var showDocInfo = false
    @State private var showWordFrequency = false
    @State private var wordFrequencySnapshot: [WordFrequencyEntry] = []
    @State private var showReportIssue = false
    @State private var safeShareRequest: SafeShareRequest?
    @State private var draggingDocumentID: EditorDocument.ID?
    @State private var lineFilterRequest: LineFilterRequest?

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()
            if isSearchVisible {
                searchBar
                Divider()
            }
            editorArea
            statusBar
        }
        .overlay(alignment: .top) {
            if isCommandPaletteVisible {
                CommandPaletteView(
                    actions: paletteActions,
                    onClose: closeCommandPalette
                )
                .padding(.top, 56)
            }
        }
        .onAppear {
            store.commitPendingInput = { EditorTextOperationCenter.shared.commitPendingInput() }
            activateAppWindow()
        }
        .onChange(of: store.documents.map(\.id)) { ids in
            EditorViewCache.shared.retainOnly(Set(ids))
        }
        .onChange(of: isSafeShareReviewVisible) { visible in
            if visible {
                isSafeShareReviewVisible = false
                presentSafeShareReview()
            }
        }
        .onChange(of: requestedLineFilter) { mode in
            if let mode {
                requestedLineFilter = nil
                presentLineFilter(mode)
            }
        }
        .sheet(item: $safeShareRequest) { request in
            SafeShareReviewView(
                review: request.review,
                onApplyMask: { maskedText in
                    EditorTextOperationCenter.shared.applyTransform(
                        named: "Safe Share Mask",
                        to: request.target,
                        store: store
                    ) { _ in
                        .success(text: maskedText, summary: "Applied Safe Share mask.")
                    }
                    safeShareRequest = nil
                },
                onShow: { finding in
                    safeShareRequest = nil
                    EditorTextOperationCenter.shared.select(finding.range, in: request.target, store: store)
                },
                onCancel: {
                    safeShareRequest = nil
                }
            )
        }
        .sheet(item: $lineFilterRequest) { request in
            LineFilterSheet(
                request: request,
                onApply: { query in
                    EditorTextOperationCenter.shared.applyTransform(
                        named: request.title,
                        to: request.target,
                        store: store,
                        transform: request.mode.transform(query: query)
                    )
                }
            )
        }
        .background(
            TabKeyboardShortcutView(
                onClose: closeSelectedTabWithWarning,
                onSelectAdjacent: { forward in
                    isCommandPaletteVisible = false
                    fileCommands.selectAdjacentTab(forward: forward)
                }
            )
        )
        .background(WindowTitleUpdater(title: store.windowTitle))
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            OhbeeLogoImage(size: 24)
                .help("Ohbee Editor")

            ScrollViewReader { tabs in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(store.documents) { document in
                            TabItemView(
                                document: document,
                                isSelected: store.selectedDocumentID == document.id,
                                tooltip: document.isMissingFile
                                    ? "Original file was deleted: \(document.fileURL?.path ?? document.title)"
                                    : document.requiresFileAuthorization
                                        ? "Access required: select the file again to authorize it"
                                    : (document.fileURL?.path ?? document.noteSummary),
                                action: { handleTabTap(document) },
                                closeAction: { closeTabWithWarning(document.id) }
                            )
                            .onDrag {
                                draggingDocumentID = document.id
                                return NSItemProvider(object: document.id.uuidString as NSString)
                            }
                            .onDrop(of: [UTType.text], delegate: TabDropDelegate(
                                documentID: document.id,
                                store: store,
                                draggingDocumentID: $draggingDocumentID
                            ))
                            .contextMenu {
                                Button("Close This Tab") {
                                    closeTabWithWarning(document.id)
                                }

                                Button("Close Other Tabs") {
                                    closeOtherTabsWithWarning(keeping: document.id)
                                }
                                .disabled(store.documents.count <= 1)

                                Button("Close Tabs to the Right") {
                                    closeTabsToRightWithWarning(of: document.id)
                                }
                                .disabled(!hasTabsToRight(of: document.id))

                                Divider()

                                if let fileURL = document.fileURL {
                                    Button("Copy File Path") {
                                        copyToPasteboard(fileURL.path)
                                        store.reportOperationStatus("Copied file path.")
                                    }

                                    Button("Copy File Name") {
                                        copyToPasteboard(fileURL.lastPathComponent)
                                        store.reportOperationStatus("Copied file name.")
                                    }

                                    Divider()
                                }

                                Button("Close All Tabs") {
                                    closeAllTabsWithWarning()
                                }
                            }
                        }

                        NewNoteButton(
                            isEnabled: store.canCreateScratchDocument,
                            action: store.createScratchDocument
                        )
                        .disabled(!store.canCreateScratchDocument)
                        .help(store.canCreateScratchDocument ? "New Note" : "Maximum \(EditorStore.maxDocumentCount) tabs")

                        if !store.canCreateScratchDocument {
                            Text("Max \(EditorStore.maxDocumentCount) tabs")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .onAppear { scrollToSelectedTab(tabs) }
                .onChange(of: store.selectedDocumentID) { _ in scrollToSelectedTab(tabs) }
            }
            .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)

            Button {
                if isSearchVisible {
                    closeSearch()
                } else {
                    isSearchVisible = true
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .accessibilityLabel("Find and Replace")
            }
            .buttonStyle(.borderless)
            .help("Find and Replace")

            Button {
                openFile()
            } label: {
                Image(systemName: "folder")
                    .accessibilityLabel("Open File")
            }
            .buttonStyle(.borderless)
            .help("Open File")

            Button {
                save()
            } label: {
                Image(systemName: "square.and.arrow.down")
                    .accessibilityLabel("Save")
            }
            .buttonStyle(.borderless)
            .disabled(!store.canSaveSelectedDocument)
            .help("Save")

            Button {
                saveAs()
            } label: {
                Image(systemName: "square.and.arrow.down.on.square")
                    .accessibilityLabel("Save As")
            }
            .buttonStyle(.borderless)
            .disabled(!store.canSaveSelectedDocument)
            .help("Save As")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func scrollToSelectedTab(_ tabs: ScrollViewProxy) {
        // A new tab is laid out only after the current update.
        DispatchQueue.main.async {
            if let id = store.selectedDocumentID {
                tabs.scrollTo(id)
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            SearchTextField(text: Binding(
                get: { store.searchOptions.query },
                set: { query in
                    store.updateSearchQuery(query)
                }
            ), focusRequest: searchFocusRequest, onNext: {
                EditorTextOperationCenter.shared.selectAdjacentSearchMatch(forward: true, store: store)
            }, onPrevious: {
                EditorTextOperationCenter.shared.selectAdjacentSearchMatch(forward: false, store: store)
            }, onCancel: closeSearch)
            .frame(minWidth: 90, maxWidth: 180)

            Text(store.searchSummary.displayText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(minWidth: 72, maxWidth: 240, alignment: .leading)
                .help(store.searchSummary.displayText)

            Button {
                EditorTextOperationCenter.shared.selectAdjacentSearchMatch(forward: false, store: store)
            } label: {
                Image(systemName: "chevron.up")
                    .accessibilityLabel("Previous Match")
            }
            .buttonStyle(.borderless)
            .disabled(store.searchSummary.matchCount == 0)

            Button {
                EditorTextOperationCenter.shared.selectAdjacentSearchMatch(forward: true, store: store)
            } label: {
                Image(systemName: "chevron.down")
                    .accessibilityLabel("Next Match")
            }
            .buttonStyle(.borderless)
            .disabled(store.searchSummary.matchCount == 0)

            Divider()
                .frame(height: 18)

            TextField("Replace", text: Binding(
                get: { store.searchOptions.replacement },
                set: store.updateReplacement
            ))
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 90, maxWidth: 180)

            Group {
                Button("Replace") {
                    EditorTextOperationCenter.shared.replaceCurrentSearchMatch(store: store)
                }
                .controlSize(.small)
                .disabled(store.searchSummary.matchCount == 0)

                Button("All") {
                    EditorTextOperationCenter.shared.replaceAllSearchMatches(store: store)
                }
                .controlSize(.small)
                .disabled(store.searchSummary.matchCount == 0)

                Toggle("Regex", isOn: Binding(
                    get: { store.searchOptions.usesRegex },
                    set: { enabled in
                        store.setRegexSearchEnabled(enabled)
                    }
                ))
                .toggleStyle(.checkbox)
                .font(.caption)

                Toggle("Case", isOn: Binding(
                    get: { store.searchOptions.isCaseSensitive },
                    set: { enabled in
                        store.setCaseSensitiveSearchEnabled(enabled)
                    }
                ))
                .toggleStyle(.checkbox)
                .font(.caption)

                Toggle("Word", isOn: Binding(
                    get: { store.searchOptions.isWholeWord },
                    set: { enabled in
                        store.setWholeWordSearchEnabled(enabled)
                    }
                ))
                .toggleStyle(.checkbox)
                .font(.caption)
            }
            .fixedSize()

            Spacer(minLength: 0)

            Button(action: closeSearch) {
                Image(systemName: "xmark")
                    .accessibilityLabel("Close Find and Replace")
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
        .onExitCommand(perform: closeSearch)
        .onChange(of: store.searchSelectionRequest) { _ in
            selectCurrentSearchMatch()
        }
    }

    private func closeSearch() {
        isSearchVisible = false
        EditorTextOperationCenter.shared.focusEditor(for: store)
    }

    @ViewBuilder
    private var editorArea: some View {
        if let document = store.selectedDocument {
            if document.isImageFile {
                ImageViewerView(document: document, store: store)
                    .id(document.id)
            } else {
                ScratchEditorView(
                    document: document,
                    text: store.textBinding(for: document.id),
                    searchOptions: store.searchOptions,
                    currentSearchMatchIndex: isSearchVisible ? store.currentMatchIndex : nil,
                    searchMatchRanges: isSearchVisible ? store.searchMatchRanges : [],
                    onSaveAs: saveAs,
                    onRecover: { recoverText(for: document) },
                    onFileDrop: { urls in
                        for url in urls {
                            store.openDocument(from: url)
                        }
                    }
                )
            }
        } else {
            Text("No Document")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            Menu("Text Tools") {
                TextToolMenu(groups: TextTool.Group.allCases.filter { $0 != .safeShare }, runner: toolRunner)
            }
            .fixedSize()
            .controlSize(.small)
            .font(.caption)

            Menu("Safe Share") {
                TextToolMenu(groups: [.safeShare], runner: toolRunner)
            }
            .fixedSize()
            .controlSize(.small)
            .font(.caption)

            if let statusMessage = store.statusMessage {
                Text(statusMessage)
                    .font(.caption2)
                    .lineLimit(1)
                    .foregroundStyle(statusColor)
                    .help(statusMessage)
            }

            if store.statusCopyText != nil {
                Button("Copy") {
                    EditorTextOperationCenter.shared.copyStatusResult(store: store)
                }
                .controlSize(.small)
                .font(.caption)
                .help("Copy this result")
            }

            Spacer()

            Button {
                EditorTextOperationCenter.shared.copyAllText(store: store)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Copy All Text")
            }
            .buttonStyle(.borderless)
            .help("Copy All Text (⌥⌘C)")
            .disabled(store.selectedDocument?.text.isEmpty ?? true)

            Button {
                wordFrequencySnapshot = WordFrequencyTools.topWords(in: store.selectedDocument?.text ?? "")
                showWordFrequency.toggle()
            } label: {
                Image(systemName: "chart.bar.xaxis")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Word Frequency")
            }
            .buttonStyle(.borderless)
            .help("Word Frequency")
            .popover(isPresented: $showWordFrequency, arrowEdge: .top) {
                WordFrequencyView(entries: wordFrequencySnapshot)
            }

            Button {
                isCompareVisible = true
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Compare Tabs")
            }
            .buttonStyle(.borderless)
            .help("Compare Tabs")
            .disabled(store.documents.count < 2)

            Button {
                showDocInfo.toggle()
            } label: {
                Image(systemName: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Document Info")
            }
            .buttonStyle(.borderless)
            .help("Document Info")
            .popover(isPresented: $showDocInfo, arrowEdge: .top) {
                DocumentInfoView(document: store.selectedDocument, text: store.selectedDocument?.text ?? "")
            }

            Button {
                showReportIssue = true
            } label: {
                Image(systemName: "exclamationmark.bubble")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Report Issue")
            }
            .buttonStyle(.borderless)
            .help("Report Issue")
            .confirmationDialog(
                "Report an Issue",
                isPresented: $showReportIssue,
                titleVisibility: .visible
            ) {
                Button("Email hi@ohbee.link") {
                    openReportEmail()
                }
                Button("Open the GitHub Project") {
                    openReportGitHub()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Help us improve Ohbee Editor. Choose how you'd like to report the issue.")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.bar)
    }

    private var statusColor: Color {
        switch store.statusMessageTone {
        case .neutral:
            return .secondary
        case .success:
            return colorScheme == .dark
                ? Color(red: 0.25, green: 0.78, blue: 0.38)
                : Color(red: 0.0, green: 0.42, blue: 0.12)
        case .warning:
            return colorScheme == .dark
                ? Color(red: 1.0, green: 0.58, blue: 0.22)
                : Color(red: 0.72, green: 0.32, blue: 0.0)
        }
    }

    private func openReportEmail() {
        let subject = "Ohbee Editor Issue Report"
        let encodedSubject = subject.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? subject
        if let url = URL(string: "mailto:hi@ohbee.link?subject=\(encodedSubject)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func openReportGitHub() {
        if let url = URL(string: "https://github.com/ohbee-labs/ohbee-editor") {
            NSWorkspace.shared.open(url)
        }
    }

    private var toolRunner: TextToolRunner {
        TextToolRunner(store: store, filterLines: presentLineFilter, reviewSafeShare: presentSafeShareReview)
    }

    private func closeCommandPalette() {
        isCommandPaletteVisible = false
        EditorTextOperationCenter.shared.focusEditor(for: store)
    }

    private var paletteActions: [CommandPaletteAction] {
        let runner = toolRunner
        let hasText = !(store.selectedDocument?.text.isEmpty ?? true)
        let commands = [
            CommandPaletteAction(title: "New Note", detail: "⌘N", keywords: "scratch tab", isEnabled: store.canCreateScratchDocument, perform: store.createScratchDocument),
            CommandPaletteAction(title: "Open…", detail: "⌘O", keywords: "file", isEnabled: store.canCreateScratchDocument, perform: openFile),
            CommandPaletteAction(title: "Save", detail: "⌘S", keywords: "file", isEnabled: store.canSaveSelectedDocument) { save() },
            CommandPaletteAction(title: "Save As…", detail: "⇧⌘S", keywords: "file", isEnabled: store.canSaveSelectedDocument) { saveAs() },
            CommandPaletteAction(title: "Save All", detail: "⌥⌘S", keywords: "files", perform: fileCommands.saveAll),
            CommandPaletteAction(title: "Close Tab", detail: "⌘W", perform: closeSelectedTabWithWarning),
            CommandPaletteAction(title: "Reopen Closed File", detail: "⇧⌘T", keywords: "tab", isEnabled: store.canReopenClosedFile, perform: store.reopenLastClosedFile),
            CommandPaletteAction(title: "Find and Replace", detail: "⌘F", keywords: "search") {
                isSearchVisible = true
                searchFocusRequest &+= 1
            },
            CommandPaletteAction(title: "Copy All Text", detail: "⌥⌘C", isEnabled: hasText) {
                EditorTextOperationCenter.shared.copyAllText(store: store)
            },
            CommandPaletteAction(title: "Compare Tabs…", detail: "⇧⌘C", keywords: "diff", isEnabled: store.documents.count > 1) {
                isCompareVisible = true
            },
            CommandPaletteAction(title: showLineNumbers ? "Hide Line Numbers" : "Show Line Numbers", detail: "View") {
                showLineNumbers.toggle()
            },
            CommandPaletteAction(title: wordWrap ? "Do Not Wrap Text" : "Wrap Text", detail: "View", keywords: "word lines") {
                wordWrap.toggle()
            }
        ]
        let tools = TextTool.all.map { tool in
            CommandPaletteAction(
                title: tool.title,
                detail: tool.detail,
                keywords: "\(tool.group.rawValue) \(tool.keywords)",
                isEnabled: runner.isEnabled(tool),
                perform: { runner.run(tool) }
            )
        }
        return commands + tools
    }

    private func selectCurrentSearchMatch() {
        DispatchQueue.main.async {
            EditorTextOperationCenter.shared.selectCurrentSearchMatch(store: store)
        }
    }

    private func presentLineFilter(_ mode: LineFilterMode) {
        guard let target = EditorTextOperationCenter.shared.operationTarget(named: mode.title, store: store) else {
            return
        }
        let selected = EditorTextOperationCenter.shared.selectedText(store: store)
        let initialQuery: String
        if let selected, !selected.contains("\n"), !selected.contains("\r"), selected.count <= 80 {
            initialQuery = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            initialQuery = ""
        }
        lineFilterRequest = LineFilterRequest(mode: mode, initialQuery: initialQuery, target: target)
    }

    private func presentSafeShareReview() {
        // An image or an unloaded file has no text; an empty review would read as "all clear".
        guard let target = EditorTextOperationCenter.shared.operationTarget(named: "Safe Share", store: store) else {
            return
        }
        safeShareRequest = SafeShareRequest(target: target, review: SafeShare.review(in: target.text))
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private var fileCommands: EditorFileCommands {
        EditorFileCommands(store: store)
    }

    private func openFile() {
        fileCommands.openFile()
    }

    @discardableResult
    private func save() -> Bool {
        fileCommands.save()
    }

    @discardableResult
    private func saveAs() -> Bool {
        fileCommands.saveAs()
    }

    private func hasTabsToRight(of id: EditorDocument.ID) -> Bool {
        fileCommands.hasTabsToRight(of: id)
    }

    private func closeSelectedTabWithWarning() {
        fileCommands.closeSelectedTab()
    }

    private func handleTabTap(_ document: EditorDocument) {
        if document.requiresFileAuthorization {
            requestFileAuthorization(for: document)
            return
        }
        if document.isMissingFile {
            // The file may be back, for example after its volume was mounted again.
            if let fileURL = document.fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
                store.selectDocument(document.id)
                store.retryLoadingDocument(document.id)
                return
            }
            if MissingFileWarning.confirmRemoval(document) {
                store.discardMissingDocument(document.id)
            }
            return
        }

        store.selectDocument(document.id)
    }

    private func recoverText(for document: EditorDocument) {
        if document.requiresFileAuthorization {
            requestFileAuthorization(for: document)
        } else {
            store.retryLoadingDocument(document.id)
        }
    }

    private func requestFileAuthorization(for document: EditorDocument) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Select \(document.title) to restore access."
        panel.nameFieldStringValue = document.title
        if panel.runModal() == .OK, let url = panel.url {
            if let originalURL = document.fileURL,
               originalURL.standardizedFileURL != url.standardizedFileURL {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Use a different file location?"
                alert.informativeText = "This will relink \(document.title) from \(originalURL.path) to \(url.path). Future saves will write to the selected file."
                alert.addButton(withTitle: "Relink File")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
            store.reauthorizeDocument(document.id, with: url)
            store.selectDocument(document.id)
        }
    }

    private func closeTabWithWarning(_ id: EditorDocument.ID) {
        fileCommands.closeTab(id)
    }

    private func closeOtherTabsWithWarning(keeping id: EditorDocument.ID) {
        fileCommands.closeOtherTabs(keeping: id)
    }

    private func closeTabsToRightWithWarning(of id: EditorDocument.ID) {
        fileCommands.closeTabsToRight(of: id)
    }

    private func closeAllTabsWithWarning() {
        fileCommands.closeAllTabs()
    }
}

private struct ScratchEditorView: View {
    let document: EditorDocument
    @Binding var text: String
    let searchOptions: SearchOptions
    let currentSearchMatchIndex: Int?
    let searchMatchRanges: [NSRange]
    let onSaveAs: () -> Bool
    let onRecover: () -> Void
    let onFileDrop: ([URL]) -> Void
    @AppStorage("ohbee.lineNumbers") private var showLineNumbers = true
    @AppStorage("ohbee.wordWrap") private var wordWrap = true
    @AppStorage("ohbee.fontSize") private var fontSize: Double = 13

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(document.title)
                    .font(.headline)

                if document.isScratch {
                    Text("Note")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if document.isReadOnly {
                    Label("Read-only", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .help("This file cannot be overwritten. Use Save As to write a copy.")

                    Button("Save As") {
                        _ = onSaveAs()
                    }
                    .controlSize(.small)
                    .help("Save this read-only file as a writable copy")
                }

                Text(document.effectiveLanguage.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                loadStatus

                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            HighlightedTextEditor(
                text: $text,
                language: document.effectiveLanguage,
                documentID: document.id,
                showLineNumbers: showLineNumbers,
                wordWrap: wordWrap,
                isLargeFile: document.isLargeFile,
                isReadOnly: document.isReadOnly || document.textUnavailableReason != nil,
                fontSize: CGFloat(fontSize),
                searchOptions: searchOptions,
                currentSearchMatchIndex: currentSearchMatchIndex,
                searchMatchRanges: searchMatchRanges,
                onFileDrop: onFileDrop
            )
                .background(Color(nsColor: .textBackgroundColor))
                .id(document.id)
                .onAppear {
                    activateAppWindow()
                }
        }
    }

    @ViewBuilder
    private var loadStatus: some View {
        switch document.loadState {
        case .loaded:
            EmptyView()
        case .loading:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Loading \(document.title)")
        case .failed:
            Label(loadFailureText, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)

            Button(document.requiresFileAuthorization ? "Restore Access…" : "Try Again", action: onRecover)
                .controlSize(.small)
        }
    }

    private var loadFailureText: String {
        guard document.sessionTextFileName == nil else {
            return "The unsaved text could not be read"
        }
        return document.isMissingFile ? "Original file is missing" : "This file could not be read"
    }
}

func activateAppWindow() {
    DispatchQueue.main.async {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first?.makeKeyAndOrderFront(nil)
    }
}

private struct NewNoteButton: View {
    let isEnabled: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 26, height: 24)
                .foregroundStyle(isEnabled ? .primary : .secondary)
                .background(background)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("New Note")
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
    }

    @ViewBuilder
    private var background: some View {
        if isEnabled && isHovering {
            Color(nsColor: .controlAccentColor)
                .opacity(0.18)
        } else {
            Color.clear
        }
    }
}

private struct TabKeyboardShortcutView: NSViewRepresentable {
    let onClose: () -> Void
    let onSelectAdjacent: (_ forward: Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onClose: onClose, onSelectAdjacent: onSelectAdjacent)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.view = view
        context.coordinator.installMonitor()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onClose = onClose
        context.coordinator.onSelectAdjacent = onSelectAdjacent
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    final class Coordinator {
        var onClose: () -> Void
        var onSelectAdjacent: (_ forward: Bool) -> Void
        weak var view: NSView?
        private var monitor: Any?

        init(onClose: @escaping () -> Void, onSelectAdjacent: @escaping (_ forward: Bool) -> Void) {
            self.onClose = onClose
            self.onSelectAdjacent = onSelectAdjacent
        }

        func installMonitor() {
            guard monitor == nil else {
                return
            }

            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // The monitor sees every key press in the app. While a sheet, alert, or panel is
                // up, closing the tab behind it would pull the document out from under it.
                guard let self,
                      let action = self.action(for: event),
                      let window = self.view?.window,
                      event.window === window,
                      window.attachedSheet == nil,
                      NSApp.modalWindow == nil
                else {
                    return event
                }

                action()
                return nil
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }

            monitor = nil
        }

        private func action(for event: NSEvent) -> (() -> Void)? {
            if Self.isCloseTabShortcut(event) {
                return onClose
            }

            // The text view would take Control-Tab before the menu sees it.
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard event.keyCode == Self.tabKeyCode, modifiers.subtracting(.shift) == .control else {
                return nil
            }

            return { [onSelectAdjacent] in onSelectAdjacent(!modifiers.contains(.shift)) }
        }

        private static let tabKeyCode: UInt16 = 48

        private static func isCloseTabShortcut(_ event: NSEvent) -> Bool {
            guard event.charactersIgnoringModifiers?.lowercased() == "w" else {
                return false
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let hasCloseModifier = flags.contains(.command) || flags.contains(.control)
            let hasExtraModifier = flags.contains(.option) || flags.contains(.shift)

            return hasCloseModifier && !hasExtraModifier
        }
    }
}

private struct TabItemView: View {
    let document: EditorDocument
    let isSelected: Bool
    let tooltip: String
    let action: () -> Void
    let closeAction: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 3) {
                    Text(document.title)
                        .font(.subheadline)
                        .fontWeight(isSelected ? .medium : .regular)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .strikethrough(document.isMissingFile, color: .red)
                        .foregroundStyle(titleColor)

                    if document.isMissingFile || document.requiresFileAuthorization {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 7, weight: .semibold))
                            .foregroundStyle(Color.red)
                    } else if document.isReadOnly {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 7, weight: .semibold))
                            .foregroundStyle(Color.secondary.opacity(isSelected ? 0.8 : 0.5))
                    }
                }
                .padding(.leading, 9)
                .padding(.trailing, 3)
                .padding(.vertical, 5)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityTitle)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)

            Button(action: closeAction) {
                ZStack {
                    if document.isDirty {
                        Circle()
                            .fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.5))
                            .frame(width: 6, height: 6)
                    } else {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    }
                }
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
                .accessibilityLabel("Close \(document.title)")
            }
            .buttonStyle(.plain)
            .padding(.trailing, 6)
        }
        .help(tooltip)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(tabBackground)
        }
        .onHover { isHovering = $0 }
    }

    /// Colors, a dot, and small icons show the state on screen.
    private var accessibilityTitle: String {
        var parts = [document.title]
        if document.isDirty { parts.append("unsaved changes") }
        if document.isMissingFile { parts.append("original file is missing") }
        if document.requiresFileAuthorization { parts.append("access required") }
        if document.isReadOnly { parts.append("read-only") }
        return parts.joined(separator: ", ")
    }

    private var titleColor: Color {
        if document.isMissingFile {
            return .red
        }
        if document.requiresFileAuthorization {
            return .orange
        }
        return isSelected ? Color.primary : Color.secondary
    }

    private var tabBackground: Color {
        if isSelected {
            return Color(nsColor: .controlAccentColor).opacity(0.15)
        } else if isHovering {
            return Color.primary.opacity(0.07)
        }
        return .clear
    }
}

private struct DocumentInfoView: View {
    let document: EditorDocument?
    let text: String

    var body: some View {
        let meta = document?.fileURL.flatMap { EditorFileIO.metadata(for: $0) }
        VStack(alignment: .leading, spacing: 10) {
            Text("Document Info")
                .font(.headline)

            Divider()

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 4) {
                GridRow {
                    Text("Lines").foregroundStyle(.secondary)
                    Text(lineCount.formatted()).monospacedDigit()
                }
                GridRow {
                    Text("Words").foregroundStyle(.secondary)
                    Text(wordCount.formatted()).monospacedDigit()
                }
                GridRow {
                    Text("Characters").foregroundStyle(.secondary)
                    Text(charCount.formatted()).monospacedDigit()
                }
                GridRow {
                    Text("No whitespace").foregroundStyle(.secondary)
                    Text(charNoWhitespace.formatted()).monospacedDigit()
                }
                GridRow { Color.clear.gridCellUnsizedAxes(.vertical).frame(height: 2) }
                GridRow {
                    Text("Language").foregroundStyle(.secondary)
                    Text(language)
                }
                if let byteCount = meta?.byteCount {
                    GridRow {
                        Text("File size").foregroundStyle(.secondary)
                        Text(ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file))
                    }
                }
                if let createdAt = meta?.creationDate {
                    GridRow {
                        Text("Created").foregroundStyle(.secondary)
                        Text(createdAt.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                if let author = meta?.author {
                    GridRow {
                        Text("Author").foregroundStyle(.secondary)
                        Text(author)
                    }
                }
            }
            .font(.callout)
        }
        .padding(14)
        .frame(minWidth: 260)
    }

    private var lineCount: Int {
        text.isEmpty ? 1 : text.components(separatedBy: "\n").count
    }

    private var wordCount: Int {
        text.split { $0.isWhitespace }.count
    }

    private var charCount: Int { text.count }

    private var charNoWhitespace: Int {
        text.filter { !$0.isWhitespace }.count
    }

    private var language: String {
        document?.effectiveLanguage.displayName ?? "Plain Text"
    }
}

private struct SafeShareRequest: Identifiable {
    let id = UUID()
    let target: TextOperationTarget
    let review: SafeShareReview
}

private struct LineFilterRequest: Identifiable {
    let id = UUID()
    let mode: LineFilterMode
    let initialQuery: String
    let target: TextOperationTarget

    var title: String { mode.title }
}

private struct LineFilterSheet: View {
    let request: LineFilterRequest
    let onApply: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @FocusState private var isFocused: Bool

    init(request: LineFilterRequest, onApply: @escaping (String) -> Void) {
        self.request = request
        self.onApply = onApply
        _query = State(initialValue: request.initialQuery)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.title)
                .font(.headline)

            TextField("Text to look for", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(apply)

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                Button("Apply") {
                    apply()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 360)
        .onAppear {
            isFocused = true
        }
    }

    private func apply() {
        onApply(query)
        dismiss()
    }
}

private struct TabDropDelegate: DropDelegate {
    let documentID: EditorDocument.ID
    let store: EditorStore
    @Binding var draggingDocumentID: EditorDocument.ID?

    func dropEntered(info: DropInfo) {
        guard let fromID = draggingDocumentID, fromID != documentID,
              let fromIdx = store.documents.firstIndex(where: { $0.id == fromID }),
              let toIdx = store.documents.firstIndex(where: { $0.id == documentID })
        else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            store.moveDocument(
                from: IndexSet(integer: fromIdx),
                to: toIdx > fromIdx ? toIdx + 1 : toIdx
            )
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingDocumentID = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func validateDrop(info: DropInfo) -> Bool {
        draggingDocumentID != nil && draggingDocumentID != documentID
    }
}

private struct WindowTitleUpdater: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            view.window?.title = title
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            nsView.window?.title = title
        }
    }
}
