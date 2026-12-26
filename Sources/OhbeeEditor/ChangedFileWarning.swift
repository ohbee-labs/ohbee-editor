import AppKit
import OhbeeEditorCore

enum ChangedFileWarning {
    enum Decision {
        case saveAs
        case overwrite
        case cancel
    }

    static func decision(for document: EditorDocument) -> Decision {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\"\(document.title)\" was changed by another app."
        alert.informativeText = "Overwriting it discards that change. "
            + "To see the new version, close this tab without saving and open the file again."
        alert.addButton(withTitle: "Save As…")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Overwrite").hasDestructiveAction = true

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .saveAs
        case .alertThirdButtonReturn:
            return .overwrite
        default:
            return .cancel
        }
    }
}
