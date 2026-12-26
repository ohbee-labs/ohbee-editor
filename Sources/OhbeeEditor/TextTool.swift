import SwiftUI
import OhbeeEditorCore

/// One text tool. The menu bar, the status bar, and the command palette all use `TextTool.all`, so
/// they offer the same tools under the same names.
struct TextTool: Identifiable {
    enum Group: String, CaseIterable, Identifiable {
        case cleanup = "Cleanup"
        case lines = "Lines"
        case textCase = "Case"
        case json = "JSON"
        case xml = "XML"
        case url = "URL"
        case log = "Log"
        case inspect = "Inspect"
        case safeShare = "Safe Share"

        var id: String { rawValue }

        var tools: [TextTool] {
            TextTool.all.filter { $0.group == self }
        }
    }

    enum Action {
        case transform((String) -> TextTransformResult)
        /// Reports about the text in the status bar without changing it.
        case inspect((String) -> (message: String, tone: StatusMessageTone))
        case checksum((String) -> String?)
        case filterLines(LineFilterMode)
        case reviewSafeShare
        case duplicateLine
        case moveLine(up: Bool)

        var changesText: Bool {
            switch self {
            case .transform, .filterLines, .duplicateLine, .moveLine:
                return true
            case .inspect, .checksum, .reviewSafeShare:
                return false
            }
        }
    }

    let title: String
    let group: Group
    let detail: String
    /// Other words that find the tool in the command palette.
    var keywords = ""
    var shortcut: KeyboardShortcut?
    let action: Action

    var id: String { title }
}

enum LineFilterMode {
    case keep
    case remove

    var title: String {
        switch self {
        case .keep:
            return "Keep Lines Containing"
        case .remove:
            return "Remove Lines Containing"
        }
    }

    func transform(query: String) -> (String) -> TextTransformResult {
        switch self {
        case .keep:
            return LogCleanupTools.keepLines(containing: query)
        case .remove:
            return LogCleanupTools.removeLines(containing: query)
        }
    }
}

extension TextTool {
    static let all: [TextTool] = [
        TextTool(
            title: "Clean AI Output", group: .cleanup,
            detail: "Remove code fences, extra blank lines, and trailing spaces",
            shortcut: KeyboardShortcut("k", modifiers: [.command, .shift]),
            action: .transform(BasicTextTransforms.cleanAIOutput)
        ),

        TextTool(title: "Trim Whitespace", group: .lines, detail: "Remove spaces at both ends of every line", action: .transform(BasicTextTransforms.trimWhitespace)),
        TextTool(title: "Trim Trailing Spaces", group: .lines, detail: "Remove spaces and tabs at line ends", action: .transform(BasicTextTransforms.trimTrailingWhitespace)),
        TextTool(title: "Remove Empty Lines", group: .lines, detail: "Delete all blank lines", action: .transform(BasicTextTransforms.removeEmptyLines)),
        TextTool(title: "Remove Duplicate Lines", group: .lines, detail: "Keep the first of each line", keywords: "unique", action: .transform(BasicTextTransforms.removeDuplicateLines)),
        TextTool(title: "Sort Lines A→Z", group: .lines, detail: "Sort lines ascending", action: .transform(BasicTextTransforms.sortLines)),
        TextTool(title: "Sort Lines Z→A", group: .lines, detail: "Sort lines descending", action: .transform(BasicTextTransforms.sortLinesDescending)),
        TextTool(title: "Join Lines", group: .lines, detail: "Put all lines on one line", action: .transform(BasicTextTransforms.joinLines)),
        TextTool(
            title: "Duplicate Line", group: .lines,
            detail: "Repeat the current or selected lines",
            shortcut: KeyboardShortcut("d", modifiers: [.command, .shift]),
            action: .duplicateLine
        ),
        // The text view handles Option-Up and Option-Down, because they work only while typing.
        TextTool(title: "Move Line Up", group: .lines, detail: "⌥↑", action: .moveLine(up: true)),
        TextTool(title: "Move Line Down", group: .lines, detail: "⌥↓", action: .moveLine(up: false)),

        TextTool(title: "lowercase", group: .textCase, detail: "Convert letters to lower case", action: .transform(BasicTextTransforms.lowercase)),
        TextTool(title: "UPPERCASE", group: .textCase, detail: "Convert letters to upper case", action: .transform(BasicTextTransforms.uppercase)),
        TextTool(title: "Title Case", group: .textCase, detail: "Capitalize every word", action: .transform(BasicTextTransforms.titleCase)),
        TextTool(title: "snake_case", group: .textCase, detail: "One identifier per line", action: .transform(BasicTextTransforms.snakeCase)),
        TextTool(title: "kebab-case", group: .textCase, detail: "One identifier per line", action: .transform(BasicTextTransforms.kebabCase)),
        TextTool(title: "camelCase", group: .textCase, detail: "One identifier per line", action: .transform(BasicTextTransforms.camelCase)),
        TextTool(title: "PascalCase", group: .textCase, detail: "One identifier per line", action: .transform(BasicTextTransforms.pascalCase)),

        TextTool(
            title: "Format JSON", group: .json,
            detail: "Indent valid JSON",
            keywords: "pretty",
            shortcut: KeyboardShortcut("j", modifiers: [.command, .shift]),
            action: .transform(JSONTools.format)
        ),
        TextTool(
            title: "Minify JSON", group: .json,
            detail: "Remove spaces from valid JSON",
            keywords: "compact",
            shortcut: KeyboardShortcut("m", modifiers: [.command, .shift]),
            action: .transform(JSONTools.minify)
        ),
        TextTool(title: "Validate JSON", group: .json, detail: "Show where JSON has an error", action: .inspect(validateJSON)),

        TextTool(title: "Format XML", group: .xml, detail: "Indent valid XML", keywords: "pretty", action: .transform(XMLTools.format)),
        TextTool(title: "Minify XML", group: .xml, detail: "Remove spaces between XML elements", keywords: "compact", action: .transform(XMLTools.minify)),

        TextTool(title: "URL Encode", group: .url, detail: "Escape characters for use in a URL", action: .transform(URLTools.encode)),
        TextTool(title: "URL Decode", group: .url, detail: "Turn %20 and similar back into text", action: .transform(URLTools.decode)),
        TextTool(title: "Remove Tracking Parameters", group: .url, detail: "Remove utm, fbclid, gclid and similar from URLs", action: .transform(URLTools.removeTrackingParameters)),

        TextTool(title: "Keep Lines Containing…", group: .log, detail: "Filter lines by text, like grep", action: .filterLines(.keep)),
        TextTool(title: "Remove Lines Containing…", group: .log, detail: "Drop lines by text", keywords: "exclude", action: .filterLines(.remove)),
        TextTool(title: "Extract URLs", group: .log, detail: "Keep only the links, each once", action: .transform(LogCleanupTools.extractURLs)),
        TextTool(title: "Extract IPv4 Addresses", group: .log, detail: "Keep only the IP addresses, each once", action: .transform(LogCleanupTools.extractIPv4Addresses)),
        TextTool(title: "Remove Timestamp Prefixes", group: .log, detail: "Remove dates and times at line starts", action: .transform(LogCleanupTools.removeTimestampPrefixes)),

        TextTool(title: "Word Frequency", group: .inspect, detail: "Show the most used words", action: .inspect(topWords)),
        TextTool(title: "SHA-256 Checksum", group: .inspect, detail: "Hash of the text", action: .checksum(ChecksumTools.sha256(of:))),
        TextTool(title: "MD5 Checksum", group: .inspect, detail: "Hash of the text", action: .checksum(ChecksumTools.md5(of:))),

        TextTool(
            title: "Review Safe Share…", group: .safeShare,
            detail: "Check for likely secrets before sharing",
            shortcut: KeyboardShortcut("r", modifiers: [.command, .shift]),
            action: .reviewSafeShare
        ),
        TextTool(title: "Detect Sensitive Text", group: .safeShare, detail: "Count likely secrets, tokens, emails, and phone numbers", action: .inspect(detectSensitiveText)),
        TextTool(title: "Mask Detected Patterns", group: .safeShare, detail: "Redact likely secrets, tokens, emails, and phone numbers", action: .transform(SafeShare.maskDetectedPatterns))
    ]

