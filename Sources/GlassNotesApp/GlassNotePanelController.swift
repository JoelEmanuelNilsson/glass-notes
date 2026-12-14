import AppKit
import GlassNotesCore

/// Borderless floating panel that can become key and main so the text view
/// inside receives key equivalents and menu commands.
@MainActor
final class GlassNotePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Borderless icon button that brightens its symbol tint on hover without
/// drawing a background box or stealing focus from the text editor.
@MainActor
final class HoverIconButton: NSButton {
    private static let idleTintColor = NSColor.labelColor.withAlphaComponent(0.45)
    private static let hoverTintColor = NSColor.labelColor.withAlphaComponent(0.95)

    override var acceptsFirstResponder: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureAppearance()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureAppearance()
    }

    private func configureAppearance() {
        focusRingType = .none
        refusesFirstResponder = true
        setButtonType(.momentaryChange)
        contentTintColor = Self.idleTintColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self {
            removeTrackingArea(area)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard isEnabled else { return }
        contentTintColor = Self.hoverTintColor
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        contentTintColor = Self.idleTintColor
    }
}

/// Owns one sticky-note panel: the Liquid Glass background, the top bar, the
/// markdown editor, and the bottom helper toolbar. Text edits are debounced
/// (200 ms) before they are reported to the app delegate; frame changes are
/// reported immediately from the window delegate callbacks.
@MainActor
final class GlassNotePanelController: NSObject, NSWindowDelegate, NSTextViewDelegate {
    let noteId: StickyNoteId

    private let panel: GlassNotePanel
    private let textView: MarkdownNoteTextView
    private let counterLabel: NSTextField
    private let plusButton: HoverIconButton
    private let copyButton: HoverIconButton

    private var debounceTimer: Timer?
    private var frameDebounceTimer: Timer?
    private var pendingText: String?
    private var pendingFrame: StickyNoteFrame?
    private var lastSyncedText: String
    private var isApplyingExternalContent = false
    private var isApplyingExternalFrame = false

    var onTextChange: ((StickyNoteId, String) -> Void)?
    var onFrameChange: ((StickyNoteId, StickyNoteFrame) -> Void)?
    var onNewNote: (() -> Void)?
    var onDeleteNote: ((StickyNoteId) -> Void)?
    var onFocus: ((StickyNoteId) -> Void)?

    var window: GlassNotePanel { panel }

    init(noteId: StickyNoteId, initialFrame: StickyNoteFrame, initialContent: String) {
        self.noteId = noteId
        self.lastSyncedText = initialContent

        // MARK: Panel
        let initialRect = NSRect(
            x: CGFloat(initialFrame.x),
            y: CGFloat(initialFrame.y),
            width: CGFloat(max(initialFrame.width, StickyNoteFrame.minWidth)),
            height: CGFloat(max(initialFrame.height, StickyNoteFrame.minHeight))
        )
        panel = GlassNotePanel(
            contentRect: initialRect,
            styleMask: [.borderless, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: StickyNoteFrame.minWidth, height: StickyNoteFrame.minHeight)

        // MARK: Liquid Glass root view
        // The glass view is pinned edge-to-edge inside a plain root view
        // instead of becoming the window's contentView directly: as the
        // contentView, NSGlassEffectView reports its content's fitting
        // size (188pt wide here) and the window shrinks to that fitting
        // size on layout, losing the saved panel width. Inside the plain
        // root the window keeps its frame and the glass fills it.
        let rootView = NSView(frame: NSRect(x: 0, y: 0, width: initialRect.width, height: initialRect.height))
        rootView.autoresizingMask = [.width, .height]
        // Clip the root to the same 18pt radius as the glass so the window
        // backing alpha is rounded at the corners; otherwise the square
        // window frame casts a square shadow outside the rounded glass.
        rootView.wantsLayer = true
        rootView.layer?.cornerRadius = 18
        rootView.layer?.masksToBounds = true
        panel.contentView = rootView

        let glassView = NSGlassEffectView()
        glassView.style = .regular
        glassView.cornerRadius = 18
        if #available(macOS 27.0, *) {
            glassView.effectIsInteractive = true
        }
        glassView.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(glassView)
        NSLayoutConstraint.activate([
            glassView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            glassView.topAnchor.constraint(equalTo: rootView.topAnchor),
            glassView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
        ])

        let containerView = NSView()
        containerView.translatesAutoresizingMaskIntoConstraints = false
        glassView.contentView = containerView
        // Pin the content to the glass edges so the glass view fills the
        // window instead of shrinking to the content's fitting size.
        NSLayoutConstraint.activate([
            containerView.leadingAnchor.constraint(equalTo: glassView.leadingAnchor),
            containerView.trailingAnchor.constraint(equalTo: glassView.trailingAnchor),
            containerView.topAnchor.constraint(equalTo: glassView.topAnchor),
            containerView.bottomAnchor.constraint(equalTo: glassView.bottomAnchor),
        ])

        // MARK: Top bar (28pt)
        let topBar = NSView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(topBar)

        let counter = NSTextField(labelWithString: "")
        counter.translatesAutoresizingMaskIntoConstraints = false
        counter.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        counter.textColor = NSColor.labelColor.withAlphaComponent(0.45)
        counter.isHidden = true
        topBar.addSubview(counter)
        counterLabel = counter

        // MARK: Buttons (created here; targets wired after self exists fully)
        let plus = HoverIconButton(frame: .zero)
        Self.configureIconButton(
            plus,
            symbolName: "plus",
            tooltip: "New note (Command N)",
            action: #selector(GlassNotePanelController.newNoteButtonClicked(_:))
        )
        topBar.addSubview(plus)
        plusButton = plus

        let deleteButton = HoverIconButton(frame: .zero)
        Self.configureIconButton(
            deleteButton,
            symbolName: "xmark",
            tooltip: "Delete note",
            action: #selector(GlassNotePanelController.deleteNoteButtonClicked(_:))
        )
        topBar.addSubview(deleteButton)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: containerView.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 28),

