import AppKit
import GlassNotesCore

/// Borderless floating panel that can become key and main so the text view
/// inside receives key equivalents and menu commands. Keeps Liquid Glass in
/// its active non-subdued lensing appearance even when inactive/unfocused.
@MainActor
final class GlassNotePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    @objc(hasKeyAppearance)
    var glassNoteHasKeyAppearance: Bool { true }

    @objc(_hasActiveAppearance)
    var glassNoteHasActiveAppearance: Bool { true }
}

/// Root view that applies continuous superellipse corner clipping and keeps
/// `NSGlassEffectView` in its crisp, active, non-subdued state with the milky
/// opaque scrim disabled (using guarded runtime selectors, zero private
/// frameworks linked), plus a dark-at-top → transparent-at-bottom smoke
/// gradient.
@MainActor
private final class GlassNoteRootView: NSView {
    private typealias SetIntIMP = @convention(c) (AnyObject, Selector, Int) -> Void
    private static let setSubduedStateSel = NSSelectorFromString("set_subduedState:")
    private static let setScrimStateSel = NSSelectorFromString("set_scrimState:")

    weak var glassView: NSGlassEffectView?
    private let behindGlassSmokeLayer = CAGradientLayer()
    private let configuredGlassViews = NSHashTable<NSView>.weakObjects()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        // Smooth dark-at-top → transparent-at-bottom smoke behind glass.
        behindGlassSmokeLayer.cornerRadius = 18
        behindGlassSmokeLayer.cornerCurve = .continuous
        behindGlassSmokeLayer.masksToBounds = true
        behindGlassSmokeLayer.startPoint = CGPoint(x: 0.5, y: 1.0) // top (non-flipped AppKit)
        behindGlassSmokeLayer.endPoint = CGPoint(x: 0.5, y: 0.0)   // bottom
        behindGlassSmokeLayer.colors = [
            NSColor.black.withAlphaComponent(0.88).cgColor,
            NSColor.black.withAlphaComponent(0.56).cgColor,
            NSColor.black.withAlphaComponent(0.16).cgColor,
            NSColor.black.withAlphaComponent(0.00).cgColor,
        ]
        behindGlassSmokeLayer.locations = [0.00, 0.32, 0.68, 1.00]
        layer?.insertSublayer(behindGlassSmokeLayer, at: 0)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        behindGlassSmokeLayer.frame = bounds
        CATransaction.commit()
        ensureActiveGlassAppearance(force: false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyAppearanceStyle()
        ensureActiveGlassAppearance(force: true)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceStyle()
        ensureActiveGlassAppearance(force: true)
    }

    /// Smooth blurred Liquid Glass over the dark-at-top →
    /// transparent-at-bottom smoke gradient.
    private func applyAppearanceStyle() {
        guard let glassView else { return }
        glassView.style = .regular
        glassView.tintColor = NSColor.black.withAlphaComponent(0.26)
    }

    func ensureActiveGlassAppearance(force: Bool) {
        if force {
            configuredGlassViews.removeAllObjects()
        }
        Self.configureActiveGlass(in: self, configured: configuredGlassViews)
    }

    private static func configureActiveGlass(in view: NSView, configured: NSHashTable<NSView>) {
        let handlesSubdued = view.responds(to: setSubduedStateSel)
        let handlesScrim = view.responds(to: setScrimStateSel)
        if (handlesSubdued || handlesScrim), !configured.contains(view) {
            if handlesSubdued, let imp = view.method(for: setSubduedStateSel) {
                let fn = unsafeBitCast(imp, to: SetIntIMP.self)
                fn(view, setSubduedStateSel, 0)
            }
            if handlesScrim, let imp = view.method(for: setScrimStateSel) {
                let fn = unsafeBitCast(imp, to: SetIntIMP.self)
                fn(view, setScrimStateSel, 0)
            }
            configured.add(view)
        }
        for subview in view.subviews {
            configureActiveGlass(in: subview, configured: configured)
        }
    }
}