    private static func validateJSON(_ text: String) -> (message: String, tone: StatusMessageTone) {
        switch JSONTools.validate(text) {
        case let .success(_, summary):
            return (summary, .success)
        case let .failure(message):
            return (message, .warning)
        }
    }

    private static func topWords(_ text: String) -> (message: String, tone: StatusMessageTone) {
        let entries = WordFrequencyTools.topWords(in: text, limit: 5)
        guard !entries.isEmpty else {
            return ("No words found.", .neutral)
        }
        return ("Top words: " + entries.map { "\($0.word)×\($0.count)" }.joined(separator: ", "), .neutral)
    }

    private static func detectSensitiveText(_ text: String) -> (message: String, tone: StatusMessageTone) {
        let message = SafeShare.detectionSummary(in: text)
        return (message, message.hasPrefix("Potential sensitive text found") ? .warning : .success)
    }
}

/// Runs a tool on the selection, or on the whole text when nothing is selected.
struct TextToolRunner {
    let store: EditorStore
    let filterLines: (LineFilterMode) -> Void
    let reviewSafeShare: () -> Void

    func isEnabled(_ tool: TextTool) -> Bool {
        guard let document = store.selectedDocument, document.textUnavailableReason == nil else {
            return false
        }

        if tool.action.changesText, document.isReadOnly {
            return false
        }

        switch tool.group {
        case .json:
            return store.selectedDocumentSupportsJSONTools
        case .xml:
            return store.selectedDocumentSupportsXMLTools
        default:
            return true
        }
    }

    func run(_ tool: TextTool) {
        let center = EditorTextOperationCenter.shared
        switch tool.action {
        case let .transform(transform):
            center.applyTransform(named: tool.title, store: store, transform: transform)
        case let .inspect(inspect):
            center.inspectText(named: tool.title, store: store, inspector: inspect)
        case let .checksum(compute):
            center.inspectText(named: tool.title, store: store, isResultCopyable: true) { text in
                compute(text).map { ($0, .neutral) } ?? ("could not be computed.", .warning)
            }
        case let .filterLines(mode):
            filterLines(mode)
        case .reviewSafeShare:
            reviewSafeShare()
        case .duplicateLine:
            center.duplicateLineInActiveEditor()
        case let .moveLine(up):
            center.moveLineInActiveEditor(up: up)
        }
    }
}

/// Menu items for some groups of tools, with a submenu for every group that has several.
struct TextToolMenu: View {
    let groups: [TextTool.Group]
    let runner: TextToolRunner
    /// Only the menu bar may register the shortcuts; a second copy would run a tool twice.
    var registersShortcuts = false

    var body: some View {
        ForEach(groups) { group in
            if group.tools.count > 1, groups.count > 1 {
                Menu(group.rawValue) { items(of: group) }
            } else {
                items(of: group)
            }
        }
    }

    private func items(of group: TextTool.Group) -> some View {
        ForEach(group.tools) { tool in
            Button(tool.title) { runner.run(tool) }
                .keyboardShortcut(registersShortcuts ? tool.shortcut : nil)
                .disabled(!runner.isEnabled(tool))
        }
    }
}
