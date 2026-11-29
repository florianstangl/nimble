import AppKit

@main
struct NimbleMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)   // kein Symbol im normalen Dock
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
