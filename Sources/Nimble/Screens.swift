import AppKit

extension NSScreen {
    /// Ersatz, falls macOS (kurzzeitig) keinen Bildschirm meldet
    static let fallbackFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)

    /// Bildschirm unter dem Mauszeiger – dort arbeitet man gerade (bei mehreren Monitoren
    /// nicht unbedingt `NSScreen.main`, der dem Tastaturfokus folgt)
    static var underMouse: NSScreen? {
        screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? main ?? screens.first
    }

    /// Sichtbarer Bereich (ohne Menüleiste und macOS-Dock) des Hauptbildschirms
    static var mainVisibleFrame: NSRect {
        (main ?? screens.first)?.visibleFrame ?? fallbackFrame
    }

    /// Sichtbarer Bereich des Bildschirms unter dem Mauszeiger
    static var visibleFrameUnderMouse: NSRect {
        underMouse?.visibleFrame ?? fallbackFrame
    }
}
