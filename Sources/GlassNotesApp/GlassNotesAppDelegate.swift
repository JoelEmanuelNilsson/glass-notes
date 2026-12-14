import AppKit
import GlassNotesCore

/// Owns the board state, the per-note panels, the menu-bar status item, and
/// the global `ç` hotkey. All state changes flow through
/// `StickyBoardReducer`; this delegate only applies the resulting effects
/// (persistence, panel sync, visibility) synchronously.
@MainActor
final class GlassNotesAppDelegate: NSObject, NSApplicationDelegate {
    private var state: StickyBoardState?
    private var store: StickyNoteFileStore?
    private var hotkey: GlobalCedillaHotkey?
    private var statusItem: NSStatusItem?
    private var controllers: [StickyNoteId: GlassNotePanelController] = [:]

    // MARK: - Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        let (notesDirectoryURL, startHidden) = Self.parseCommandLineArguments()

        let store = StickyNoteFileStore(
            baseDirectoryURL: notesDirectoryURL ?? StickyNoteFileStore.defaultDirectoryURL()
        )
        self.store = store

        buildMainMenu()
        installStatusItem()

        var loadedState: StickyBoardState
        do {
            loadedState = try store.loadBoardState()
        } catch {
            NSLog("Glass Notes: failed to load board state: %@", error.localizedDescription)
            loadedState = StickyBoardState(visibility: .hidden, notes: [], activeNoteId: nil)
        }
        state = loadedState
        syncPanelsFromState()

        let hotkey = GlobalCedillaHotkey { [weak self] in
            self?.toggleVisibility()
        }
        hotkey.start()
        self.hotkey = hotkey

