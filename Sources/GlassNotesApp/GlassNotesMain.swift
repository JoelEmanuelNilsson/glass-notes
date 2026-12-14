import AppKit

@main
@MainActor
struct GlassNotesMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = GlassNotesAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
