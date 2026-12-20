import Foundation

@testable import GlassNotesCore

// This environment's Command Line Tools ship Swift Testing but no
// XCTest module, so the test bodies below run under XCTest when that
// module is available and under Swift Testing otherwise. The small
// assertion shims in the `#else` branch only exist in the second case.
#if canImport(XCTest)
import XCTest
#else
import Testing

func XCTAssertEqual<T: Equatable>(_ expression1: T, _ expression2: T) {
    if expression1 != expression2 {
        Issue.record("XCTAssertEqual failed: \(expression1) is not equal to \(expression2)")
    }
}

func XCTAssertNotEqual<T: Equatable>(_ expression1: T, _ expression2: T) {
    if expression1 == expression2 {
        Issue.record("XCTAssertNotEqual failed: \(expression1) is equal to \(expression2)")
    }
}

func XCTAssertTrue(_ expression: Bool) {
    if !expression {
        Issue.record("XCTAssertTrue failed")
    }
}

func XCTAssertFalse(_ expression: Bool) {
    if expression {
        Issue.record("XCTAssertFalse failed")
    }
}

func XCTAssertNil<T>(_ expression: T?) {
    if expression != nil {
        Issue.record("XCTAssertNil failed: \(String(describing: expression)) is not nil")
    }
}

func XCTAssertNotNil<T>(_ expression: T?, _ message: String = "") {
    if expression == nil {
        Issue.record("XCTAssertNotNil failed \(message)")
    }
}

func XCTAssertGreaterThanOrEqual<T: Comparable>(_ expression1: T, _ expression2: T) {
    if expression1 < expression2 {
        Issue.record("XCTAssertGreaterThanOrEqual failed: \(expression1) is less than \(expression2)")
    }
}

func XCTAssertLessThanOrEqual<T: Comparable>(_ expression1: T, _ expression2: T, _ message: String = "") {
    if expression1 > expression2 {
        Issue.record("XCTAssertLessThanOrEqual failed: \(expression1) is greater than \(expression2) \(message)")
    }
}

func XCTAssertNoThrow(_ expression: @autoclosure () throws -> Void) {
    do {
        try expression()
    } catch {
        Issue.record("XCTAssertNoThrow failed: \(error)")
    }
}
#endif

/// All test bodies, shared by the XCTest and Swift Testing wrappers at
/// the bottom of this file.
final class GlassNotesCoreTestImpl {

    // MARK: - Shared fixtures and helpers

    private let screen = StickyNoteFrame(x: 0, y: 0, width: 1000, height: 800)
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let later = Date(timeIntervalSince1970: 1_700_000_100)

    private func applying(_ result: MarkdownEditResult, to text: String) -> String {
        (text as NSString).replacingCharacters(in: result.replacementRange, with: result.replacementText)
    }

    private func substring(_ text: String, _ range: NSRange) -> String {
        (text as NSString).substring(with: range)
    }

    private func cursor(_ location: Int) -> NSRange {
        NSRange(location: location, length: 0)
    }

    // MARK: - SingleNoteReducer

    func testFrameConstantsAndHelpers() {
        XCTAssertEqual(StickyNoteFrame.defaultWidth, 300)
        XCTAssertEqual(StickyNoteFrame.defaultHeight, 320)
        XCTAssertEqual(StickyNoteFrame.minWidth, 240)
        XCTAssertEqual(StickyNoteFrame.minHeight, 190)
        XCTAssertEqual(
            StickyNoteFrame.centered(in: screen),
            StickyNoteFrame(x: 350, y: 240, width: 300, height: 320)
        )
        XCTAssertEqual(
            StickyNoteFrame(x: 10, y: 20, width: 100, height: 50).clampedToMinSize(),
            StickyNoteFrame(x: 10, y: 20, width: 240, height: 190)
        )
    }

    func testSingleNoteToggleVisibilityAndShowHide() {
        var state = SingleNoteState()
        XCTAssertEqual(
            SingleNoteReducer.reduce(&state, action: .toggleVisibility(screenVisibleFrame: screen)),
            .persistMetadata
        )
        XCTAssertEqual(state.visibility, .visible)
        XCTAssertEqual(state.frame, StickyNoteFrame(x: 350, y: 240, width: 300, height: 320))

        XCTAssertEqual(
            SingleNoteReducer.reduce(&state, action: .show(screenVisibleFrame: screen)),
            .none
        )

        XCTAssertEqual(
            SingleNoteReducer.reduce(&state, action: .hide),
            .persistMetadata
        )
        XCTAssertEqual(state.visibility, .hidden)

        XCTAssertEqual(SingleNoteReducer.reduce(&state, action: .hide), .none)
    }

    func testSingleNoteUpdateContentAndFrame() {
        var state = SingleNoteState(
            visibility: .visible,
            frame: StickyNoteFrame(x: 10, y: 20, width: 300, height: 320),
            markdownContent: "old",
            updatedAt: now
        )
        XCTAssertEqual(
            SingleNoteReducer.reduce(&state, action: .updateContent(markdownContent: "old", now: later)),
            .none
        )
        XCTAssertEqual(state.updatedAt, now)

        XCTAssertEqual(
            SingleNoteReducer.reduce(&state, action: .updateContent(markdownContent: "new", now: later)),
            .persistContentAndMetadata
        )
        XCTAssertEqual(state.markdownContent, "new")
        XCTAssertEqual(state.updatedAt, later)

        XCTAssertEqual(
            SingleNoteReducer.reduce(&state, action: .updateFrame(frame: StickyNoteFrame(x: 50, y: 60, width: 100, height: 100))),
            .persistMetadata
        )
        XCTAssertEqual(state.frame, StickyNoteFrame(x: 50, y: 60, width: 240, height: 190))

        XCTAssertEqual(
            SingleNoteReducer.reduce(&state, action: .updateFrame(frame: StickyNoteFrame(x: 50, y: 60, width: 10, height: 10))),
            .none
        )
    }

    // MARK: - File store

    private var tempDirectories: [URL] = []

    func cleanupTempDirectories() {
        for url in tempDirectories {
            try? FileManager.default.removeItem(at: url)
        }
        tempDirectories.removeAll()
    }