        if startHidden {
            if state?.visibility == .visible {
                dispatch(.hideBoard)
            }
        } else {
            dispatch(.showBoard(screenVisibleFrame: screenVisibleFrame(), now: Date()))
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        for controller in controllers.values {
            controller.flushPendingChanges()
        }
        hotkey?.stop()
        hotkey = nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if state?.visibility == .visible {
            applyVisibilityFromState()
        } else {
            dispatch(.showBoard(screenVisibleFrame: screenVisibleFrame(), now: Date()))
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
        let newNoteItem = NSMenuItem(
            title: "New Note",
            action: #selector(GlassNotesAppDelegate.newNoteAction(_:)),
            keyEquivalent: "n"
        )
        newNoteItem.target = self
        fileMenu.addItem(newNoteItem)
        let deleteNoteItem = NSMenuItem(
            title: "Delete Note",
            action: #selector(GlassNotesAppDelegate.deleteActiveNoteAction(_:)),
            keyEquivalent: "w"
        )
        deleteNoteItem.target = self
        fileMenu.addItem(deleteNoteItem)
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit menu (undo/redo/cut/copy/paste/select-all ride the responder
        // chain to the focused text view; targets stay nil on purpose)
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
        let toggleTitle = isVisible ? "Hide Notes (ç)" : "Show Notes (ç)"
        let toggleItem = NSMenuItem(
            title: toggleTitle,
            action: #selector(GlassNotesAppDelegate.toggleVisibilityAction(_:)),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let newNoteItem = NSMenuItem(
            title: "New Note (\(state.notes.count)/\(StickyBoardState.maxNoteCount))",
            action: #selector(GlassNotesAppDelegate.newNoteAction(_:)),
            keyEquivalent: ""
        )
        newNoteItem.target = self
        newNoteItem.isEnabled = state.canAddNote
        menu.addItem(newNoteItem)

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
            at: store.notesDirectoryURL,
            withIntermediateDirectories: true
        )
        NSWorkspace.shared.open(store.notesDirectoryURL)
    }

    // MARK: - Menu actions

    @objc func newNoteAction(_ sender: Any?) {
        dispatch(.addNote(screenVisibleFrame: screenVisibleFrame(), now: Date()))
    }

    @objc func deleteActiveNoteAction(_ sender: Any?) {
        guard let state, let activeNoteId = state.activeNoteId else { return }
        dispatch(.deleteNote(id: activeNoteId))
    }

    @objc private func toggleVisibilityAction(_ sender: Any?) {
        toggleVisibility()
    }

    /// Shows the board when hidden, hides it (returning focus to the
    /// previously active app) when visible. This is the `ç` hotkey action
    /// and the left-click status item action.
    func toggleVisibility() {
        guard let state else { return }
        if state.visibility == .visible {
            for controller in controllers.values {
                controller.flushPendingChanges()
            }
            dispatch(.hideBoard)
        } else {
            dispatch(.toggleVisibility(screenVisibleFrame: screenVisibleFrame(), now: Date()))
        }
    }

    // MARK: - Reducer plumbing

    private func dispatch(_ action: StickyBoardAction) {
        guard var currentState = state else { return }
        let previousVisibility = currentState.visibility
        let effect = StickyBoardReducer.reduce(&currentState, action: action)
        state = currentState
        handleEffect(effect, state: currentState)
        syncPanelsFromState()

        let shouldApplyVisibility: Bool
        switch action {
        case .toggleVisibility, .showBoard, .hideBoard, .addNote, .deleteNote:
            shouldApplyVisibility = true
        case .updateNoteContent, .updateNoteFrame, .focusNote:
            shouldApplyVisibility = currentState.visibility != previousVisibility
        }
        if shouldApplyVisibility {
            applyVisibilityFromState()
        }
    }

    private func handleEffect(_ effect: StickyBoardEffect, state: StickyBoardState) {
        guard let store else { return }
        do {
            switch effect {
            case .none:
                break
            case .persistLayout:
                try store.saveLayout(for: state)
            case .persistNoteAndLayout(let noteId):
                if let note = state.notes.first(where: { $0.id == noteId }) {
                    try store.saveNote(note, in: state)
                }
            case .deleteNoteFileAndPersistLayout(let noteId):
                try store.deleteNoteFile(id: noteId, in: state)
            case .noteLimitReached:
                NSSound.beep()
            }
        } catch {
            NSLog("Glass Notes: failed to apply board effect: %@", error.localizedDescription)
        }
    }

    // MARK: - Panel sync and visibility

    private func syncPanelsFromState() {
        guard let state else { return }

        let liveIds = Set(state.notes.map { $0.id })
        let removedIds = controllers.keys.filter { !liveIds.contains($0) }
        for noteId in removedIds {
            controllers.removeValue(forKey: noteId)?.tearDown()
        }

        for (index, note) in state.notes.enumerated() {
            if let existing = controllers[note.id] {
                existing.sync(
                    note: note,
                    noteIndex: index,
                    totalCount: state.notes.count,
                    canAddNote: state.canAddNote
                )
            } else {
                let controller = GlassNotePanelController(
                    noteId: note.id,
                    initialFrame: note.frame,
                    initialContent: note.markdownContent
                )
                controller.onTextChange = { [weak self] noteId, text in
                    self?.dispatch(.updateNoteContent(id: noteId, markdownContent: text, now: Date()))
                }
                controller.onFrameChange = { [weak self] noteId, frame in
                    self?.dispatch(.updateNoteFrame(id: noteId, frame: frame))
                }
                controller.onNewNote = { [weak self] in
                    self?.newNoteAction(nil)
                }
                controller.onDeleteNote = { [weak self] noteId in
                    self?.dispatch(.deleteNote(id: noteId))
                }
                controller.onFocus = { [weak self] noteId in
                    guard let self, self.state?.activeNoteId != noteId else { return }
                    self.dispatch(.focusNote(id: noteId))
                }
                controllers[note.id] = controller
                controller.sync(
                    note: note,
                    noteIndex: index,
                    totalCount: state.notes.count,
                    canAddNote: state.canAddNote
                )
            }
        }
    }

    private func applyVisibilityFromState() {
        guard let state else { return }

        switch state.visibility {
        case .visible:
            NSApp.activate(ignoringOtherApps: true)
            for controller in controllers.values {
                controller.showPanel()
            }
            if let activeNoteId = state.activeNoteId, let controller = controllers[activeNoteId] {
                controller.window.makeKeyAndOrderFront(nil)
                controller.focusEditor()
            } else if let firstNote = state.notes.first, let controller = controllers[firstNote.id] {
                controller.window.makeKeyAndOrderFront(nil)
                controller.focusEditor()
            }
        case .hidden:
            for controller in controllers.values {
                controller.hidePanel()
            }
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