/// Inner top-black smoke overlay: pitch black at the top dissolving smoothly
/// to completely transparent before the bottom third.
@MainActor
private final class SiriTopSmokeOverlayView: NSView {
    private let gradientLayer = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        gradientLayer.cornerRadius = 16.5
        gradientLayer.cornerCurve = .continuous
        gradientLayer.masksToBounds = true
        gradientLayer.startPoint = CGPoint(x: 0.5, y: 1.0) // top (non-flipped AppKit)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 0.0)   // bottom
        gradientLayer.colors = [
            NSColor.black.withAlphaComponent(0.84).cgColor,
            NSColor.black.withAlphaComponent(0.76).cgColor,
            NSColor.black.withAlphaComponent(0.52).cgColor,
            NSColor.black.withAlphaComponent(0.24).cgColor,
            NSColor.black.withAlphaComponent(0.06).cgColor,
            NSColor.black.withAlphaComponent(0.00).cgColor,
        ]
        gradientLayer.locations = [0.00, 0.16, 0.32, 0.48, 0.62, 0.72]
        layer?.addSublayer(gradientLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.frame = bounds.insetBy(dx: 1.5, dy: 1.5)
        CATransaction.commit()
    }
}

/// Top drag bar whose formatting buttons fade in only while hovered, keeping
/// the resting note completely clean and minimal.
@MainActor
private final class HoverRevealTopBar: NSView {
    private let controlsContainer: NSStackView
    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    init(buttons: [NSView]) {
        controlsContainer = NSStackView(views: buttons)
        controlsContainer.translatesAutoresizingMaskIntoConstraints = false
        controlsContainer.orientation = .horizontal
        controlsContainer.alignment = .centerY
        controlsContainer.distribution = .fill
        controlsContainer.spacing = 4
        controlsContainer.alphaValue = 0

        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(controlsContainer)
        NSLayoutConstraint.activate([
            controlsContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            controlsContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Prevent accidental clicks on invisible buttons when not hovered.
        guard isHovered else { return nil }
        return super.hitTest(point)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setHovered(false)
    }

    private func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        NSAnimationContext.runAnimationGroup { context in
            context.duration = hovered ? 0.14 : 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            controlsContainer.animator().alphaValue = hovered ? 1.0 : 0.0
        }
    }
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

/// Owns the single continuous note panel: Liquid Glass background, minimal
/// drag margin, markdown editor, compact formatting bar, and persistent
/// 7-day undo/redo history.
@MainActor
final class GlassNotePanelController: NSObject, NSWindowDelegate, NSTextViewDelegate {
    private let panel: GlassNotePanel
    private let textView: MarkdownNoteTextView
    private let history: NoteHistoryLog

    private var debounceTimer: Timer?
    private var frameDebounceTimer: Timer?
    private var pendingText: String?
    private var pendingSelectionBefore: NoteSelectionRange?
    private var pendingFrame: StickyNoteFrame?
    private var lastSyncedText: String
    private var isApplyingExternalContent = false
    private var isApplyingExternalFrame = false

    var onTextChange: ((String) -> Void)?
    var onFrameChange: ((StickyNoteFrame) -> Void)?

    var window: GlassNotePanel { panel }

    init(initialFrame: StickyNoteFrame, initialContent: String, historyFileURL: URL) {
        self.lastSyncedText = initialContent
        self.history = NoteHistoryLog(
            fileURL: historyFileURL,
            initialText: initialContent
        )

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
        let rootView = GlassNoteRootView(frame: NSRect(x: 0, y: 0, width: initialRect.width, height: initialRect.height))
        rootView.autoresizingMask = [.width, .height]
        panel.contentView = rootView

        let glassView = NSGlassEffectView()
        glassView.style = .regular
        glassView.tintColor = NSColor.black.withAlphaComponent(0.26)
        glassView.cornerRadius = 18
        if #available(macOS 27.0, *) {
            glassView.effectIsInteractive = true
        }
        glassView.translatesAutoresizingMaskIntoConstraints = false
        rootView.glassView = glassView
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
        NSLayoutConstraint.activate([
            containerView.leadingAnchor.constraint(equalTo: glassView.leadingAnchor),
            containerView.trailingAnchor.constraint(equalTo: glassView.trailingAnchor),
            containerView.topAnchor.constraint(equalTo: glassView.topAnchor),
            containerView.bottomAnchor.constraint(equalTo: glassView.bottomAnchor),
        ])

        // Dark-at-top → transparent-at-bottom inner smoke overlay.
        let topSmokeView = SiriTopSmokeOverlayView(frame: .zero)
        containerView.addSubview(topSmokeView)
        NSLayoutConstraint.activate([
            topSmokeView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            topSmokeView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            topSmokeView.topAnchor.constraint(equalTo: containerView.topAnchor),
            topSmokeView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
        ])

        // MARK: Hover-reveal top bar (Todo, Bullet, Bold appear on mouse hover)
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
        let boldButton = HoverIconButton(frame: .zero)
        Self.configureIconButton(
            boldButton,
            symbolName: "bold",
            tooltip: "Bold ** (Command B)",
            action: #selector(GlassNotePanelController.boldButtonClicked(_:))
        )

        let toolbarButtons = [todoButton, bulletButton, boldButton]
        for button in toolbarButtons {
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.widthAnchor.constraint(equalToConstant: 26).isActive = true
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        let topBar = HoverRevealTopBar(buttons: toolbarButtons)
        containerView.addSubview(topBar)

        // MARK: Full-height scroll view + editor (no bottom bar)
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
        let scrollHeight = max(0, initialRect.height - 28)
        editor.frame = NSRect(x: 0, y: 0, width: initialRect.width, height: scrollHeight)
        editor.autoresizingMask = [.width]
        containerView.addSubview(scrollView)

        textView = editor

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: containerView.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 30),

            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -4),
            scrollView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor, constant: -6),
        ])

        super.init()

        panel.delegate = self
        textView.delegate = self
        for button in [todoButton, bulletButton, boldButton] {
            button.target = self
        }

        textView.onRequestUndo = { [weak self] in
            self?.performUndo()
        }
        textView.onRequestRedo = { [weak self] in
            self?.performRedo()
        }
        textView.canUndoProvider = { [weak self] in
            guard let self else { return false }
            return self.pendingText != nil || self.history.canUndo
        }
        textView.canRedoProvider = { [weak self] in
            guard let self else { return false }
            return self.history.canRedo
        }
        textView.onBeforeStructuralEdit = { [weak self] in
            guard let self else { return }
            self.flushPendingTextChange()
            self.history.breakCoalescing()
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

    @objc private func todoButtonClicked(_ sender: NSButton) {
        textView.applyTodoToggle()
    }

    @objc private func bulletButtonClicked(_ sender: NSButton) {
        textView.applyBulletToggle()
    }

    @objc private func boldButtonClicked(_ sender: NSButton) {
        textView.applyBoldToggle()
    }

    // MARK: - Persistent Undo / Redo

    func performUndo() {
        flushPendingTextChange()
        guard let transition = history.undo() else { return }
        applyHistoryTransition(transition)
    }

    func performRedo() {
        flushPendingTextChange()
        guard let transition = history.redo() else { return }
        applyHistoryTransition(transition)
    }

    private func applyHistoryTransition(_ transition: NoteHistoryTransition) {
        isApplyingExternalContent = true
        textView.applyHistoryTransition(transition)
        lastSyncedText = transition.newText
        pendingText = nil
        pendingSelectionBefore = nil
        isApplyingExternalContent = false
        onTextChange?(transition.newText)
    }

    // MARK: - Sync from state

    func syncFrame(_ frame: StickyNoteFrame) {
        guard pendingFrame == nil else { return }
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
        (panel.contentView as? GlassNoteRootView)?.ensureActiveGlassAppearance(force: true)
    }

    func hidePanel() {
        panel.orderOut(nil)
    }

    func focusEditor() {
        panel.makeFirstResponder(textView)
    }

    // MARK: - Text changes (150ms debounce for snappy typing + word-level undo)

    func textView(
        _ textView: NSTextView,
        shouldChangeTextIn affectedCharRange: NSRange,
        replacementString: String?
    ) -> Bool {
        guard !isApplyingExternalContent else { return true }
        if pendingSelectionBefore == nil {
            pendingSelectionBefore = NoteSelectionRange(textView.selectedRange())
        }
        return true
    }

    func textDidChange(_ notification: Notification) {
        guard !isApplyingExternalContent else { return }
        guard let object = notification.object, (object as AnyObject) === textView else { return }

        pendingText = textView.string
        debounceTimer?.invalidate()
        debounceTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.flushPendingTextChange()
            }
        }
    }

    /// Flushes any pending text or frame changes immediately. Call before
    /// hiding, quitting, or running undo/redo.
    func flushPendingChanges() {
        flushPendingTextChange()
        flushPendingFrameChange()
    }

    func flushPendingTextChange() {
        debounceTimer?.invalidate()
        debounceTimer = nil
        guard let pendingText, pendingText != lastSyncedText else {
            self.pendingText = nil
            self.pendingSelectionBefore = nil
            return
        }
        let selBefore = pendingSelectionBefore ?? NoteSelectionRange(textView.selectedRange())
        let selAfter = NoteSelectionRange(textView.selectedRange())
        self.pendingText = nil
        self.pendingSelectionBefore = nil
        lastSyncedText = pendingText

        history.recordEdit(
            to: pendingText,
            selectionBefore: selBefore,
            selectionAfter: selAfter
        )
        onTextChange?(pendingText)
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
        onFrameChange?(pendingFrame)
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
}