    private func makeStore() -> StickyNoteFileStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlassNotesCoreTests-\(UUID().uuidString)", isDirectory: true)
        tempDirectories.append(url)
        return StickyNoteFileStore(baseDirectoryURL: url)
    }

    func testFileStoreURLsAndDefaultDirectory() {
        let store = makeStore()
        XCTAssertEqual(
            store.noteFileURL,
            store.baseDirectoryURL.appendingPathComponent("note.md", isDirectory: false)
        )
        XCTAssertEqual(
            store.stateFileURL,
            store.baseDirectoryURL.appendingPathComponent("state.json", isDirectory: false)
        )
        XCTAssertEqual(
            store.historyFileURL,
            store.baseDirectoryURL.appendingPathComponent("history.jsonl", isDirectory: false)
        )
        let defaultURL = StickyNoteFileStore.defaultDirectoryURL()
        XCTAssertEqual(defaultURL.lastPathComponent, "GlassNotes")
        XCTAssertTrue(defaultURL.path.contains("Application Support"))
    }

    func testFileStoreLoadsDefaultWhenEmpty() throws {
        let store = makeStore()
        let loaded = try store.loadState()
        XCTAssertEqual(loaded.visibility, .hidden)
        XCTAssertNil(loaded.frame)
        XCTAssertEqual(loaded.markdownContent, "")
    }

    func testFileStoreRoundTripWritesNoteAndState() throws {
        let store = makeStore()
        let state = SingleNoteState(
            visibility: .visible,
            frame: StickyNoteFrame(x: 10, y: 20, width: 320, height: 400),
            markdownContent: "# Café ç\n\n- [ ] buy 😀 milk",
            updatedAt: now
        )
        try store.save(state: state)

        XCTAssertEqual(try String(contentsOf: store.noteFileURL, encoding: .utf8), state.markdownContent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.stateFileURL.path))
        XCTAssertEqual(try store.loadState(), state)
    }

    func testFileStoreMigratesLegacyBoardLayoutAndMergesNotes() throws {
        let store = makeStore()
        try FileManager.default.createDirectory(at: store.legacyNotesDirectoryURL, withIntermediateDirectories: true)

        let id1 = UUID()
        let id2 = UUID()
        let layoutJSON = """
        {
          "activeNoteId": { "rawValue": "\(id2.uuidString)" },
          "visibility": "visible",
          "notes": [
            {
              "id": { "rawValue": "\(id1.uuidString)" },
              "frame": { "x": 10, "y": 20, "width": 300, "height": 320 },
              "createdAt": "2026-12-20T10:00:00Z",
              "updatedAt": "2026-12-20T10:00:00Z"
            },
            {
              "id": { "rawValue": "\(id2.uuidString)" },
              "frame": { "x": 44, "y": 55, "width": 310, "height": 330 },
              "createdAt": "2026-12-20T11:00:00Z",
              "updatedAt": "2026-12-20T11:00:00Z"
            }
          ]
        }
        """
        try layoutJSON.write(to: store.legacyLayoutFileURL, atomically: true, encoding: .utf8)
        try "First note".write(
            to: store.legacyNotesDirectoryURL.appendingPathComponent("\(id1.uuidString.lowercased()).md"),
            atomically: true,
            encoding: .utf8
        )
        try "Second note".write(
            to: store.legacyNotesDirectoryURL.appendingPathComponent("\(id2.uuidString.lowercased()).md"),
            atomically: true,
            encoding: .utf8
        )

        let migrated = try store.loadState()
        XCTAssertEqual(migrated.visibility, .visible)
        XCTAssertEqual(migrated.frame, StickyNoteFrame(x: 44, y: 55, width: 310, height: 330))
        XCTAssertEqual(migrated.markdownContent, "First note\n\n---\n\nSecond note")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.noteFileURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.stateFileURL.path))
    }

    // MARK: - NotePatch & NoteHistoryLog

    func testNotePatchHandlesUnicodeAndEmojiSurrogatePairs() {
        let oldText = "hello 😀 café"
        let newText = "hello 😁 café!"
        let patch = NotePatch.compute(from: oldText, to: newText)
        let applied = patch.apply(to: oldText)
        XCTAssertEqual(applied?.text, newText)
        let reverted = patch.revert(from: newText)
        XCTAssertEqual(reverted?.text, oldText)
    }

    func testNoteHistoryUndoRedoPersistsAcrossReload() {
        let store = makeStore()
        let log = NoteHistoryLog(fileURL: store.historyFileURL, initialText: "start", now: now)

        log.recordEdit(
            to: "start one",
            selectionBefore: NoteSelectionRange(location: 5, length: 0),
            selectionAfter: NoteSelectionRange(location: 9, length: 0),
            now: now.addingTimeInterval(2)
        )
        log.recordEdit(
            to: "start one two",
            selectionBefore: NoteSelectionRange(location: 9, length: 0),
            selectionAfter: NoteSelectionRange(location: 13, length: 0),
            now: now.addingTimeInterval(4)
        )

        // Reload as if the app quit and relaunched.
        let reloaded = NoteHistoryLog(fileURL: store.historyFileURL, initialText: "start one two", now: now.addingTimeInterval(5))
        XCTAssertTrue(reloaded.canUndo)
        let firstUndo = reloaded.undo(now: now.addingTimeInterval(6))
        XCTAssertEqual(firstUndo?.newText, "start one")
        XCTAssertEqual(firstUndo?.newSelectedRange, NSRange(location: 9, length: 0))

        // Reload while undone — redo cursor must also persist!
        let reloadedUndone = NoteHistoryLog(fileURL: store.historyFileURL, initialText: "start one", now: now.addingTimeInterval(7))
        XCTAssertTrue(reloadedUndone.canUndo)
        XCTAssertTrue(reloadedUndone.canRedo)

        let redone = reloadedUndone.redo(now: now.addingTimeInterval(8))
        XCTAssertEqual(redone?.newText, "start one two")
        XCTAssertEqual(redone?.newSelectedRange, NSRange(location: 13, length: 0))
    }

    func testNoteHistoryCoalescesRapidTypingAndRespectsBreak() {
        let store = makeStore()
        let log = NoteHistoryLog(fileURL: store.historyFileURL, initialText: "", now: now)
        log.recordEdit(to: "a", selectionBefore: NoteSelectionRange(location: 0, length: 0), selectionAfter: NoteSelectionRange(location: 1, length: 0), now: now.addingTimeInterval(0.1))
        log.recordEdit(to: "ab", selectionBefore: NoteSelectionRange(location: 1, length: 0), selectionAfter: NoteSelectionRange(location: 2, length: 0), now: now.addingTimeInterval(0.2))
        log.recordEdit(to: "abc", selectionBefore: NoteSelectionRange(location: 2, length: 0), selectionAfter: NoteSelectionRange(location: 3, length: 0), now: now.addingTimeInterval(0.3))
        XCTAssertEqual(log.undoCount, 1)

        log.breakCoalescing()
        log.recordEdit(to: "abcd", selectionBefore: NoteSelectionRange(location: 3, length: 0), selectionAfter: NoteSelectionRange(location: 4, length: 0), now: now.addingTimeInterval(0.35))
        XCTAssertEqual(log.undoCount, 2)
        XCTAssertEqual(log.undo()?.newText, "abc")
        XCTAssertEqual(log.undo()?.newText, "")
    }

    func testNoteHistorySevenDayRetentionPrunesOldEntriesCleanly() {
        let store = makeStore()
        let eightDaysAgo = now.addingTimeInterval(-8 * 24 * 60 * 60)
        let twoDaysAgo = now.addingTimeInterval(-2 * 24 * 60 * 60)

        let log = NoteHistoryLog(fileURL: store.historyFileURL, initialText: "day0", now: eightDaysAgo)
        log.recordEdit(
            to: "day0 old",
            selectionBefore: NoteSelectionRange(location: 4, length: 0),
            selectionAfter: NoteSelectionRange(location: 8, length: 0),
            now: eightDaysAgo.addingTimeInterval(60),
            breakCoalescing: true
        )
        log.recordEdit(
            to: "day0 old recent",
            selectionBefore: NoteSelectionRange(location: 8, length: 0),
            selectionAfter: NoteSelectionRange(location: 15, length: 0),
            now: twoDaysAgo,
            breakCoalescing: true
        )

        // Reload at `now` triggers 7-day pruning.
        let reloaded = NoteHistoryLog(fileURL: store.historyFileURL, initialText: "day0 old recent", now: now)
        XCTAssertEqual(reloaded.undoCount, 1)
        XCTAssertEqual(reloaded.undo(now: now)?.newText, "day0 old")
        XCTAssertNil(reloaded.undo(now: now))
    }

    func testNoteHistoryReconcilesExternalEditAndCorruptTrailingLine() throws {
        let store = makeStore()
        let log = NoteHistoryLog(fileURL: store.historyFileURL, initialText: "v1", now: now)
        log.recordEdit(
            to: "v2",
            selectionBefore: NoteSelectionRange(location: 0, length: 2),
            selectionAfter: NoteSelectionRange(location: 2, length: 0),
            now: now.addingTimeInterval(2)
        )
        // Simulate a truncated/corrupt trailing JSONL line.
        let corrupted = try String(contentsOf: store.historyFileURL, encoding: .utf8) + "{\"t\":\"p\",\"bad"
        try corrupted.write(to: store.historyFileURL, atomically: true, encoding: .utf8)

        // External edit changed note.md to "v3".
        let reloaded = NoteHistoryLog(fileURL: store.historyFileURL, initialText: "v3", now: now.addingTimeInterval(5))
        XCTAssertEqual(reloaded.text, "v3")
        XCTAssertEqual(reloaded.undo()?.newText, "v2")
        XCTAssertEqual(reloaded.undo()?.newText, "v1")
    }

    // MARK: - MarkdownLineEditor: todo

    func testToggleTodoCyclesPlainUncheckedCheckedPlain() {
        let text = "hello"
        let plain = MarkdownLineEditor.toggleTodo(in: text, selectedRange: cursor(5))
        XCTAssertEqual(applying(plain, to: text), "- [ ] hello")
        XCTAssertEqual(plain.replacementRange, NSRange(location: 0, length: 5))
        XCTAssertEqual(plain.newSelectedRange, cursor(11))

        let unchecked = MarkdownLineEditor.toggleTodo(in: "- [ ] task", selectedRange: cursor(10))
        XCTAssertEqual(applying(unchecked, to: "- [ ] task"), "- [x] task")
        XCTAssertEqual(unchecked.newSelectedRange, cursor(10))

        let checked = MarkdownLineEditor.toggleTodo(in: "- [x] done", selectedRange: cursor(10))
        XCTAssertEqual(applying(checked, to: "- [x] done"), "done")
        XCTAssertEqual(checked.newSelectedRange, cursor(4))

        let capital = MarkdownLineEditor.toggleTodo(in: "- [X] done", selectedRange: cursor(10))
        XCTAssertEqual(applying(capital, to: "- [X] done"), "done")
    }

    func testToggleTodoConvertsBulletsAndPreservesIndent() {
        let dash = MarkdownLineEditor.toggleTodo(in: "- bullet", selectedRange: cursor(8))
        XCTAssertEqual(applying(dash, to: "- bullet"), "- [ ] bullet")
        XCTAssertEqual(dash.newSelectedRange, cursor(12))

        let star = MarkdownLineEditor.toggleTodo(in: "* bullet", selectedRange: cursor(8))
        XCTAssertEqual(applying(star, to: "* bullet"), "- [ ] bullet")

        let indented = MarkdownLineEditor.toggleTodo(in: "  - [ ] task", selectedRange: cursor(12))
        XCTAssertEqual(applying(indented, to: "  - [ ] task"), "  - [x] task")
        XCTAssertEqual(indented.newSelectedRange, cursor(12))

        let tabbed = MarkdownLineEditor.toggleTodo(in: "\thello", selectedRange: cursor(6))
        XCTAssertEqual(applying(tabbed, to: "\thello"), "\t- [ ] hello")
        XCTAssertEqual(tabbed.newSelectedRange, cursor(12))
    }

    func testToggleTodoOnEmptyTextInsertsUncheckedItem() {
        let result = MarkdownLineEditor.toggleTodo(in: "", selectedRange: cursor(0))
        XCTAssertEqual(applying(result, to: ""), "- [ ] ")
        XCTAssertEqual(result.newSelectedRange, cursor(6))
    }

    func testToggleTodoAppliesIndependentlyToEveryCoveredLine() {
        let text = "- [ ] one\nplain\n- [x] three"
        let result = MarkdownLineEditor.toggleTodo(
            in: text,
            selectedRange: NSRange(location: 0, length: (text as NSString).length)
        )
        XCTAssertEqual(applying(result, to: text), "- [x] one\n- [ ] plain\nthree")
        XCTAssertEqual(result.newSelectedRange, NSRange(location: 6, length: 21))
    }

    func testToggleTodoOnlyTouchesSelectedMiddleLine() {
        let text = "a\nhello\nb"
        let result = MarkdownLineEditor.toggleTodo(
            in: text,
            selectedRange: NSRange(location: 2, length: 5)
        )
        XCTAssertEqual(applying(result, to: text), "a\n- [ ] hello\nb")
        XCTAssertEqual(result.replacementRange, NSRange(location: 2, length: 5))
        XCTAssertEqual(result.newSelectedRange, NSRange(location: 8, length: 5))
    }

    func testToggleTodoSelectionEndingAtLineStartExcludesNextLine() {
        let text = "- [ ] a\n- [ ] b"
        // Selection covers "- [ ] a\n" (ends at the start of line 2).
        let result = MarkdownLineEditor.toggleTodo(
            in: text,
            selectedRange: NSRange(location: 0, length: 8)
        )
        XCTAssertEqual(applying(result, to: text), "- [x] a\n- [ ] b")
    }

    func testToggleTodoUsesExactUTF16OffsetsWithEmojiAndAccents() {
        let text = "😀 café"
        XCTAssertEqual((text as NSString).length, 7)
        let result = MarkdownLineEditor.toggleTodo(in: text, selectedRange: cursor(7))
        XCTAssertEqual(applying(result, to: text), "- [ ] 😀 café")
        XCTAssertEqual(result.newSelectedRange, cursor(13))

        let textWithC = "çà"
        let toggled = MarkdownLineEditor.toggleTodo(in: textWithC, selectedRange: cursor(2))
        XCTAssertEqual(applying(toggled, to: textWithC), "- [ ] çà")
        XCTAssertEqual(toggled.newSelectedRange, cursor(8))
    }

    // MARK: - MarkdownLineEditor: bullet

    func testToggleBulletAddsAndRemovesDashBullet() {
        let added = MarkdownLineEditor.toggleBullet(in: "hello", selectedRange: cursor(5))
        XCTAssertEqual(applying(added, to: "hello"), "- hello")
        XCTAssertEqual(added.newSelectedRange, cursor(7))

        let removed = MarkdownLineEditor.toggleBullet(in: "- hello", selectedRange: cursor(7))
        XCTAssertEqual(applying(removed, to: "- hello"), "hello")
        XCTAssertEqual(removed.newSelectedRange, cursor(5))
    }

    func testToggleBulletConvertsTodoAndStarToDashBullet() {
        let unchecked = MarkdownLineEditor.toggleBullet(in: "- [ ] task", selectedRange: cursor(10))
        XCTAssertEqual(applying(unchecked, to: "- [ ] task"), "- task")
        XCTAssertEqual(unchecked.newSelectedRange, cursor(6))

        let checked = MarkdownLineEditor.toggleBullet(in: "- [x] done", selectedRange: cursor(10))
        XCTAssertEqual(applying(checked, to: "- [x] done"), "- done")

        let star = MarkdownLineEditor.toggleBullet(in: "* item", selectedRange: cursor(6))
        XCTAssertEqual(applying(star, to: "* item"), "- item")
        XCTAssertEqual(star.newSelectedRange, cursor(6))
    }

    func testToggleBulletPreservesIndent() {
        let result = MarkdownLineEditor.toggleBullet(in: "  - item", selectedRange: cursor(8))
        XCTAssertEqual(applying(result, to: "  - item"), "  item")
        XCTAssertEqual(result.newSelectedRange, cursor(6))
    }

    func testToggleBulletRemovesFromAllLinesWhenEveryLineIsBullet() {
        let text = "- a\n- b"
        let result = MarkdownLineEditor.toggleBullet(
            in: text,
            selectedRange: NSRange(location: 0, length: (text as NSString).length)
        )
        XCTAssertEqual(applying(result, to: text), "a\nb")
        XCTAssertEqual(result.newSelectedRange, NSRange(location: 0, length: 3))
    }

    func testToggleBulletConvertsAllLinesWhenMixed() {
        let text = "- a\nplain"
        let result = MarkdownLineEditor.toggleBullet(
            in: text,
            selectedRange: NSRange(location: 0, length: (text as NSString).length)
        )
        XCTAssertEqual(applying(result, to: text), "- a\n- plain")
        XCTAssertEqual(result.newSelectedRange, NSRange(location: 2, length: 9))
    }

    func testToggleBulletOnEmptyText() {
        let result = MarkdownLineEditor.toggleBullet(in: "", selectedRange: cursor(0))
        XCTAssertEqual(applying(result, to: ""), "- ")
        XCTAssertEqual(result.newSelectedRange, cursor(2))
    }

    // MARK: - MarkdownLineEditor: heading

    func testToggleHeadingCyclesPlainH1H2Plain() {
        let plain = MarkdownLineEditor.toggleHeading(in: "Title", selectedRange: cursor(5))
        XCTAssertEqual(applying(plain, to: "Title"), "# Title")
        XCTAssertEqual(plain.newSelectedRange, cursor(7))

        let h1 = MarkdownLineEditor.toggleHeading(in: "# Title", selectedRange: cursor(7))
        XCTAssertEqual(applying(h1, to: "# Title"), "## Title")
        XCTAssertEqual(h1.newSelectedRange, cursor(8))

        let h2 = MarkdownLineEditor.toggleHeading(in: "## Title", selectedRange: cursor(8))
        XCTAssertEqual(applying(h2, to: "## Title"), "Title")
        XCTAssertEqual(h2.newSelectedRange, cursor(5))
    }

    func testToggleHeadingStripsDeeperExistingLevelsToPlain() {
        let h3 = MarkdownLineEditor.toggleHeading(in: "### Title", selectedRange: cursor(9))
        XCTAssertEqual(applying(h3, to: "### Title"), "Title")

        let h6 = MarkdownLineEditor.toggleHeading(in: "###### Title", selectedRange: cursor(12))
        XCTAssertEqual(applying(h6, to: "###### Title"), "Title")
    }

    func testToggleHeadingPreservesIndentAndRequiresSpaceAfterHashes() {
        let indented = MarkdownLineEditor.toggleHeading(in: "  ## Title", selectedRange: cursor(10))
        XCTAssertEqual(applying(indented, to: "  ## Title"), "  Title")
        XCTAssertEqual(indented.newSelectedRange, cursor(7))

        let noSpace = MarkdownLineEditor.toggleHeading(in: "#tag", selectedRange: cursor(4))
        XCTAssertEqual(applying(noSpace, to: "#tag"), "# #tag")
    }

    func testToggleHeadingCyclesEachCoveredLineIndependently() {
        let text = "One\n# Two"
        let result = MarkdownLineEditor.toggleHeading(
            in: text,
            selectedRange: NSRange(location: 0, length: (text as NSString).length)
        )
        XCTAssertEqual(applying(result, to: text), "# One\n## Two")
        XCTAssertEqual(result.newSelectedRange, NSRange(location: 2, length: 10))
    }

    // MARK: - MarkdownLineEditor: inline wrap

    func testToggleInlineWrapWithEmptySelectionInsertsMarkerPair() {
        let result = MarkdownLineEditor.toggleInlineWrap(
            in: "ab",
            selectedRange: cursor(1),
            marker: "**"
        )
        XCTAssertEqual(result.replacementRange, cursor(1))
        XCTAssertEqual(result.replacementText, "****")
        XCTAssertEqual(result.newSelectedRange, cursor(3))
        XCTAssertEqual(applying(result, to: "ab"), "a****b")

        let code = MarkdownLineEditor.toggleInlineWrap(
            in: "ab",
            selectedRange: cursor(1),
            marker: "`"
        )
        XCTAssertEqual(applying(code, to: "ab"), "a``b")
        XCTAssertEqual(code.newSelectedRange, cursor(2))
    }

    func testToggleInlineWrapWrapsSelectionAndKeepsInnerSelected() {
        let bold = MarkdownLineEditor.toggleInlineWrap(
            in: "hello world",
            selectedRange: NSRange(location: 0, length: 5),
            marker: "**"
        )
        XCTAssertEqual(applying(bold, to: "hello world"), "**hello** world")
        XCTAssertEqual(bold.newSelectedRange, NSRange(location: 2, length: 5))

        let italic = MarkdownLineEditor.toggleInlineWrap(
            in: "say hello now",
            selectedRange: NSRange(location: 4, length: 5),
            marker: "*"
        )
        XCTAssertEqual(applying(italic, to: "say hello now"), "say *hello* now")
        XCTAssertEqual(italic.newSelectedRange, NSRange(location: 5, length: 5))

        let code = MarkdownLineEditor.toggleInlineWrap(
            in: "let x",
            selectedRange: NSRange(location: 4, length: 1),
            marker: "`"
        )
        XCTAssertEqual(applying(code, to: "let x"), "let `x`")
        XCTAssertEqual(code.newSelectedRange, NSRange(location: 5, length: 1))
    }

    func testToggleInlineWrapUnwrapsWhenSelectionIncludesMarkers() {
        let result = MarkdownLineEditor.toggleInlineWrap(
            in: "**hello**",
            selectedRange: NSRange(location: 0, length: 9),
            marker: "**"
        )
        XCTAssertEqual(result.replacementRange, NSRange(location: 0, length: 9))
        XCTAssertEqual(result.replacementText, "hello")
        XCTAssertEqual(result.newSelectedRange, NSRange(location: 0, length: 5))
        XCTAssertEqual(applying(result, to: "**hello**"), "hello")
    }

    func testToggleInlineWrapUnwrapsWhenMarkersSurroundSelection() {
        let bold = MarkdownLineEditor.toggleInlineWrap(
            in: "**hello**",
            selectedRange: NSRange(location: 2, length: 5),
            marker: "**"
        )
        XCTAssertEqual(bold.replacementRange, NSRange(location: 0, length: 9))
        XCTAssertEqual(bold.replacementText, "hello")
        XCTAssertEqual(bold.newSelectedRange, NSRange(location: 0, length: 5))
        XCTAssertEqual(applying(bold, to: "**hello**"), "hello")

        let italic = MarkdownLineEditor.toggleInlineWrap(
            in: "*hi* there",
            selectedRange: NSRange(location: 1, length: 2),
            marker: "*"
        )
        XCTAssertEqual(applying(italic, to: "*hi* there"), "hi there")
        XCTAssertEqual(italic.newSelectedRange, NSRange(location: 0, length: 2))
    }

    func testToggleInlineWrapSelectionThatIsOnlyMarkersUnwrapsToEmpty() {
        let result = MarkdownLineEditor.toggleInlineWrap(
            in: "****",
            selectedRange: NSRange(location: 0, length: 4),
            marker: "**"
        )
        XCTAssertEqual(result.replacementText, "")
        XCTAssertEqual(result.newSelectedRange, cursor(0))
        XCTAssertEqual(applying(result, to: "****"), "")
    }

    func testToggleInlineWrapUsesUTF16OffsetsAroundEmoji() {
        let text = "😀 café"
        // Select "café" (UTF-16 location 3, length 4).
        let result = MarkdownLineEditor.toggleInlineWrap(
            in: text,
            selectedRange: NSRange(location: 3, length: 4),
            marker: "**"
        )
        XCTAssertEqual(applying(result, to: text), "😀 **café**")
        XCTAssertEqual(result.newSelectedRange, NSRange(location: 5, length: 4))
    }

    // MARK: - MarkdownLineEditor: newline

    func testHandleNewlineReturnsNilWhenSelectionIsNonEmpty() {
        XCTAssertNil(MarkdownLineEditor.handleNewline(
            in: "- [ ] task",
            selectedRange: NSRange(location: 0, length: 3)
        ))
    }

    func testHandleNewlineExitsEmptyBullet() {
        let result = MarkdownLineEditor.handleNewline(in: "- ", selectedRange: cursor(2))
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.replacementRange, NSRange(location: 0, length: 2))
        XCTAssertEqual(result?.replacementText, "")
        XCTAssertEqual(result?.newSelectedRange, cursor(0))
        XCTAssertEqual(result.map { applying($0, to: "- ") }, "")
    }

    func testHandleNewlineExitsEmptyTodoWithAndWithoutTrailingSpace() {
        let withSpace = MarkdownLineEditor.handleNewline(in: "- [ ] ", selectedRange: cursor(6))
        XCTAssertEqual(withSpace?.replacementRange, NSRange(location: 0, length: 6))
        XCTAssertEqual(withSpace?.newSelectedRange, cursor(0))
        XCTAssertEqual(withSpace.map { applying($0, to: "- [ ] ") }, "")

        let checked = MarkdownLineEditor.handleNewline(in: "- [x] done", selectedRange: cursor(5))
        XCTAssertNil(checked)

        let noSpace = MarkdownLineEditor.handleNewline(in: "- [x]", selectedRange: cursor(5))
        XCTAssertEqual(noSpace?.replacementRange, NSRange(location: 0, length: 5))
        XCTAssertEqual(noSpace.map { applying($0, to: "- [x]") }, "")
    }

    func testHandleNewlineExitsIndentedEmptyItemOnMiddleLine() {
        let text = "top\n  - \nbottom"
        let result = MarkdownLineEditor.handleNewline(in: text, selectedRange: cursor(8))
        XCTAssertEqual(result?.replacementRange, NSRange(location: 4, length: 4))
        XCTAssertEqual(result?.newSelectedRange, cursor(4))
        XCTAssertEqual(result.map { applying($0, to: text) }, "top\n\nbottom")
    }

    func testHandleNewlineContinuesNonEmptyTodoWithUncheckedItem() {
        let text = "- [ ] buy milk"
        let result = MarkdownLineEditor.handleNewline(in: text, selectedRange: cursor(14))
        XCTAssertEqual(result?.replacementRange, cursor(14))
        XCTAssertEqual(result?.replacementText, "\n- [ ] ")
        XCTAssertEqual(result?.newSelectedRange, cursor(21))
        XCTAssertEqual(result.map { applying($0, to: text) }, "- [ ] buy milk\n- [ ] ")

        let checkedText = "- [x] done"
        let checked = MarkdownLineEditor.handleNewline(in: checkedText, selectedRange: cursor(10))
        XCTAssertEqual(checked?.replacementText, "\n- [ ] ")
        XCTAssertEqual(checked.map { applying($0, to: checkedText) }, "- [x] done\n- [ ] ")
    }

    func testHandleNewlineContinuesNonEmptyBulletPreservingIndent() {
        let bullet = MarkdownLineEditor.handleNewline(in: "- item", selectedRange: cursor(6))
        XCTAssertEqual(bullet?.replacementText, "\n- ")
        XCTAssertEqual(bullet?.newSelectedRange, cursor(9))
        XCTAssertEqual(bullet.map { applying($0, to: "- item") }, "- item\n- ")

        let indentedText = "    - item"
        let indented = MarkdownLineEditor.handleNewline(in: indentedText, selectedRange: cursor(10))
        XCTAssertEqual(indented?.replacementText, "\n    - ")
        XCTAssertEqual(indented.map { applying($0, to: indentedText) }, "    - item\n    - ")
    }

    func testHandleNewlineSplitsTodoAtCursorInMiddleOfText() {
        let text = "- [ ] abcd"
        let result = MarkdownLineEditor.handleNewline(in: text, selectedRange: cursor(8))
        XCTAssertEqual(result?.replacementRange, cursor(8))
        XCTAssertEqual(result?.newSelectedRange, cursor(15))
        XCTAssertEqual(result.map { applying($0, to: text) }, "- [ ] ab\n- [ ] cd")
    }

    func testHandleNewlineAppliesToCurrentLineOnly() {
        let text = "plain\n- [ ] task"
        let result = MarkdownLineEditor.handleNewline(in: text, selectedRange: cursor(16))
        XCTAssertEqual(result.map { applying($0, to: text) }, "plain\n- [ ] task\n- [ ] ")
        XCTAssertEqual(result?.newSelectedRange, cursor(23))
    }

    func testHandleNewlineReturnsNilOutsideListsAndInsideMarkers() {
        XCTAssertNil(MarkdownLineEditor.handleNewline(in: "hello", selectedRange: cursor(5)))
        XCTAssertNil(MarkdownLineEditor.handleNewline(in: "- ", selectedRange: cursor(0)))
        XCTAssertNil(MarkdownLineEditor.handleNewline(in: "- item", selectedRange: cursor(0)))
        XCTAssertNil(MarkdownLineEditor.handleNewline(in: "- [ ] task", selectedRange: cursor(2)))
    }

    func testHandleNewlineUsesUTF16OffsetsWithUnicodeContent() {
        let text = "- café 😀"
        XCTAssertEqual((text as NSString).length, 9)
        let result = MarkdownLineEditor.handleNewline(in: text, selectedRange: cursor(9))
        XCTAssertEqual(result?.replacementText, "\n- ")
        XCTAssertEqual(result?.newSelectedRange, cursor(12))
        XCTAssertEqual(result.map { applying($0, to: text) }, "- café 😀\n- ")
    }

    // MARK: - MarkdownLineEditor: checkbox hit-testing

    func testToggleCheckboxTogglesFromInsideBracket() {
        let text = "- [ ] task"
        let result = MarkdownLineEditor.toggleCheckbox(atUTF16Index: 3, in: text)
        XCTAssertEqual(result?.replacementRange, NSRange(location: 3, length: 1))
        XCTAssertEqual(result?.replacementText, "x")
        XCTAssertEqual(result?.newSelectedRange, cursor(3))
        XCTAssertEqual(result.map { applying($0, to: text) }, "- [x] task")

        let fromBracket = MarkdownLineEditor.toggleCheckbox(atUTF16Index: 2, in: text)
        XCTAssertEqual(fromBracket.map { applying($0, to: text) }, "- [x] task")
    }

    func testToggleCheckboxTogglesCheckedBackToUnchecked() {
        let lower = MarkdownLineEditor.toggleCheckbox(atUTF16Index: 3, in: "- [x] done")
        XCTAssertEqual(lower?.replacementText, " ")
        XCTAssertEqual(lower.map { applying($0, to: "- [x] done") }, "- [ ] done")

        let capital = MarkdownLineEditor.toggleCheckbox(atUTF16Index: 4, in: "- [X] done")
        XCTAssertEqual(capital?.replacementText, " ")
        XCTAssertEqual(capital.map { applying($0, to: "- [X] done") }, "- [ ] done")
    }

    func testToggleCheckboxHitRangeSpansIndentThroughMarkerAndOneSpace() {
        let text = "  - [ ] task"
        // Index 0 is in the indent, index 5 is the space inside the
        // brackets, index 7 is the space after ']'. All toggle.
        for index in [0, 1, 2, 3, 4, 5, 6, 7] {
            let result = MarkdownLineEditor.toggleCheckbox(atUTF16Index: index, in: text)
            XCTAssertNotNil(result, "index \(index) should hit the checkbox marker")
            XCTAssertEqual(result?.replacementRange, NSRange(location: 5, length: 1))
        }
        XCTAssertEqual(
            MarkdownLineEditor.toggleCheckbox(atUTF16Index: 0, in: text).map { applying($0, to: text) },
            "  - [x] task"
        )
        // Index 8 is the first body character ('t'): no toggle.
        XCTAssertNil(MarkdownLineEditor.toggleCheckbox(atUTF16Index: 8, in: text))
    }

    func testToggleCheckboxReturnsNilOutsideMarker() {
        XCTAssertNil(MarkdownLineEditor.toggleCheckbox(atUTF16Index: 6, in: "- [ ] task"))
        XCTAssertNil(MarkdownLineEditor.toggleCheckbox(atUTF16Index: 0, in: "hello"))
        XCTAssertNil(MarkdownLineEditor.toggleCheckbox(atUTF16Index: 3, in: "- item"))
        XCTAssertNil(MarkdownLineEditor.toggleCheckbox(atUTF16Index: 3, in: "- [y] task"))
        XCTAssertNil(MarkdownLineEditor.toggleCheckbox(atUTF16Index: 100, in: "- [ ] task"))
        XCTAssertNil(MarkdownLineEditor.toggleCheckbox(atUTF16Index: -1, in: "- [ ] task"))
    }

    func testToggleCheckboxWorksWithoutTrailingSpace() {
        let text = "- [ ]task"
        let result = MarkdownLineEditor.toggleCheckbox(atUTF16Index: 3, in: text)
        XCTAssertEqual(result.map { applying($0, to: text) }, "- [x]task")
    }

    func testToggleCheckboxUsesExactUTF16OffsetsOnLaterLinesWithEmojiBefore() {
        let text = "😀\n- [ ] t"
        // Line 2 starts at UTF-16 offset 3; the space inside its
        // brackets is at offset 3 + 3 = 6.
        let result = MarkdownLineEditor.toggleCheckbox(atUTF16Index: 6, in: text)
        XCTAssertEqual(result?.replacementRange, NSRange(location: 6, length: 1))
        XCTAssertEqual(result?.replacementText, "x")
        XCTAssertEqual(result.map { applying($0, to: text) }, "😀\n- [x] t")

        // The emoji itself is not on a todo line.
        XCTAssertNil(MarkdownLineEditor.toggleCheckbox(atUTF16Index: 0, in: text))
        XCTAssertNil(MarkdownLineEditor.toggleCheckbox(atUTF16Index: 1, in: text))
    }

    func testToggleCheckboxWithAccentedCharactersBeforeMarkerEnd() {
        let text = "  - [ ] café"
        let result = MarkdownLineEditor.toggleCheckbox(atUTF16Index: 5, in: text)
        XCTAssertEqual(result.map { applying($0, to: text) }, "  - [x] café")
        XCTAssertNil(MarkdownLineEditor.toggleCheckbox(atUTF16Index: 8, in: text))
    }

    // MARK: - MarkdownStyleTokenizer

    private func tokens(ofKind kind: MarkdownTokenKind, in text: String) -> [MarkdownStyleToken] {
        MarkdownStyleTokenizer.tokenize(text).filter { $0.kind == kind }
    }

    func testTokenizerEmitsHeadingTokens() {
        let h1 = MarkdownStyleTokenizer.tokenize("# Title")
        XCTAssertEqual(h1.count, 2)
        XCTAssertTrue(h1.contains(MarkdownStyleToken(
            kind: .syntaxMarker,
            range: NSRange(location: 0, length: 2)
        )))
        XCTAssertTrue(h1.contains(MarkdownStyleToken(
            kind: .heading1,
            range: NSRange(location: 0, length: 7)
        )))

        let h2 = MarkdownStyleTokenizer.tokenize("## Sub")
        XCTAssertTrue(h2.contains(MarkdownStyleToken(kind: .heading2, range: NSRange(location: 0, length: 6))))
        XCTAssertTrue(h2.contains(MarkdownStyleToken(kind: .syntaxMarker, range: NSRange(location: 0, length: 3))))

        let h3 = MarkdownStyleTokenizer.tokenize("### Deep")
        XCTAssertTrue(h3.contains(MarkdownStyleToken(kind: .heading3, range: NSRange(location: 0, length: 8))))
    }

    func testTokenizerHeadingLevelsAboveThreeHaveOnlySyntaxMarker() {
        let tokens = MarkdownStyleTokenizer.tokenize("#### Deep")
        XCTAssertTrue(tokens.contains(MarkdownStyleToken(
            kind: .syntaxMarker,
            range: NSRange(location: 0, length: 5)
        )))
        XCTAssertTrue(tokens.allSatisfy { $0.kind != .heading1 && $0.kind != .heading2 && $0.kind != .heading3 })
        XCTAssertTrue(MarkdownStyleTokenizer.tokenize("#tag").isEmpty)
    }

    func testTokenizerEmitsCheckboxTokens() {
        let unchecked = MarkdownStyleTokenizer.tokenize("- [ ] task")
        XCTAssertEqual(unchecked.count, 1)
        XCTAssertTrue(unchecked.contains(MarkdownStyleToken(
            kind: .checkboxUnchecked,
            range: NSRange(location: 0, length: 5)
        )))
        XCTAssertEqual(substring("- [ ] task", NSRange(location: 0, length: 5)), "- [ ]")

        let checked = MarkdownStyleTokenizer.tokenize("- [x] done")
        XCTAssertTrue(checked.contains(MarkdownStyleToken(
            kind: .checkboxChecked,
            range: NSRange(location: 0, length: 5)
        )))
        XCTAssertTrue(checked.contains(MarkdownStyleToken(
            kind: .completedTaskBody,
            range: NSRange(location: 6, length: 4)
        )))
        XCTAssertEqual(substring("- [x] done", NSRange(location: 6, length: 4)), "done")

        let capital = MarkdownStyleTokenizer.tokenize("- [X] done")
        XCTAssertTrue(capital.contains(MarkdownStyleToken(
            kind: .checkboxChecked,
            range: NSRange(location: 0, length: 5)
        )))
        XCTAssertTrue(capital.contains(MarkdownStyleToken(
            kind: .completedTaskBody,
            range: NSRange(location: 6, length: 4)
        )))
    }

    func testTokenizerCheckedItemWithEmptyBodyHasNoCompletedBodyToken() {
        let tokens = MarkdownStyleTokenizer.tokenize("- [x] ")
        XCTAssertEqual(tokens.count, 1)
        XCTAssertEqual(tokens.first?.kind, .checkboxChecked)
    }

    func testTokenizerEmitsBulletMarker() {
        let tokens = MarkdownStyleTokenizer.tokenize("- item")
        XCTAssertEqual(tokens, [MarkdownStyleToken(
            kind: .bulletMarker,
            range: NSRange(location: 0, length: 2)
        )])

        let indented = MarkdownStyleTokenizer.tokenize("  - item")
        XCTAssertTrue(indented.contains(MarkdownStyleToken(
            kind: .bulletMarker,
            range: NSRange(location: 2, length: 2)
        )))
    }

    func testTokenizerEmitsBoldWithSyntaxMarkersOnDelimiters() {
        let tokens = MarkdownStyleTokenizer.tokenize("a **bold** b")
        XCTAssertTrue(tokens.contains(MarkdownStyleToken(
            kind: .bold,
            range: NSRange(location: 2, length: 8)
        )))
        XCTAssertEqual(substring("a **bold** b", NSRange(location: 2, length: 8)), "**bold**")
        let markers = tokens.filter { $0.kind == .syntaxMarker }.map(\.range)
        XCTAssertTrue(markers.contains(NSRange(location: 2, length: 2)))
        XCTAssertTrue(markers.contains(NSRange(location: 8, length: 2)))
    }

    func testTokenizerEmitsItalicWithSyntaxMarkersOnDelimiters() {
        let tokens = MarkdownStyleTokenizer.tokenize("a *it* b")
        XCTAssertTrue(tokens.contains(MarkdownStyleToken(
            kind: .italic,
            range: NSRange(location: 2, length: 4)
        )))
        XCTAssertEqual(substring("a *it* b", NSRange(location: 2, length: 4)), "*it*")
        let markers = tokens.filter { $0.kind == .syntaxMarker }.map(\.range)
        XCTAssertTrue(markers.contains(NSRange(location: 2, length: 1)))
        XCTAssertTrue(markers.contains(NSRange(location: 5, length: 1)))
    }

    func testTokenizerEmitsInlineCodeWithSyntaxMarkersOnDelimiters() {
        let text = "run `x + 1` now"
        let tokens = MarkdownStyleTokenizer.tokenize(text)
        XCTAssertTrue(tokens.contains(MarkdownStyleToken(
            kind: .inlineCode,
            range: NSRange(location: 4, length: 7)
        )))
        XCTAssertEqual(substring(text, NSRange(location: 4, length: 7)), "`x + 1`")
        let markers = tokens.filter { $0.kind == .syntaxMarker }.map(\.range)
        XCTAssertTrue(markers.contains(NSRange(location: 4, length: 1)))
        XCTAssertTrue(markers.contains(NSRange(location: 10, length: 1)))
    }

    func testTokenizerIgnoresUnmatchedInlineDelimiters() {
        XCTAssertTrue(MarkdownStyleTokenizer.tokenize("**bold").isEmpty)
        XCTAssertTrue(MarkdownStyleTokenizer.tokenize("`code").isEmpty)
        XCTAssertTrue(MarkdownStyleTokenizer.tokenize("*it").isEmpty)
        XCTAssertTrue(MarkdownStyleTokenizer.tokenize("plain text").isEmpty)
        XCTAssertTrue(MarkdownStyleTokenizer.tokenize("").isEmpty)
    }

    func testTokenizerCodeSpanWinsOverBoldInsideIt() {
        let text = "`**not bold**`"
        let tokens = MarkdownStyleTokenizer.tokenize(text)
        XCTAssertTrue(tokens.contains(MarkdownStyleToken(
            kind: .inlineCode,
            range: NSRange(location: 0, length: 14)
        )))
        XCTAssertTrue(tokens.allSatisfy { $0.kind != .bold })
    }

    func testTokenizerInlineTokensStillEmittedInsideHeadings() {
        let text = "# Title **big**"
        let tokens = MarkdownStyleTokenizer.tokenize(text)
        XCTAssertTrue(tokens.contains(MarkdownStyleToken(
            kind: .heading1,
            range: NSRange(location: 0, length: 15)
        )))
        XCTAssertTrue(tokens.contains(MarkdownStyleToken(
            kind: .bold,
            range: NSRange(location: 8, length: 7)
        )))
    }

    func testTokenizerRangesAreExactUTF16WithUnicodeText() {
        let boldText = "café **ç😀** fin"
        let boldTokens = MarkdownStyleTokenizer.tokenize(boldText)
        XCTAssertTrue(boldTokens.contains(MarkdownStyleToken(
            kind: .bold,
            range: NSRange(location: 5, length: 7)
        )))
        XCTAssertEqual(substring(boldText, NSRange(location: 5, length: 7)), "**ç😀**")

        let headingText = "# 😀 café"
        XCTAssertEqual((headingText as NSString).length, 9)
        let headingTokens = MarkdownStyleTokenizer.tokenize(headingText)
        XCTAssertTrue(headingTokens.contains(MarkdownStyleToken(
            kind: .heading1,
            range: NSRange(location: 0, length: 9)
        )))
        XCTAssertTrue(headingTokens.contains(MarkdownStyleToken(
            kind: .syntaxMarker,
            range: NSRange(location: 0, length: 2)
        )))

        let todoText = "- [x] café 😀 done"
        let todoTokens = MarkdownStyleTokenizer.tokenize(todoText)
        let body = todoTokens.first { $0.kind == .completedTaskBody }
        XCTAssertEqual(body?.range, NSRange(location: 6, length: (todoText as NSString).length - 6))
        XCTAssertEqual(substring(todoText, body!.range), "café 😀 done")
    }

    func testTokenizerOffsetsAcrossMultipleLines() {
        let text = "one\n- [ ] two\n## Head"
        let tokens = MarkdownStyleTokenizer.tokenize(text)
        XCTAssertEqual(tokens.count, 3)
        XCTAssertTrue(tokens.contains(MarkdownStyleToken(
            kind: .checkboxUnchecked,
            range: NSRange(location: 4, length: 5)
        )))
        XCTAssertTrue(tokens.contains(MarkdownStyleToken(
            kind: .syntaxMarker,
            range: NSRange(location: 14, length: 3)
        )))
        XCTAssertTrue(tokens.contains(MarkdownStyleToken(
            kind: .heading2,
            range: NSRange(location: 14, length: 7)
        )))

        let checkedText = "- [ ] a\n- [x] b"
        let checkedTokens = MarkdownStyleTokenizer.tokenize(checkedText)
        XCTAssertTrue(checkedTokens.contains(MarkdownStyleToken(
            kind: .checkboxChecked,
            range: NSRange(location: 8, length: 5)
        )))
        XCTAssertTrue(checkedTokens.contains(MarkdownStyleToken(
            kind: .completedTaskBody,
            range: NSRange(location: 14, length: 1)
        )))
    }

    func testTokenizerMarkersWithoutFollowingSpace() {
        let todo = MarkdownStyleTokenizer.tokenize("- [ ]task")
        XCTAssertTrue(todo.contains(MarkdownStyleToken(
            kind: .checkboxUnchecked,
            range: NSRange(location: 0, length: 5)
        )))

        let checked = MarkdownStyleTokenizer.tokenize("- [x]done")
        XCTAssertTrue(checked.contains(MarkdownStyleToken(
            kind: .completedTaskBody,
            range: NSRange(location: 5, length: 4)
        )))
        XCTAssertEqual(substring("- [x]done", NSRange(location: 5, length: 4)), "done")
    }

    func testTokenizerEveryRangeIsWithinUTF16Bounds() {
        let samples = [
            "",
            "# 😀 café ç\n- [x] done **bold** `code` *it*\n- plain",
            "**a** *b* `c` # not a heading - [ ] not at line start",
            "- [ ]\n- [x]\n#\n## \n* dangling ** also",
            "😀😀😀\n\n- [X] ççç `😀`",
        ]
        for sample in samples {
            let length = (sample as NSString).length
            for token in MarkdownStyleTokenizer.tokenize(sample) {
                XCTAssertGreaterThanOrEqual(token.range.location, 0)
                XCTAssertGreaterThanOrEqual(token.range.length, 0)
                XCTAssertLessThanOrEqual(
                    token.range.location + token.range.length,
                    length,
                    "token \(token) out of bounds for \(sample.debugDescription)"
                )
            }
        }
    }

    func testTokenizerKindClassificationSpotChecks() {
        let text = "# H\n- [ ] u\n- [x] c\n- b\n**bold** *it* `code`"
        XCTAssertEqual(tokens(ofKind: .heading1, in: text).count, 1)
        XCTAssertEqual(tokens(ofKind: .checkboxUnchecked, in: text).count, 1)
        XCTAssertEqual(tokens(ofKind: .checkboxChecked, in: text).count, 1)
        XCTAssertEqual(tokens(ofKind: .completedTaskBody, in: text).count, 1)
        XCTAssertEqual(tokens(ofKind: .bulletMarker, in: text).count, 1)
        XCTAssertEqual(tokens(ofKind: .bold, in: text).count, 1)
        XCTAssertEqual(tokens(ofKind: .italic, in: text).count, 1)
        XCTAssertEqual(tokens(ofKind: .inlineCode, in: text).count, 1)
    }
}

