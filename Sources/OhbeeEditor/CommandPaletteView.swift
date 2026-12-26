import SwiftUI
import OhbeeEditorCore

struct CommandPaletteAction: Identifiable {
    let title: String
    let detail: String
    var keywords = ""
    var isEnabled = true
    let perform: () -> Void

    var id: String { title }
}

struct CommandPaletteView: View {
    let actions: [CommandPaletteAction]
    let onClose: () -> Void

    @State private var query = ""
    @State private var selectedIndex = 0

    private static let rowHeight: CGFloat = 42
    private static let visibleRowCount = 9

    private var matchingActions: [CommandPaletteAction] {
        let enabledActions = actions.filter(\.isEnabled)
        let commands = enabledActions.map { (title: $0.title, otherText: "\($0.detail) \($0.keywords)") }
        return CommandSearch.rankedIndices(of: commands, query: query).map { enabledActions[$0] }
    }

    var body: some View {
        let matches = matchingActions
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "command")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                SearchTextField(
                    text: $query,
                    focusRequest: 0,
                    placeholder: "Search commands and text tools",
                    isBordered: false,
                    onNext: { run(at: selectedIndex) },
                    onPrevious: { run(at: selectedIndex) },
                    onCancel: onClose,
                    onMove: moveSelection
                )

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .accessibilityLabel("Close Command Palette")
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            if matches.isEmpty {
                Text("No commands")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            } else {
                list(of: matches)
            }
        }
        .frame(width: 460)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(radius: 18, y: 8)
        .onChange(of: query) { _ in selectedIndex = 0 }
        .onExitCommand(perform: onClose)
    }

    private func list(of matches: [CommandPaletteAction]) -> some View {
        ScrollViewReader { rows in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(matches.enumerated()), id: \.element.id) { index, action in
                        Button { run(at: index) } label: { row(for: action, isSelected: index == selectedIndex) }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(index == selectedIndex ? .isSelected : [])
                    }
                }
            }
            .frame(height: Self.rowHeight * CGFloat(min(matches.count, Self.visibleRowCount)))
            .onChange(of: selectedIndex) { index in
                if matches.indices.contains(index) {
                    rows.scrollTo(matches[index].id)
                }
            }
        }
    }

    private func row(for action: CommandPaletteAction, isSelected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(action.title)
                .font(.callout)
            Text(action.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, minHeight: Self.rowHeight, maxHeight: Self.rowHeight, alignment: .leading)
        .padding(.horizontal, 12)
        .background(isSelected ? Color.accentColor.opacity(0.2) : .clear)
        .contentShape(Rectangle())
    }

    private func moveSelection(down: Bool) {
        let lastIndex = matchingActions.count - 1
        selectedIndex = max(0, min(lastIndex, selectedIndex + (down ? 1 : -1)))
    }

    private func run(at index: Int) {
        let matches = matchingActions
        guard matches.indices.contains(index) else { return }
        onClose()
        matches[index].perform()
    }
}