            counter.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 14),
            counter.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            deleteButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -10),
            deleteButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 26),
            deleteButton.heightAnchor.constraint(equalToConstant: 24),

            plus.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -4),
            plus.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            plus.widthAnchor.constraint(equalToConstant: 26),
            plus.heightAnchor.constraint(equalToConstant: 24),
        ])

        // MARK: Bottom helper toolbar (34pt)
        let todoButton = HoverIconButton(frame: .zero)
        Self.configureIconButton(
            todoButton,
            symbolName: "checkmark.square",
            tooltip: "Todo - [ ] (Command L)",
            action: #selector(GlassNotePanelController.todoButtonClicked(_:))
        )
        let bulletButton = HoverIconButton(frame: .zero)
        Self.configureIconButton(
            bulletButton,
            symbolName: "list.bullet",
            tooltip: "Bullet - (Command Shift 8)",
            action: #selector(GlassNotePanelController.bulletButtonClicked(_:))
        )
        let headingButton = HoverIconButton(frame: .zero)
        Self.configureIconButton(
            headingButton,
            symbolName: "number",
            tooltip: "Heading # (Command Shift H)",
            action: #selector(GlassNotePanelController.headingButtonClicked(_:))
        )
        let boldButton = HoverIconButton(frame: .zero)
        Self.configureIconButton(
            boldButton,
            symbolName: "bold",
            tooltip: "Bold ** (Command B)",
            action: #selector(GlassNotePanelController.boldButtonClicked(_:))
        )
        let copy = HoverIconButton(frame: .zero)
        Self.configureIconButton(
            copy,
            symbolName: "doc.on.doc",
            tooltip: "Copy Markdown",
            action: #selector(GlassNotePanelController.copyButtonClicked(_:))
        )
        copyButton = copy

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let bottomBar = NSStackView()
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.orientation = .horizontal
        bottomBar.alignment = .centerY
        bottomBar.distribution = .fill
        bottomBar.spacing = 4
        for button in [todoButton, bulletButton, headingButton, boldButton] {
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.widthAnchor.constraint(equalToConstant: 26).isActive = true
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
            bottomBar.addArrangedSubview(button)
        }
        bottomBar.addArrangedSubview(spacer)
        copy.setContentHuggingPriority(.required, for: .horizontal)
        copy.widthAnchor.constraint(equalToConstant: 26).isActive = true
        copy.heightAnchor.constraint(equalToConstant: 24).isActive = true
        bottomBar.addArrangedSubview(copy)
        containerView.addSubview(bottomBar)

        // MARK: Center scroll view + editor
        let editor = MarkdownNoteTextView()
        editor.string = initialContent
        editor.reapplyMarkdownStyling()

        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = editor
        let scrollHeight = max(0, initialRect.height - 28 - 34)
        editor.frame = NSRect(x: 0, y: 0, width: initialRect.width, height: scrollHeight)
        editor.autoresizingMask = [.width]
        containerView.addSubview(scrollView)

        textView = editor

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 10),
            bottomBar.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -10),
            bottomBar.bottomAnchor.constraint(equalTo: containerView.bottomAnchor, constant: -2),
            bottomBar.heightAnchor.constraint(equalToConstant: 32),
        ])


        super.init()

        panel.delegate = self
        textView.delegate = self
        for button in [plus, deleteButton, todoButton, bulletButton, headingButton, boldButton, copy] {
            button.target = self
        }
    }

    // MARK: - Button factory

    private static func configureIconButton(_ button: HoverIconButton, symbolName: String, tooltip: String, action: Selector) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip)
        button.image?.isTemplate = true
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.isBordered = false
        button.toolTip = tooltip
        button.action = action
    }

    // MARK: - Actions

    @objc private func newNoteButtonClicked(_ sender: NSButton) {
        onNewNote?()
    }

    @objc private func deleteNoteButtonClicked(_ sender: NSButton) {
        onDeleteNote?(noteId)
    }

    @objc private func todoButtonClicked(_ sender: NSButton) {
        textView.applyTodoToggle()
    }

    @objc private func bulletButtonClicked(_ sender: NSButton) {
        textView.applyBulletToggle()
    }

    @objc private func headingButtonClicked(_ sender: NSButton) {
        textView.applyHeadingToggle()
    }

    @objc private func boldButtonClicked(_ sender: NSButton) {
        textView.applyBoldToggle()
    }

    @objc private func copyButtonClicked(_ sender: NSButton) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(textView.string, forType: .string)

        sender.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")
        sender.image?.isTemplate = true
        Task { @MainActor [weak sender] in
            try? await Task.sleep(for: .milliseconds(900))
            sender?.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy Markdown")
            sender?.image?.isTemplate = true
        }
    }

    // MARK: - Sync from state

    /// Brings the panel in line with the saved note without disturbing text
    /// that has been typed but not yet debounced through.
    func sync(note: StickyNoteRecord, noteIndex: Int, totalCount: Int, canAddNote: Bool) {
        if pendingText == nil && textView.string != note.markdownContent {
            applyExternalContent(note.markdownContent)
        }
        if pendingFrame == nil {
            syncFrame(note.frame)
        }
        updateChrome(noteIndex: noteIndex, totalCount: totalCount, canAddNote: canAddNote)
    }

    func updateChrome(noteIndex: Int, totalCount: Int, canAddNote: Bool) {
        counterLabel.stringValue = "\(noteIndex + 1)/\(totalCount)"
        counterLabel.isHidden = totalCount <= 1
        plusButton.isEnabled = canAddNote
    }

    private func applyExternalContent(_ newText: String) {
        isApplyingExternalContent = true
        textView.string = newText
        textView.reapplyMarkdownStyling()
        lastSyncedText = newText
        pendingText = nil
        isApplyingExternalContent = false
    }

    private func syncFrame(_ frame: StickyNoteFrame) {
        let rect = NSRect(
            x: CGFloat(frame.x),
            y: CGFloat(frame.y),
            width: CGFloat(max(frame.width, StickyNoteFrame.minWidth)),
            height: CGFloat(max(frame.height, StickyNoteFrame.minHeight))
        )
        guard panel.frame != rect else { return }
        isApplyingExternalFrame = true
        panel.setFrame(rect, display: true)
        isApplyingExternalFrame = false
    }

    func currentFrame() -> StickyNoteFrame {
        StickyNoteFrame(
            x: Double(panel.frame.origin.x),
            y: Double(panel.frame.origin.y),
            width: Double(panel.frame.size.width),
            height: Double(panel.frame.size.height)
        )
    }

    // MARK: - Visibility / focus

    func showPanel() {
        panel.orderFront(nil)
    }

    func hidePanel() {
        panel.orderOut(nil)
    }

    /// Removes the panel for good. Pending text is dropped because this runs
    /// when the note has already been deleted from the board state.
    func tearDown() {
        debounceTimer?.invalidate()
        debounceTimer = nil
        frameDebounceTimer?.invalidate()
        frameDebounceTimer = nil
        pendingText = nil
        pendingFrame = nil
        textView.delegate = nil
        panel.delegate = nil
        panel.orderOut(nil)
        panel.close()
    }

    func focusEditor() {
        panel.makeFirstResponder(textView)
    }

    // MARK: - Text changes (200ms debounce)

    private var hasPendingTextChange: Bool { pendingText != nil }

    func textDidChange(_ notification: Notification) {
        guard !isApplyingExternalContent else { return }
        guard let object = notification.object, (object as AnyObject) === textView else { return }

        pendingText = textView.string
        debounceTimer?.invalidate()
        debounceTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.flushPendingTextChange()
            }
        }
    }

    /// Reports any pending text or frame changes immediately. Call before
    /// hiding the board or quitting so no edits or window positions are lost.
    func flushPendingChanges() {
        flushPendingTextChange()
        flushPendingFrameChange()
    }

    /// Reports any typed-but-not-yet-reported text immediately.
    func flushPendingTextChange() {
        debounceTimer?.invalidate()
        debounceTimer = nil
        guard let pendingText, pendingText != lastSyncedText else {
            self.pendingText = nil
            return
        }
        self.pendingText = nil
        lastSyncedText = pendingText
        onTextChange?(noteId, pendingText)
    }

    private func scheduleFrameChange() {
        pendingFrame = currentFrame()
        frameDebounceTimer?.invalidate()
        frameDebounceTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.flushPendingFrameChange()
            }
        }
    }

    private func flushPendingFrameChange() {
        frameDebounceTimer?.invalidate()
        frameDebounceTimer = nil
        guard let pendingFrame else { return }
        self.pendingFrame = nil
        onFrameChange?(noteId, pendingFrame)
    }

    // MARK: - Window delegate

    func windowDidMove(_ notification: Notification) {
        guard !isApplyingExternalFrame else { return }
        scheduleFrameChange()
    }

    func windowDidResize(_ notification: Notification) {
        guard !isApplyingExternalFrame else { return }
        scheduleFrameChange()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        onFocus?(noteId)
    }
}
