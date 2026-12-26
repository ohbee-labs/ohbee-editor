import AppKit
import SwiftUI

struct SearchTextField: NSViewRepresentable {
    @Binding var text: String
    let focusRequest: Int
    let onNext: () -> Void
    let onPrevious: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onNext: onNext, onPrevious: onPrevious, onCancel: onCancel)
    }

    func makeNSView(context: Context) -> NSTextField {
        let textField = NSTextField(string: text)
        textField.placeholderString = "Find"
        textField.bezelStyle = .roundedBezel
        textField.delegate = context.coordinator
        context.coordinator.lastFocusRequest = focusRequest

        DispatchQueue.main.async {
            focus(textField)
        }
        return textField
    }

    func updateNSView(_ textField: NSTextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onNext = onNext
        context.coordinator.onPrevious = onPrevious
        context.coordinator.onCancel = onCancel

        if textField.stringValue != text {
            textField.stringValue = text
        }

        guard context.coordinator.lastFocusRequest != focusRequest else { return }
        context.coordinator.lastFocusRequest = focusRequest
        DispatchQueue.main.async {
            focus(textField)
        }
    }

    private func focus(_ textField: NSTextField) {
        guard let window = textField.window else { return }
        window.makeFirstResponder(textField)

        // NSTextField may select its full value when it becomes first responder again.
        // Find should preserve the query and put a zero-length caret at its end instead.
        if let editor = textField.currentEditor() {
            let end = (textField.stringValue as NSString).length
            editor.selectedRange = NSRange(location: end, length: 0)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var onNext: () -> Void
        var onPrevious: () -> Void
        var onCancel: () -> Void
        var lastFocusRequest = 0

        init(
            text: Binding<String>,
            onNext: @escaping () -> Void,
            onPrevious: @escaping () -> Void,
            onCancel: @escaping () -> Void
        ) {
            self.text = text
            self.onNext = onNext
            self.onPrevious = onPrevious
            self.onCancel = onCancel
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let textField = notification.object as? NSTextField else { return }
            text.wrappedValue = textField.stringValue
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)), !textView.hasMarkedText() {
                onCancel()
                return true
            }

            guard commandSelector == #selector(NSResponder.insertNewline(_:)) else {
                return false
            }

            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                onPrevious()
            } else {
                onNext()
            }
            return true
        }
    }
}
