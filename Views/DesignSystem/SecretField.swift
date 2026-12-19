import AppKit
import SwiftUI

/// A masked field for an API key, token, or client secret. Use it instead of
/// SwiftUI's `SecureField`: these are opaque credentials, not website
/// passwords. On macOS 27, focusing `SecureField` can start password
/// AutoFill's recursive key-view search and wedge the main thread in a large
/// hosting view. This keeps the value masked while opting the field out of
/// text completion and password classification at the AppKit layer.
struct SecretField: NSViewRepresentable {
    let label: String
    @Binding var text: String
    let prompt: String
    /// Drawn like the text fields of a `.formStyle(.grouped)` Form: no border,
    /// text on the right.
    var inGroupedForm = false

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSSecureTextField {
        let field = NSSecureTextField()
        if inGroupedForm {
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.alignment = .right
        } else {
            field.bezelStyle = .roundedBezel
        }
        field.isAutomaticTextCompletionEnabled = false
        field.contentType = nil
        field.allowsWritingTools = false
        field.delegate = context.coordinator
        field.setAccessibilityLabel(label)
        return field
    }

    func updateNSView(_ field: NSSecureTextField, context: Context) {
        context.coordinator.text = $text
        if field.placeholderString != prompt {
            field.placeholderString = prompt
        }
        if field.stringValue != text {
            field.stringValue = text
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSecureTextField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}
