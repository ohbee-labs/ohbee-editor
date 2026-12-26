import SwiftUI
import AppKit
import OhbeeEditorCore

@main
struct OhbeeEditorApp: App {
    @NSApplicationDelegateAdaptor(OhbeeEditorAppDelegate.self) private var appDelegate
    @StateObject private var store = EditorStore()
    @State private var isSearchVisible = false
    @State private var searchFocusRequest = 0
    @State private var isAboutVisible = false
    @State private var isHelpVisible = false
    @State private var isCompareVisible = false
    @State private var isSafeShareReviewVisible = false
    @State private var isCommandPaletteVisible = false
    @State private var requestedLineFilter: LineFilterMode?
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("ohbee.lineNumbers") private var showLineNumbers = true
    @AppStorage("ohbee.wordWrap") private var wordWrap = true
    @AppStorage("ohbee.fontSize") private var fontSize: Double = 13

    var body: some Scene {
        Window("Ohbee Editor", id: "main") {
            ContentView(
                store: store,
                isSearchVisible: $isSearchVisible,
                searchFocusRequest: $searchFocusRequest,
                isSafeShareReviewVisible: $isSafeShareReviewVisible,
                isCommandPaletteVisible: $isCommandPaletteVisible,
                isCompareVisible: $isCompareVisible,
                requestedLineFilter: $requestedLineFilter
            )
                .frame(minWidth: 760, minHeight: 520)
                .navigationTitle(store.windowTitle)
                .sheet(isPresented: $isAboutVisible) {
                    AboutOhbeeView()
                }
                .sheet(isPresented: $isHelpVisible) {
                    OhbeeHelpView()
                }
                .sheet(isPresented: $isCompareVisible) {
                    CompareTabsSheet(
                        documents: store.documents,
                        isPresented: $isCompareVisible,
                        onCompare: { baseID, changedID in
                            store.openDiffTab(baseID: baseID, changedID: changedID)
                        }
                    )
                }
                .onOpenURL { url in
                    openExternalFiles([url])
                }
                .onAppear {
                    appDelegate.openFilesHandler = { urls in
                        openExternalFiles(urls)
                    }
                    appDelegate.flushPendingOpenFiles()
                    appDelegate.willTerminateHandler = {
                        store.flushPendingSessionSave()
                    }
                }
                .onChange(of: scenePhase) { phase in
                    if phase != .active {
                        store.flushPendingSessionSave()
                    }
                }
        }
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Ohbee Editor") {
                    isAboutVisible = true
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("New Note") {
                    store.createScratchDocument()
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(!store.canCreateScratchDocument)
            }

            CommandGroup(after: .newItem) {
                Button("Close Tab") {
                    closeSelectedTabWithWarning()
                }
                .keyboardShortcut("w", modifiers: .command)

                Button("Reopen Closed File") {
                    store.reopenLastClosedFile()
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(!store.canReopenClosedFile)

                Button("Close Other Tabs") {
                    if let selectedDocumentID = store.selectedDocumentID {
                        closeOtherTabsWithWarning(keeping: selectedDocumentID)
                    }
                }
                .disabled(store.documents.count <= 1)

                Button("Close Tabs to the Right") {
                    if let selectedDocumentID = store.selectedDocumentID {
                        closeTabsToRightWithWarning(of: selectedDocumentID)
                    }
                }
                .disabled(!(store.selectedDocumentID.map(fileCommands.hasTabsToRight) ?? false))

                Button("Close All Tabs") {
                    closeAllTabsWithWarning()
                }
            }

            CommandGroup(replacing: .saveItem) {
                Button("Save") {
                    save()
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!store.canSaveSelectedDocument)

                Button("Save As...") {
                    saveAs()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!store.canSaveSelectedDocument)

                Button("Save All") {
                    saveAll()
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
            }

            CommandGroup(replacing: .importExport) {
                Button("Open...") {
                    openFile()
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(!store.canCreateScratchDocument)

                Menu("Open Recent") {
                    if store.recentFiles.isEmpty {
                        Button("No Recent Files") {}
                            .disabled(true)
                    } else {
                        ForEach(store.recentFiles, id: \.self) { url in
                            Button(url.lastPathComponent) {
                                store.openDocument(from: url)
                            }
                            .help(url.path)
                            .disabled(!store.recentFileExists(url))
                        }
                        Divider()
                        Button("Remove Missing Recent Files") {
                            store.removeMissingRecentFiles()
                        }
                        Divider()
                        Button("Clear Recent Files") {
                            store.clearRecentFiles()
                        }
                    }
                }
            }

            Group {
                CommandGroup(after: .pasteboard) {
                    Button("Copy All Text") { EditorTextOperationCenter.shared.copyAllText(store: store) }
                        .keyboardShortcut("c", modifiers: [.command, .option])
                        .disabled(store.selectedDocument?.text.isEmpty ?? true)
                }

                CommandGroup(after: .textEditing) {
                    Button("Find") {
                        isSearchVisible = true
                        searchFocusRequest &+= 1
                    }
                    .keyboardShortcut("f", modifiers: .command)

                    Button("Find and Replace") {
                        isSearchVisible = true
                        searchFocusRequest &+= 1
                    }
                    .keyboardShortcut("f", modifiers: [.command, .option])

                    Button("Find Next") { findAdjacent(forward: true) }
                        .keyboardShortcut("g", modifiers: .command)

                    Button("Find Previous") { findAdjacent(forward: false) }
                        .keyboardShortcut("g", modifiers: [.command, .shift])

                    Divider()

                    Button("Command Palette...") {
                        isCommandPaletteVisible = true
                    }
                    .keyboardShortcut("p", modifiers: [.command, .shift])

                    Divider()

                    Button("Compare Tabs…") {
                        isCompareVisible = true
                    }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(store.documents.count < 2)
                }
            }

            CommandGroup(after: .toolbar) {
                Menu("Language") {
                    Picker("Language", selection: languageSelection) {
                        ForEach(EditorLanguage.allCases) { language in
                            Text(language.displayName).tag(language)
                        }
                    }
                    .pickerStyle(.inline)
                }

                Toggle("Show Line Numbers", isOn: $showLineNumbers)
                Toggle("Wrap Text", isOn: $wordWrap)

                Divider()

                Button("Increase Font Size") {
                    fontSize = min(fontSize + 1.0, 36.0)
                }
                .keyboardShortcut("=", modifiers: .command)

                Button("Decrease Font Size") {
                    fontSize = max(fontSize - 1.0, 10.0)
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("Reset Font Size") {
                    fontSize = 13.0
                }
                .keyboardShortcut("0", modifiers: .command)
            }

            CommandGroup(before: .windowList) {
                Button("Show Next Tab") { fileCommands.selectAdjacentTab(forward: true) }
                    .keyboardShortcut(.tab, modifiers: .control)
                    .disabled(store.documents.count < 2)
                Button("Show Previous Tab") { fileCommands.selectAdjacentTab(forward: false) }
                    .keyboardShortcut(.tab, modifiers: [.control, .shift])
                    .disabled(store.documents.count < 2)

                Menu("Go to Tab") {
                    ForEach(1..<9) { number in
                        Button("Tab \(number)") { fileCommands.selectTab(at: number - 1) }
                            .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
                            .disabled(store.documents.count < number)
                    }
                    Button("Last Tab") { fileCommands.selectLastTab() }
                        .keyboardShortcut("9", modifiers: .command)
                }

                Divider()
            }

            CommandGroup(replacing: .help) {
                Button("Ohbee Editor Help") {
                    isHelpVisible = true
                }
                .keyboardShortcut("/", modifiers: .command)
            }

            CommandMenu("Text Tools") {
                TextToolMenu(
                    groups: TextTool.Group.allCases,
                    runner: TextToolRunner(
                        store: store,
                        filterLines: { requestedLineFilter = $0 },
                        reviewSafeShare: { isSafeShareReviewVisible = true }
                    ),
                    registersShortcuts: true
                )
            }
        }
    }

    private func findAdjacent(forward: Bool) {
        // The search bar explains why there is nothing to go to.
        guard store.searchSummary.matchCount > 0 || store.isSearchUpdating else {
            isSearchVisible = true
            searchFocusRequest &+= 1
            return
        }

        EditorTextOperationCenter.shared.selectAdjacentSearchMatch(forward: forward, store: store)
    }

    private func openExternalFiles(_ urls: [URL]) {
        let fileURLs = urls.filter(\.isFileURL).map(\.standardizedFileURL)
        guard !fileURLs.isEmpty else {
            return
        }

        DispatchQueue.main.async {
            for url in fileURLs {
                store.openDocument(from: url)
            }
            activateAppWindow()
        }
    }

    private var languageSelection: Binding<EditorLanguage> {
        Binding(
            get: { store.selectedLanguage },
            set: { store.setSelectedLanguage($0) }
        )
    }

    private var fileCommands: EditorFileCommands {
        EditorFileCommands(store: store)
    }

    private func closeSelectedTabWithWarning() {
        fileCommands.closeSelectedTab()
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

    private func saveAll() {
        fileCommands.saveAll()
    }
}

final class OhbeeEditorAppDelegate: NSObject, NSApplicationDelegate {
    var openFilesHandler: (([URL]) -> Void)?
    var willTerminateHandler: (() -> Void)?
    private var pendingOpenFileURLs: [URL] = []

    /// The app has its own tabs. The window tabs of macOS would add a second set of
    /// "Show Next Tab" commands to the Window menu.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let urls = filenames.map { URL(fileURLWithPath: $0) }
        enqueueOpenFiles(urls)
        sender.reply(toOpenOrPrint: .success)
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        enqueueOpenFiles([URL(fileURLWithPath: filename)])
        return true
    }

    /// Quitting does not reliably report a scene phase change first, and session saves are
    /// debounced, so the last edits would otherwise be lost.
    func applicationWillTerminate(_ notification: Notification) {
        willTerminateHandler?()
    }

    func flushPendingOpenFiles() {
        guard !pendingOpenFileURLs.isEmpty else {
            return
        }

        let urls = pendingOpenFileURLs
        pendingOpenFileURLs = []
        openFilesHandler?(urls)
    }

    private func enqueueOpenFiles(_ urls: [URL]) {
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                return
            }

            if let openFilesHandler {
                openFilesHandler(urls)
            } else {
                pendingOpenFileURLs.append(contentsOf: urls)
            }
        }
    }
}
