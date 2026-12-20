import AppKit
import GlassNotesCore

/// Owns the single continuous note state, panel controller, menu-bar status
/// item, and global `ç` hotkey.
@MainActor
final class GlassNotesAppDelegate: NSObject, NSApplicationDelegate {
    private var state: SingleNoteState?
    private var store: StickyNoteFileStore?
    private var hotkey: GlobalCedillaHotkey?
    private var statusItem: NSStatusItem?
    private var controller: GlassNotePanelController?

    // MARK: - Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        let (notesDirectoryURL, startHidden) = Self.parseCommandLineArguments()

        let store = StickyNoteFileStore(
            baseDirectoryURL: notesDirectoryURL ?? StickyNoteFileStore.defaultDirectoryURL()
        )
        self.store = store

        buildMainMenu()
        installStatusItem()

        var loadedState: SingleNoteState
        do {
            loadedState = try store.loadState()
        } catch {
            NSLog("Glass Notes: failed to load note state: %@", error.localizedDescription)
            loadedState = SingleNoteState()
        }
        if loadedState.frame == nil {
            loadedState.frame = StickyNoteFrame.centered(in: screenVisibleFrame())
        }
        state = loadedState

        let panelController = GlassNotePanelController(
            initialFrame: loadedState.frame ?? StickyNoteFrame.centered(in: screenVisibleFrame()),
            initialContent: loadedState.markdownContent,
            historyFileURL: store.historyFileURL
        )
        panelController.onTextChange = { [weak self] text in
            self?.dispatch(.updateContent(markdownContent: text, now: Date()))
        }
        panelController.onFrameChange = { [weak self] frame in
            self?.dispatch(.updateFrame(frame: frame))
        }
        controller = panelController

        let hotkey = GlobalCedillaHotkey { [weak self] in
            self?.toggleVisibility()
        }
        hotkey.start()
        self.hotkey = hotkey

        if startHidden {
            dispatch(.hide)
        } else {
            dispatch(.show(screenVisibleFrame: screenVisibleFrame()))
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.flushPendingChanges()
        hotkey?.stop()
        hotkey = nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if state?.visibility == .visible {
            applyVisibilityFromState()
        } else {
            dispatch(.show(screenVisibleFrame: screenVisibleFrame()))
        }
        return true
    }

    private static func parseCommandLineArguments() -> (notesDirectoryURL: URL?, startHidden: Bool) {
        var notesDirectoryURL: URL?
        var startHidden = false
        let arguments = CommandLine.arguments
        var index = 1
        while index < arguments.count {
            switch arguments[index] {
            case "--notes-dir":
                if index + 1 < arguments.count {
                    let path = NSString(string: arguments[index + 1]).expandingTildeInPath
                    notesDirectoryURL = URL(fileURLWithPath: path)
                    index += 1
                }
            case "--start-hidden":
                startHidden = true
            default:
                break
            }
            index += 1
        }
        return (notesDirectoryURL, startHidden)
    }

    // MARK: - Main menu (hidden; exists so key equivalents reach actions)

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem(title: "Glass Notes", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: "Glass Notes")
        let quitItem = NSMenuItem(
            title: "Quit Glass Notes",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File menu
        let fileMenuItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        let fileMenu = NSMenu(title: "File")
        let hideNoteItem = NSMenuItem(
            title: "Hide Note",
            action: #selector(GlassNotesAppDelegate.hideNoteAction(_:)),
            keyEquivalent: "w"
        )
        hideNoteItem.target = self
        fileMenu.addItem(hideNoteItem)
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit menu (targets stay nil so actions ride the responder chain to
        // MarkdownNoteTextView, including our persistent undo/redo)
        let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Status item

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "Glass Notes")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Glass Notes"
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.target = self
            button.action = #selector(GlassNotesAppDelegate.statusItemClicked(_:))
        }
        statusItem = item
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        guard let statusItem, let button = statusItem.button else { return }

        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
        let isControlClick = event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true
        if isRightClick || isControlClick {
            let menu = makeStatusMenu()
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: button)
        } else {
            toggleVisibility()
        }
    }

    private func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        guard let state else { return menu }

        let isVisible = state.visibility == .visible
        let toggleItem = NSMenuItem(
            title: isVisible ? "Hide Note (ç)" : "Show Note (ç)",
            action: #selector(GlassNotesAppDelegate.toggleVisibilityAction(_:)),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        menu.addItem(NSMenuItem.separator())

        let folderItem = NSMenuItem(
            title: "Open Notes Folder",
            action: #selector(GlassNotesAppDelegate.openNotesFolderAction(_:)),
            keyEquivalent: ""
        )
        folderItem.target = self
        menu.addItem(folderItem)

        let quitItem = NSMenuItem(
            title: "Quit Glass Notes",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: ""
        )
        menu.addItem(quitItem)

        return menu
    }

    @objc private func openNotesFolderAction(_ sender: Any?) {
        guard let store else { return }
        try? FileManager.default.createDirectory(
            at: store.baseDirectoryURL,
            withIntermediateDirectories: true
        )
        NSWorkspace.shared.open(store.baseDirectoryURL)
    }

    // MARK: - Actions

    @objc func hideNoteAction(_ sender: Any?) {
        guard let state, state.visibility == .visible else { return }
        controller?.flushPendingChanges()
        dispatch(.hide)
    }

    @objc private func toggleVisibilityAction(_ sender: Any?) {
        toggleVisibility()
    }

    func toggleVisibility() {
        guard let state else { return }
        if state.visibility == .visible {
            hideNoteAction(nil)
        } else {
            dispatch(.toggleVisibility(screenVisibleFrame: screenVisibleFrame()))
        }
    }

    // MARK: - Reducer plumbing

    private func dispatch(_ action: SingleNoteAction) {
        guard var currentState = state else { return }
        let previousVisibility = currentState.visibility
        let effect = SingleNoteReducer.reduce(&currentState, action: action)
        state = currentState
        handleEffect(effect, state: currentState)

        let shouldApplyVisibility: Bool
        switch action {
        case .toggleVisibility, .show, .hide:
            shouldApplyVisibility = true
        case .updateContent, .updateFrame:
            shouldApplyVisibility = currentState.visibility != previousVisibility
        }
        if shouldApplyVisibility {
            applyVisibilityFromState()
        }
    }

    private func handleEffect(_ effect: SingleNoteEffect, state: SingleNoteState) {
        guard let store else { return }
        do {
            switch effect {
            case .none:
                break
            case .persistMetadata:
                try store.saveMetadata(for: state)
            case .persistContentAndMetadata:
                try store.save(state: state)
            }
        } catch {
            NSLog("Glass Notes: failed to persist note state: %@", error.localizedDescription)
        }
    }

    private func applyVisibilityFromState() {
        guard let state, let controller else { return }
        switch state.visibility {
        case .visible:
            NSApp.activate(ignoringOtherApps: true)
            if let frame = state.frame {
                controller.syncFrame(frame)
            }
            controller.showPanel()
            controller.window.makeKeyAndOrderFront(nil)
            controller.focusEditor()
        case .hidden:
            controller.hidePanel()
            NSApp.hide(nil)
        }
    }

    // MARK: - Geometry

    private func screenVisibleFrame() -> StickyNoteFrame {
        let visibleFrame = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return StickyNoteFrame(
            x: Double(visibleFrame.origin.x),
            y: Double(visibleFrame.origin.y),
            width: Double(visibleFrame.size.width),
            height: Double(visibleFrame.size.height)
        )
    }
}