// MARK: - Test runners

#if canImport(XCTest)
final class GlassNotesCoreTests: XCTestCase {
    private let impl = GlassNotesCoreTestImpl()

    override func tearDown() {
        impl.cleanupTempDirectories()
        super.tearDown()
    }
    func testFrameConstantsAndHelpers() { impl.testFrameConstantsAndHelpers() }
    func testSingleNoteToggleVisibilityAndShowHide() { impl.testSingleNoteToggleVisibilityAndShowHide() }
    func testSingleNoteUpdateContentAndFrame() { impl.testSingleNoteUpdateContentAndFrame() }
    func testFileStoreURLsAndDefaultDirectory() { impl.testFileStoreURLsAndDefaultDirectory() }
    func testFileStoreLoadsDefaultWhenEmpty() throws { try impl.testFileStoreLoadsDefaultWhenEmpty() }
    func testFileStoreRoundTripWritesNoteAndState() throws { try impl.testFileStoreRoundTripWritesNoteAndState() }
    func testFileStoreMigratesLegacyBoardLayoutAndMergesNotes() throws { try impl.testFileStoreMigratesLegacyBoardLayoutAndMergesNotes() }
    func testNotePatchHandlesUnicodeAndEmojiSurrogatePairs() { impl.testNotePatchHandlesUnicodeAndEmojiSurrogatePairs() }
    func testNoteHistoryUndoRedoPersistsAcrossReload() { impl.testNoteHistoryUndoRedoPersistsAcrossReload() }
    func testNoteHistoryCoalescesRapidTypingAndRespectsBreak() { impl.testNoteHistoryCoalescesRapidTypingAndRespectsBreak() }
    func testNoteHistorySevenDayRetentionPrunesOldEntriesCleanly() { impl.testNoteHistorySevenDayRetentionPrunesOldEntriesCleanly() }
    func testNoteHistoryReconcilesExternalEditAndCorruptTrailingLine() throws { try impl.testNoteHistoryReconcilesExternalEditAndCorruptTrailingLine() }
    func testToggleTodoCyclesPlainUncheckedCheckedPlain() { impl.testToggleTodoCyclesPlainUncheckedCheckedPlain() }
    func testToggleTodoConvertsBulletsAndPreservesIndent() { impl.testToggleTodoConvertsBulletsAndPreservesIndent() }
    func testToggleTodoOnEmptyTextInsertsUncheckedItem() { impl.testToggleTodoOnEmptyTextInsertsUncheckedItem() }
    func testToggleTodoAppliesIndependentlyToEveryCoveredLine() { impl.testToggleTodoAppliesIndependentlyToEveryCoveredLine() }
    func testToggleTodoOnlyTouchesSelectedMiddleLine() { impl.testToggleTodoOnlyTouchesSelectedMiddleLine() }
    func testToggleTodoSelectionEndingAtLineStartExcludesNextLine() { impl.testToggleTodoSelectionEndingAtLineStartExcludesNextLine() }
    func testToggleTodoUsesExactUTF16OffsetsWithEmojiAndAccents() { impl.testToggleTodoUsesExactUTF16OffsetsWithEmojiAndAccents() }
    func testToggleBulletAddsAndRemovesDashBullet() { impl.testToggleBulletAddsAndRemovesDashBullet() }
    func testToggleBulletConvertsTodoAndStarToDashBullet() { impl.testToggleBulletConvertsTodoAndStarToDashBullet() }
    func testToggleBulletPreservesIndent() { impl.testToggleBulletPreservesIndent() }
    func testToggleBulletRemovesFromAllLinesWhenEveryLineIsBullet() { impl.testToggleBulletRemovesFromAllLinesWhenEveryLineIsBullet() }
    func testToggleBulletConvertsAllLinesWhenMixed() { impl.testToggleBulletConvertsAllLinesWhenMixed() }
    func testToggleBulletOnEmptyText() { impl.testToggleBulletOnEmptyText() }
    func testToggleHeadingCyclesPlainH1H2Plain() { impl.testToggleHeadingCyclesPlainH1H2Plain() }
    func testToggleHeadingStripsDeeperExistingLevelsToPlain() { impl.testToggleHeadingStripsDeeperExistingLevelsToPlain() }
    func testToggleHeadingPreservesIndentAndRequiresSpaceAfterHashes() { impl.testToggleHeadingPreservesIndentAndRequiresSpaceAfterHashes() }
    func testToggleHeadingCyclesEachCoveredLineIndependently() { impl.testToggleHeadingCyclesEachCoveredLineIndependently() }
    func testToggleInlineWrapWithEmptySelectionInsertsMarkerPair() { impl.testToggleInlineWrapWithEmptySelectionInsertsMarkerPair() }
    func testToggleInlineWrapWrapsSelectionAndKeepsInnerSelected() { impl.testToggleInlineWrapWrapsSelectionAndKeepsInnerSelected() }
    func testToggleInlineWrapUnwrapsWhenSelectionIncludesMarkers() { impl.testToggleInlineWrapUnwrapsWhenSelectionIncludesMarkers() }
    func testToggleInlineWrapUnwrapsWhenMarkersSurroundSelection() { impl.testToggleInlineWrapUnwrapsWhenMarkersSurroundSelection() }
    func testToggleInlineWrapSelectionThatIsOnlyMarkersUnwrapsToEmpty() { impl.testToggleInlineWrapSelectionThatIsOnlyMarkersUnwrapsToEmpty() }
    func testToggleInlineWrapUsesUTF16OffsetsAroundEmoji() { impl.testToggleInlineWrapUsesUTF16OffsetsAroundEmoji() }
    func testHandleNewlineReturnsNilWhenSelectionIsNonEmpty() { impl.testHandleNewlineReturnsNilWhenSelectionIsNonEmpty() }
    func testHandleNewlineExitsEmptyBullet() { impl.testHandleNewlineExitsEmptyBullet() }
    func testHandleNewlineExitsEmptyTodoWithAndWithoutTrailingSpace() { impl.testHandleNewlineExitsEmptyTodoWithAndWithoutTrailingSpace() }
    func testHandleNewlineExitsIndentedEmptyItemOnMiddleLine() { impl.testHandleNewlineExitsIndentedEmptyItemOnMiddleLine() }
    func testHandleNewlineContinuesNonEmptyTodoWithUncheckedItem() { impl.testHandleNewlineContinuesNonEmptyTodoWithUncheckedItem() }
    func testHandleNewlineContinuesNonEmptyBulletPreservingIndent() { impl.testHandleNewlineContinuesNonEmptyBulletPreservingIndent() }
    func testHandleNewlineSplitsTodoAtCursorInMiddleOfText() { impl.testHandleNewlineSplitsTodoAtCursorInMiddleOfText() }
    func testHandleNewlineAppliesToCurrentLineOnly() { impl.testHandleNewlineAppliesToCurrentLineOnly() }
    func testHandleNewlineReturnsNilOutsideListsAndInsideMarkers() { impl.testHandleNewlineReturnsNilOutsideListsAndInsideMarkers() }
    func testHandleNewlineUsesUTF16OffsetsWithUnicodeContent() { impl.testHandleNewlineUsesUTF16OffsetsWithUnicodeContent() }
    func testToggleCheckboxTogglesFromInsideBracket() { impl.testToggleCheckboxTogglesFromInsideBracket() }
    func testToggleCheckboxTogglesCheckedBackToUnchecked() { impl.testToggleCheckboxTogglesCheckedBackToUnchecked() }
    func testToggleCheckboxHitRangeSpansIndentThroughMarkerAndOneSpace() { impl.testToggleCheckboxHitRangeSpansIndentThroughMarkerAndOneSpace() }
    func testToggleCheckboxReturnsNilOutsideMarker() { impl.testToggleCheckboxReturnsNilOutsideMarker() }
    func testToggleCheckboxWorksWithoutTrailingSpace() { impl.testToggleCheckboxWorksWithoutTrailingSpace() }
    func testToggleCheckboxUsesExactUTF16OffsetsOnLaterLinesWithEmojiBefore() { impl.testToggleCheckboxUsesExactUTF16OffsetsOnLaterLinesWithEmojiBefore() }
    func testToggleCheckboxWithAccentedCharactersBeforeMarkerEnd() { impl.testToggleCheckboxWithAccentedCharactersBeforeMarkerEnd() }
    func testTokenizerEmitsHeadingTokens() { impl.testTokenizerEmitsHeadingTokens() }
    func testTokenizerHeadingLevelsAboveThreeHaveOnlySyntaxMarker() { impl.testTokenizerHeadingLevelsAboveThreeHaveOnlySyntaxMarker() }
    func testTokenizerEmitsCheckboxTokens() { impl.testTokenizerEmitsCheckboxTokens() }
    func testTokenizerCheckedItemWithEmptyBodyHasNoCompletedBodyToken() { impl.testTokenizerCheckedItemWithEmptyBodyHasNoCompletedBodyToken() }
    func testTokenizerEmitsBulletMarker() { impl.testTokenizerEmitsBulletMarker() }
    func testTokenizerEmitsBoldWithSyntaxMarkersOnDelimiters() { impl.testTokenizerEmitsBoldWithSyntaxMarkersOnDelimiters() }
    func testTokenizerEmitsItalicWithSyntaxMarkersOnDelimiters() { impl.testTokenizerEmitsItalicWithSyntaxMarkersOnDelimiters() }
    func testTokenizerEmitsInlineCodeWithSyntaxMarkersOnDelimiters() { impl.testTokenizerEmitsInlineCodeWithSyntaxMarkersOnDelimiters() }
    func testTokenizerIgnoresUnmatchedInlineDelimiters() { impl.testTokenizerIgnoresUnmatchedInlineDelimiters() }
    func testTokenizerCodeSpanWinsOverBoldInsideIt() { impl.testTokenizerCodeSpanWinsOverBoldInsideIt() }
    func testTokenizerInlineTokensStillEmittedInsideHeadings() { impl.testTokenizerInlineTokensStillEmittedInsideHeadings() }
    func testTokenizerRangesAreExactUTF16WithUnicodeText() { impl.testTokenizerRangesAreExactUTF16WithUnicodeText() }
    func testTokenizerOffsetsAcrossMultipleLines() { impl.testTokenizerOffsetsAcrossMultipleLines() }
    func testTokenizerMarkersWithoutFollowingSpace() { impl.testTokenizerMarkersWithoutFollowingSpace() }
    func testTokenizerEveryRangeIsWithinUTF16Bounds() { impl.testTokenizerEveryRangeIsWithinUTF16Bounds() }
    func testTokenizerKindClassificationSpotChecks() { impl.testTokenizerKindClassificationSpotChecks() }
}
#else
struct GlassNotesCoreTests {
    @Test func testFrameConstantsAndHelpers() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testFrameConstantsAndHelpers() }
    @Test func testSingleNoteToggleVisibilityAndShowHide() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testSingleNoteToggleVisibilityAndShowHide() }
    @Test func testSingleNoteUpdateContentAndFrame() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testSingleNoteUpdateContentAndFrame() }
    @Test func testFileStoreURLsAndDefaultDirectory() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testFileStoreURLsAndDefaultDirectory() }
    @Test func testFileStoreLoadsDefaultWhenEmpty() throws { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; try impl.testFileStoreLoadsDefaultWhenEmpty() }
    @Test func testFileStoreRoundTripWritesNoteAndState() throws { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; try impl.testFileStoreRoundTripWritesNoteAndState() }
    @Test func testFileStoreMigratesLegacyBoardLayoutAndMergesNotes() throws { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; try impl.testFileStoreMigratesLegacyBoardLayoutAndMergesNotes() }
    @Test func testNotePatchHandlesUnicodeAndEmojiSurrogatePairs() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testNotePatchHandlesUnicodeAndEmojiSurrogatePairs() }
    @Test func testNoteHistoryUndoRedoPersistsAcrossReload() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testNoteHistoryUndoRedoPersistsAcrossReload() }
    @Test func testNoteHistoryCoalescesRapidTypingAndRespectsBreak() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testNoteHistoryCoalescesRapidTypingAndRespectsBreak() }
    @Test func testNoteHistorySevenDayRetentionPrunesOldEntriesCleanly() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testNoteHistorySevenDayRetentionPrunesOldEntriesCleanly() }
    @Test func testNoteHistoryReconcilesExternalEditAndCorruptTrailingLine() throws { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; try impl.testNoteHistoryReconcilesExternalEditAndCorruptTrailingLine() }
    @Test func testToggleTodoCyclesPlainUncheckedCheckedPlain() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleTodoCyclesPlainUncheckedCheckedPlain() }
    @Test func testToggleTodoConvertsBulletsAndPreservesIndent() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleTodoConvertsBulletsAndPreservesIndent() }
    @Test func testToggleTodoOnEmptyTextInsertsUncheckedItem() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleTodoOnEmptyTextInsertsUncheckedItem() }
    @Test func testToggleTodoAppliesIndependentlyToEveryCoveredLine() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleTodoAppliesIndependentlyToEveryCoveredLine() }
    @Test func testToggleTodoOnlyTouchesSelectedMiddleLine() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleTodoOnlyTouchesSelectedMiddleLine() }
    @Test func testToggleTodoSelectionEndingAtLineStartExcludesNextLine() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleTodoSelectionEndingAtLineStartExcludesNextLine() }
    @Test func testToggleTodoUsesExactUTF16OffsetsWithEmojiAndAccents() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleTodoUsesExactUTF16OffsetsWithEmojiAndAccents() }
    @Test func testToggleBulletAddsAndRemovesDashBullet() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleBulletAddsAndRemovesDashBullet() }
    @Test func testToggleBulletConvertsTodoAndStarToDashBullet() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleBulletConvertsTodoAndStarToDashBullet() }
    @Test func testToggleBulletPreservesIndent() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleBulletPreservesIndent() }
    @Test func testToggleBulletRemovesFromAllLinesWhenEveryLineIsBullet() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleBulletRemovesFromAllLinesWhenEveryLineIsBullet() }
    @Test func testToggleBulletConvertsAllLinesWhenMixed() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleBulletConvertsAllLinesWhenMixed() }
    @Test func testToggleBulletOnEmptyText() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleBulletOnEmptyText() }
    @Test func testToggleHeadingCyclesPlainH1H2Plain() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleHeadingCyclesPlainH1H2Plain() }
    @Test func testToggleHeadingStripsDeeperExistingLevelsToPlain() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleHeadingStripsDeeperExistingLevelsToPlain() }
    @Test func testToggleHeadingPreservesIndentAndRequiresSpaceAfterHashes() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleHeadingPreservesIndentAndRequiresSpaceAfterHashes() }
    @Test func testToggleHeadingCyclesEachCoveredLineIndependently() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleHeadingCyclesEachCoveredLineIndependently() }
    @Test func testToggleInlineWrapWithEmptySelectionInsertsMarkerPair() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleInlineWrapWithEmptySelectionInsertsMarkerPair() }
    @Test func testToggleInlineWrapWrapsSelectionAndKeepsInnerSelected() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleInlineWrapWrapsSelectionAndKeepsInnerSelected() }
    @Test func testToggleInlineWrapUnwrapsWhenSelectionIncludesMarkers() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleInlineWrapUnwrapsWhenSelectionIncludesMarkers() }
    @Test func testToggleInlineWrapUnwrapsWhenMarkersSurroundSelection() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleInlineWrapUnwrapsWhenMarkersSurroundSelection() }
    @Test func testToggleInlineWrapSelectionThatIsOnlyMarkersUnwrapsToEmpty() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleInlineWrapSelectionThatIsOnlyMarkersUnwrapsToEmpty() }
    @Test func testToggleInlineWrapUsesUTF16OffsetsAroundEmoji() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleInlineWrapUsesUTF16OffsetsAroundEmoji() }
    @Test func testHandleNewlineReturnsNilWhenSelectionIsNonEmpty() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testHandleNewlineReturnsNilWhenSelectionIsNonEmpty() }
    @Test func testHandleNewlineExitsEmptyBullet() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testHandleNewlineExitsEmptyBullet() }
    @Test func testHandleNewlineExitsEmptyTodoWithAndWithoutTrailingSpace() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testHandleNewlineExitsEmptyTodoWithAndWithoutTrailingSpace() }
    @Test func testHandleNewlineExitsIndentedEmptyItemOnMiddleLine() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testHandleNewlineExitsIndentedEmptyItemOnMiddleLine() }
    @Test func testHandleNewlineContinuesNonEmptyTodoWithUncheckedItem() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testHandleNewlineContinuesNonEmptyTodoWithUncheckedItem() }
    @Test func testHandleNewlineContinuesNonEmptyBulletPreservingIndent() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testHandleNewlineContinuesNonEmptyBulletPreservingIndent() }
    @Test func testHandleNewlineSplitsTodoAtCursorInMiddleOfText() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testHandleNewlineSplitsTodoAtCursorInMiddleOfText() }
    @Test func testHandleNewlineAppliesToCurrentLineOnly() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testHandleNewlineAppliesToCurrentLineOnly() }
    @Test func testHandleNewlineReturnsNilOutsideListsAndInsideMarkers() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testHandleNewlineReturnsNilOutsideListsAndInsideMarkers() }
    @Test func testHandleNewlineUsesUTF16OffsetsWithUnicodeContent() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testHandleNewlineUsesUTF16OffsetsWithUnicodeContent() }
    @Test func testToggleCheckboxTogglesFromInsideBracket() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleCheckboxTogglesFromInsideBracket() }
    @Test func testToggleCheckboxTogglesCheckedBackToUnchecked() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleCheckboxTogglesCheckedBackToUnchecked() }
    @Test func testToggleCheckboxHitRangeSpansIndentThroughMarkerAndOneSpace() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleCheckboxHitRangeSpansIndentThroughMarkerAndOneSpace() }
    @Test func testToggleCheckboxReturnsNilOutsideMarker() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleCheckboxReturnsNilOutsideMarker() }
    @Test func testToggleCheckboxWorksWithoutTrailingSpace() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleCheckboxWorksWithoutTrailingSpace() }
    @Test func testToggleCheckboxUsesExactUTF16OffsetsOnLaterLinesWithEmojiBefore() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleCheckboxUsesExactUTF16OffsetsOnLaterLinesWithEmojiBefore() }
    @Test func testToggleCheckboxWithAccentedCharactersBeforeMarkerEnd() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testToggleCheckboxWithAccentedCharactersBeforeMarkerEnd() }
    @Test func testTokenizerEmitsHeadingTokens() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerEmitsHeadingTokens() }
    @Test func testTokenizerHeadingLevelsAboveThreeHaveOnlySyntaxMarker() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerHeadingLevelsAboveThreeHaveOnlySyntaxMarker() }
    @Test func testTokenizerEmitsCheckboxTokens() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerEmitsCheckboxTokens() }
    @Test func testTokenizerCheckedItemWithEmptyBodyHasNoCompletedBodyToken() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerCheckedItemWithEmptyBodyHasNoCompletedBodyToken() }
    @Test func testTokenizerEmitsBulletMarker() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerEmitsBulletMarker() }
    @Test func testTokenizerEmitsBoldWithSyntaxMarkersOnDelimiters() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerEmitsBoldWithSyntaxMarkersOnDelimiters() }
    @Test func testTokenizerEmitsItalicWithSyntaxMarkersOnDelimiters() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerEmitsItalicWithSyntaxMarkersOnDelimiters() }
    @Test func testTokenizerEmitsInlineCodeWithSyntaxMarkersOnDelimiters() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerEmitsInlineCodeWithSyntaxMarkersOnDelimiters() }
    @Test func testTokenizerIgnoresUnmatchedInlineDelimiters() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerIgnoresUnmatchedInlineDelimiters() }
    @Test func testTokenizerCodeSpanWinsOverBoldInsideIt() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerCodeSpanWinsOverBoldInsideIt() }
    @Test func testTokenizerInlineTokensStillEmittedInsideHeadings() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerInlineTokensStillEmittedInsideHeadings() }
    @Test func testTokenizerRangesAreExactUTF16WithUnicodeText() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerRangesAreExactUTF16WithUnicodeText() }
    @Test func testTokenizerOffsetsAcrossMultipleLines() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerOffsetsAcrossMultipleLines() }
    @Test func testTokenizerMarkersWithoutFollowingSpace() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerMarkersWithoutFollowingSpace() }
    @Test func testTokenizerEveryRangeIsWithinUTF16Bounds() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerEveryRangeIsWithinUTF16Bounds() }
    @Test func testTokenizerKindClassificationSpotChecks() { let impl = GlassNotesCoreTestImpl(); defer { impl.cleanupTempDirectories() }; impl.testTokenizerKindClassificationSpotChecks() }
}
#endif
