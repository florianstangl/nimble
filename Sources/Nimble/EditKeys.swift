import AppKit

/// ⌘V, ⌘C, ⌘X, ⌘A und ⌘Z in den Textfeldern eines Fensters. Nimble hat kein Bearbeiten-Menü,
/// aus dem macOS diese Tasten sonst nimmt – ohne das ließe sich z. B. kein Link einfügen.
@MainActor
enum EditKeys {
    static func install(for window: NSWindow) {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            MainActor.assumeIsolated { () -> NSEvent? in
                // Während ein Kürzel aufgenommen wird, gehört jede Taste der Aufnahme
                guard let window, event.window === window, !HotKeyManager.shared.suspended,
                      let field = window.firstResponder as? NSText else { return event }
                let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
                guard flags == .command || flags == [.command, .shift],
                      let action = ClipboardController.editAction(for: event.keyCode, shift: flags.contains(.shift)) else { return event }
                if action == Selector(("undo:")) { field.undoManager?.undo(); return nil }
                if action == Selector(("redo:")) { field.undoManager?.redo(); return nil }
                guard !flags.contains(.shift) else { return event }
                return field.tryToPerform(action, with: nil) ? nil : event
            }
        }
    }
}
