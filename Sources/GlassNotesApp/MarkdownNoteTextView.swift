import AppKit
import GlassNotesCore

/// Plain-text editor for the single continuous note.
///
/// Markdown styling is applied as attributes only (see
/// `reapplyMarkdownStyling()` / `restyleParagraphs(in:)`), so the underlying
/// characters never change. Undo/redo is handled by the persistent
/// `NoteHistoryLog` through `undo(_:)` / `redo(_:)` rather than `NSTextView`'s
/// ephemeral in-memory `NSUndoManager`.
@MainActor
final class MarkdownNoteTextView: NSTextView {
    private static let baseFontSize: CGFloat = 14

    var onRequestUndo: (() -> Void)?
    var onRequestRedo: (() -> Void)?
    var canUndoProvider: (() -> Bool)?
    var canRedoProvider: (() -> Bool)?
    var onBeforeStructuralEdit: (() -> Void)?

    private var isApplyingHistoryTransition = false

    // NSTextView's designated initializer must be overridden: calling
    // super.init(frame:) alone reaches the unimplemented
    // init(frame:textContainer:) and traps at runtime.
    override init(frame frameRect: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: textContainer)
        configureTextView()
    }

    convenience init() {
        // Build the text system explicitly: passing a nil text container
        // to the designated initializer leaves the view with no text
        // storage at all.
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(
            size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        )
        layoutManager.addTextContainer(textContainer)
        self.init(frame: .zero, textContainer: textContainer)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureTextView()
    }

    private func configureTextView() {
        drawsBackground = false
        isRichText = false
        allowsUndo = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        textContainerInset = NSSize(width: 14, height: 10)
        font = Self.baseParagraphFont
        textColor = .labelColor
        typingAttributes = baseAttributes
        if let textContainer {
            textContainer.widthTracksTextView = true
            textContainer.lineFragmentPadding = 0
        }
    }

    // MARK: - Persistent Undo / Redo

    @objc func undo(_ sender: Any?) {
        onRequestUndo?()
    }

    @objc func redo(_ sender: Any?) {
        onRequestRedo?()
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(undo(_:)) {
            return canUndoProvider?() ?? false
        }
        if menuItem.action == #selector(redo(_:)) {
            return canRedoProvider?() ?? false
        }
        return super.validateMenuItem(menuItem)
    }

    /// Applies an undo/redo patch directly to the text storage without
    /// triggering a new history entry and while keeping the viewport steady.
    func applyHistoryTransition(_ transition: NoteHistoryTransition) {
        guard let textStorage else { return }
        let fullLen = textStorage.length
        let range = transition.replacementRange
        guard range.location >= 0, range.location + range.length <= fullLen else {
            return
        }

        isApplyingHistoryTransition = true
        textStorage.beginEditing()
        textStorage.replaceCharacters(in: range, with: transition.replacementText)
        textStorage.endEditing()

        let insertedLen = (transition.replacementText as NSString).length
        let affectedRange = NSRange(location: range.location, length: insertedLen)
        restyleParagraphs(in: affectedRange)

        let totalLength = (string as NSString).length
        let clampedLoc = min(max(0, transition.newSelectedRange.location), totalLength)
        let clampedLen = min(max(0, transition.newSelectedRange.length), totalLength - clampedLoc)
        let sel = NSRange(location: clampedLoc, length: clampedLen)
        setSelectedRange(sel)
        scrollRangeToVisible(sel)
        isApplyingHistoryTransition = false
    }

    // MARK: - Base styling

    private static var baseParagraphFont: NSFont {
        NSFont.systemFont(ofSize: baseFontSize, weight: .regular)
    }

    private static var baseParagraphStyle: NSParagraphStyle {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 4
        paragraphStyle.lineBreakMode = .byWordWrapping
        return paragraphStyle
    }

    private var baseAttributes: [NSAttributedString.Key: Any] {
        [
            .font: Self.baseParagraphFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: Self.baseParagraphStyle,
        ]
    }

    // MARK: - Placeholder

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }

        let lineFragmentPadding = textContainer?.lineFragmentPadding ?? 0
        let placeholderRect = NSRect(
            x: textContainerInset.width + lineFragmentPadding,
            y: textContainerInset.height,
            width: max(0, bounds.width - textContainerInset.width * 2),
            height: 20
        )
        var attributes = baseAttributes
        attributes[.foregroundColor] = NSColor.tertiaryLabelColor
        ("Write a note..." as NSString).draw(in: placeholderRect, withAttributes: attributes)
    }

    // MARK: - Markdown styling

    /// Reapplies markdown attributes across the entire document.
    func reapplyMarkdownStyling() {
        guard let textStorage, textStorage.length > 0 else { return }
        applyStyling(to: NSRange(location: 0, length: textStorage.length))
    }

    /// Reapplies markdown attributes only for the paragraph(s) overlapping
    /// `range`, keeping typing O(edited line length) even on very long notes.
    func restyleParagraphs(in range: NSRange) {
        guard let textStorage, textStorage.length > 0 else { return }
        let ns = textStorage.string as NSString
        let clampedLoc = min(max(0, range.location), ns.length)
        let clampedEnd = min(max(clampedLoc, range.location + range.length), ns.length)
        let clampedRange = NSRange(location: clampedLoc, length: clampedEnd - clampedLoc)
        let paragraphRange = ns.paragraphRange(for: clampedRange)
        guard paragraphRange.length > 0 else { return }
        applyStyling(to: paragraphRange)
    }

    private func applyStyling(to range: NSRange) {
        guard let textStorage else { return }
        let fullLength = textStorage.length
        guard range.location >= 0, range.location + range.length <= fullLength, range.length > 0 else {
            return
        }

        let ns = textStorage.string as NSString
        let slice = ns.substring(with: range)
        let tokens = MarkdownStyleTokenizer.tokenize(slice)

        textStorage.beginEditing()
        textStorage.setAttributes(baseAttributes, range: range)

        for token in tokens {
            let tokenRange = NSRange(
                location: range.location + token.range.location,
                length: token.range.length
            )
            guard tokenRange.location >= range.location,
                  tokenRange.length > 0,
                  tokenRange.location + tokenRange.length <= range.location + range.length
            else { continue }

            var attributes: [NSAttributedString.Key: Any] = [:]
            switch token.kind {
            case .heading1:
                attributes[.font] = NSFont.systemFont(ofSize: 19, weight: .bold)
            case .heading2:
                attributes[.font] = NSFont.systemFont(ofSize: 16.5, weight: .semibold)
            case .heading3:
                attributes[.font] = NSFont.systemFont(ofSize: 15, weight: .semibold)
            case .syntaxMarker:
                attributes[.foregroundColor] = NSColor.tertiaryLabelColor
            case .bulletMarker:
                attributes[.font] = NSFont.systemFont(ofSize: Self.baseFontSize, weight: .semibold)
                attributes[.foregroundColor] = NSColor.secondaryLabelColor
            case .checkboxUnchecked:
                attributes[.font] = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .semibold)
                attributes[.foregroundColor] = NSColor.controlAccentColor
            case .checkboxChecked:
                attributes[.font] = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .semibold)
                attributes[.foregroundColor] = NSColor.systemGreen
            case .completedTaskBody:
                attributes[.foregroundColor] = NSColor.tertiaryLabelColor
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            case .bold:
                attributes[.font] = NSFont.systemFont(ofSize: Self.baseFontSize, weight: .bold)
            case .italic:
                attributes[.font] = NSFontManager.shared.convert(
                    Self.baseParagraphFont,
                    toHaveTrait: .italicFontMask
                )
            case .inlineCode:
                break
            }
            if !attributes.isEmpty {
                textStorage.addAttributes(attributes, range: tokenRange)
            }
        }

        textStorage.endEditing()
        typingAttributes = baseAttributes
    }

    // MARK: - Text changes

    override func didChangeText() {
        if !isApplyingHistoryTransition {
            let edited = textStorage?.editedRange ?? NSRange(location: 0, length: 0)
            if edited.location != NSNotFound {
                restyleParagraphs(in: edited)
            } else {
                reapplyMarkdownStyling()
            }
        }
        super.didChangeText()
    }

    override func paste(_ sender: Any?) {
        onBeforeStructuralEdit?()
        super.paste(sender)
    }

    /// Applies a structured markdown edit as its own discrete undo step.
    func applyMarkdownEdit(_ edit: MarkdownEditResult) {
        let replacementRange = edit.replacementRange
        guard replacementRange.location != NSNotFound,
              replacementRange.location >= 0,
              replacementRange.length >= 0,
              replacementRange.location + replacementRange.length <= (string as NSString).length
        else { return }

        onBeforeStructuralEdit?()

        guard shouldChangeText(in: replacementRange, replacementString: edit.replacementText) else {
            return
        }
        textStorage?.replaceCharacters(in: replacementRange, with: edit.replacementText)
        didChangeText()

        let newRange = edit.newSelectedRange
        let totalLength = (string as NSString).length
        let clampedLocation = min(max(0, newRange.location), totalLength)
        let clampedLength = min(max(0, newRange.length), totalLength - clampedLocation)
        setSelectedRange(NSRange(location: clampedLocation, length: clampedLength))
        onBeforeStructuralEdit?()
    }

    override func insertNewline(_ sender: Any?) {
        if let edit = MarkdownLineEditor.handleNewline(in: string, selectedRange: selectedRange) {
            applyMarkdownEdit(edit)
        } else {
            super.insertNewline(sender)
        }
    }

    // MARK: - Toolbar / keyboard helper actions

    func applyTodoToggle() {
        applyMarkdownEdit(MarkdownLineEditor.toggleTodo(in: string, selectedRange: selectedRange))
    }

    func applyBulletToggle() {
        applyMarkdownEdit(MarkdownLineEditor.toggleBullet(in: string, selectedRange: selectedRange))
    }

    func applyHeadingToggle() {
        applyMarkdownEdit(MarkdownLineEditor.toggleHeading(in: string, selectedRange: selectedRange))
    }

    func applyBoldToggle() {
        applyMarkdownEdit(
            MarkdownLineEditor.toggleInlineWrap(in: string, selectedRange: selectedRange, marker: "**")
        )
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        if toggleCheckboxIfClicked(with: event) {
            return
        }
        super.mouseDown(with: event)
    }

    /// Toggles a todo checkbox when the click lands on a glyph of a todo
    /// line. Empty space to the right of the line's last glyph does not
    /// count as a hit, so ordinary caret placement still works.
    private func toggleCheckboxIfClicked(with event: NSEvent) -> Bool {
        guard !string.isEmpty,
              let layoutManager,
              let textContainer
        else { return false }

        let pointInView = convert(event.locationInWindow, from: nil)
        let containerOrigin = NSPoint(
            x: textContainerInset.width + textContainer.lineFragmentPadding,
            y: textContainerInset.height
        )
        let pointInContainer = NSPoint(
            x: pointInView.x - containerOrigin.x,
            y: pointInView.y - containerOrigin.y
        )

        var fractionOfDistance: CGFloat = 0
        let characterIndex = layoutManager.characterIndex(
            for: pointInContainer,
            in: textContainer,
            fractionOfDistanceBetweenInsertionPoints: &fractionOfDistance
        )
        let textLength = (string as NSString).length
        guard characterIndex < textLength, textLength > 0 else { return false }

        let glyphIndex = layoutManager.glyphIndexForCharacter(at: characterIndex)
        let glyphCount = layoutManager.numberOfGlyphs
        guard glyphIndex < glyphCount, glyphCount > 0 else { return false }

        var lineGlyphRange = NSRange(location: 0, length: 0)
        let lineUsedRect = layoutManager.lineFragmentUsedRect(
            forGlyphAt: glyphIndex,
            effectiveRange: &lineGlyphRange
        )
        guard lineGlyphRange.length > 0,
              pointInContainer.x <= lineUsedRect.maxX,
              pointInContainer.y >= lineUsedRect.minY,
              pointInContainer.y <= lineUsedRect.maxY
        else { return false }

        guard let edit = MarkdownLineEditor.toggleCheckbox(atUTF16Index: characterIndex, in: string) else {
            return false
        }
        applyMarkdownEdit(edit)
        return true
    }

    // MARK: - Key equivalents

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }

        let hasShift = event.modifierFlags.contains(.shift)
        let characters = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Persistent Undo / Redo.
        if characters == "z" {
            if hasShift {
                redo(nil)
            } else {
                undo(nil)
            }
            return true
        }

        // Custom markdown shortcuts.
        if !hasShift && characters == "l" {
            applyTodoToggle()
            return true
        }
        if !hasShift && characters == "b" {
            applyBoldToggle()
            return true
        }
        // Command+Shift+8: keycode 28 is the ANSI "8" position; on a Spanish
        // ISO layout that key yields "(" with Shift, so accept either.
        if hasShift && (characters == "8" || event.keyCode == 28) {
            applyBulletToggle()
            return true
        }
        if hasShift && characters == "h" {
            applyHeadingToggle()
            return true
        }

        // Everything else (Command+A/C/V/X/W/Q, ...) falls through to AppKit.
        return super.performKeyEquivalent(with: event)
    }
}
