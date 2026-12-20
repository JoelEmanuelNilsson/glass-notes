import Foundation

/// UTF-16 selection range, matching `NSString` / `NSTextView`.
public struct NoteSelectionRange: Equatable, Codable, Sendable {
    public let location: Int
    public let length: Int

    public init(location: Int, length: Int) {
        self.location = max(0, location)
        self.length = max(0, length)
    }

    public init(_ nsRange: NSRange) {
        self.location = max(0, nsRange.location)
        self.length = max(0, nsRange.length)
    }

    public var nsRange: NSRange {
        NSRange(location: location, length: length)
    }

    public func clamped(toLength textLength: Int) -> NoteSelectionRange {
        let clampedLocation = min(max(0, location), max(0, textLength))
        let clampedLength = min(max(0, length), max(0, textLength - clampedLocation))
        return NoteSelectionRange(location: clampedLocation, length: clampedLength)
    }
}

/// Minimal UTF-16 prefix/suffix patch between two versions of a note.
public struct NotePatch: Equatable, Codable, Sendable {
    public let location: Int
    public let deletedText: String
    public let insertedText: String

    public init(location: Int, deletedText: String, insertedText: String) {
        self.location = location
        self.deletedText = deletedText
        self.insertedText = insertedText
    }

    public var isEmpty: Bool {
        deletedText.isEmpty && insertedText.isEmpty
    }

    /// Computes the minimal UTF-16 patch from `oldText` to `newText` without
    /// ever splitting a UTF-16 surrogate pair.
    public static func compute(from oldText: String, to newText: String) -> NotePatch {
        let oldNS = oldText as NSString
        let newNS = newText as NSString
        let oldLen = oldNS.length
        let newLen = newNS.length
        let minLen = min(oldLen, newLen)

        var prefixLen = 0
        while prefixLen < minLen && oldNS.character(at: prefixLen) == newNS.character(at: prefixLen) {
            prefixLen += 1
        }
        // Do not split a surrogate pair at the prefix boundary.
        if prefixLen > 0,
           prefixLen < minLen,
           isHighSurrogate(oldNS.character(at: prefixLen - 1)) {
            prefixLen -= 1
        }

        let maxSuffix = minLen - prefixLen
        var suffixLen = 0
        while suffixLen < maxSuffix,
              oldNS.character(at: oldLen - 1 - suffixLen) == newNS.character(at: newLen - 1 - suffixLen) {
            suffixLen += 1
        }
        // Do not split a surrogate pair at the suffix boundary.
        if suffixLen > 0,
           oldLen - suffixLen > 0,
           isLowSurrogate(oldNS.character(at: oldLen - suffixLen)) {
            suffixLen -= 1
        }

        let deletedRange = NSRange(location: prefixLen, length: oldLen - prefixLen - suffixLen)
        let insertedRange = NSRange(location: prefixLen, length: newLen - prefixLen - suffixLen)
        return NotePatch(
            location: prefixLen,
            deletedText: oldNS.substring(with: deletedRange),
            insertedText: newNS.substring(with: insertedRange)
        )
    }

    /// Applies the patch forward (redo). Returns `nil` if the range is out of bounds.
    public func apply(to text: String) -> (text: String, replacementRange: NSRange, replacementText: String)? {
        let ns = text as NSString
        let delLen = (deletedText as NSString).length
        guard location >= 0, location + delLen <= ns.length else {
            return nil
        }
        let range = NSRange(location: location, length: delLen)
        return (ns.replacingCharacters(in: range, with: insertedText), range, insertedText)
    }

    /// Applies the patch backward (undo). Returns `nil` if the range is out of bounds.
    public func revert(from text: String) -> (text: String, replacementRange: NSRange, replacementText: String)? {
        let ns = text as NSString
        let insLen = (insertedText as NSString).length
        guard location >= 0, location + insLen <= ns.length else {
            return nil
        }
        let range = NSRange(location: location, length: insLen)
        return (ns.replacingCharacters(in: range, with: deletedText), range, deletedText)
    }

    private static func isHighSurrogate(_ unit: unichar) -> Bool {
        unit >= 0xD800 && unit <= 0xDBFF
    }

    private static func isLowSurrogate(_ unit: unichar) -> Bool {
        unit >= 0xDC00 && unit <= 0xDFFF
    }
}

/// One undo/redo step in memory and on disk.
public struct NoteHistoryStep: Equatable, Codable, Sendable {
    public let timestamp: Date
    public let patch: NotePatch
    public let selectionBefore: NoteSelectionRange
    public let selectionAfter: NoteSelectionRange

    public init(
        timestamp: Date,
        patch: NotePatch,
        selectionBefore: NoteSelectionRange,
        selectionAfter: NoteSelectionRange
    ) {
        self.timestamp = timestamp
        self.patch = patch
        self.selectionBefore = selectionBefore
        self.selectionAfter = selectionAfter
    }
}

/// Result of an undo or redo operation for the editor view to apply.
public struct NoteHistoryTransition: Equatable, Sendable {
    public let newText: String
    public let replacementRange: NSRange
    public let replacementText: String
    public let newSelectedRange: NSRange

    public init(
        newText: String,
        replacementRange: NSRange,
        replacementText: String,
        newSelectedRange: NSRange
    ) {
        self.newText = newText
        self.replacementRange = replacementRange
        self.replacementText = replacementText
        self.newSelectedRange = newSelectedRange
    }
}

/// Append-only, 7-day-retained persistent undo/redo history for the single note.
///
/// File format (`history.jsonl`), one JSON object per line:
/// - `{"t":"b","ts":<epoch>,"text":"..."}` — base snapshot
/// - `{"t":"p","ts":<epoch>,"loc":0,"del":"","ins":"hi","sb":[0,0],"sa":[2,0]}` — patch step
/// - `{"t":"u","ts":<epoch>}` — undo cursor move (step backward)
/// - `{"t":"r","ts":<epoch>}` — redo cursor move (step forward)
///
/// Because undo/redo moves are also appended as tiny records, even the exact
/// undo/redo cursor position survives app quit and relaunch.
public final class NoteHistoryLog {
    public static let defaultRetentionInterval: TimeInterval = 7 * 24 * 60 * 60 // 7 days
    public static let defaultCoalesceInterval: TimeInterval = 0.8

    public let fileURL: URL
    public let retentionInterval: TimeInterval
    public let coalesceInterval: TimeInterval

    private var baseText: String
    private var baseTimestamp: Date
    private var undoStack: [NoteHistoryStep] = []
    private var redoStack: [NoteHistoryStep] = []
    private var currentText: String
    private var forceBoundaryNextEdit = true

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoCount: Int { undoStack.count }
    public var redoCount: Int { redoStack.count }
    public var text: String { currentText }

    public init(
        fileURL: URL,
        initialText: String,
        now: Date = Date(),
        retentionInterval: TimeInterval = NoteHistoryLog.defaultRetentionInterval,
        coalesceInterval: TimeInterval = NoteHistoryLog.defaultCoalesceInterval
    ) {
        self.fileURL = fileURL
        self.retentionInterval = retentionInterval
        self.coalesceInterval = coalesceInterval
        self.baseText = initialText
        self.baseTimestamp = now
        self.currentText = initialText

        loadAndReconcile(diskText: initialText, now: now)
    }

    /// Forces the next edit to start a new undo step instead of coalescing
    /// with the previous one (call after structural edits, paste, or newline).
    public func breakCoalescing() {
        forceBoundaryNextEdit = true
    }

    /// Records a transition from the current text to `newText`.
    /// Coalesces rapid typing/deletion bursts inside `coalesceInterval`
    /// unless `breakCoalescing` is `true` or `breakCoalescing()` was called.
    @discardableResult
    public func recordEdit(
        to newText: String,
        selectionBefore: NoteSelectionRange,
        selectionAfter: NoteSelectionRange,
        now: Date = Date(),
        breakCoalescing: Bool = false
    ) -> Bool {
        guard newText != currentText else { return false }

        let patch = NotePatch.compute(from: currentText, to: newText)
        guard !patch.isEmpty else { return false }

        let previousText = currentText
        currentText = newText

        let shouldBreak = breakCoalescing || forceBoundaryNextEdit
        forceBoundaryNextEdit = breakCoalescing

        // Coalesce with the top undo step if we're in the same typing burst
        // and nothing is on the redo stack.
        if !shouldBreak,
           redoStack.isEmpty,
           let last = undoStack.last,
           now.timeIntervalSince(last.timestamp) <= coalesceInterval,
           shouldCoalesce(previous: last.patch, next: patch) {
            let textBeforeLast = last.patch.revert(from: previousText)?.text ?? previousText
            let mergedPatch = NotePatch.compute(from: textBeforeLast, to: newText)
            let mergedStep = NoteHistoryStep(
                timestamp: now,
                patch: mergedPatch,
                selectionBefore: last.selectionBefore,
                selectionAfter: selectionAfter
            )
            undoStack[undoStack.count - 1] = mergedStep
            // On disk, replace the top entry cleanly when we compact; for
            // O(1) append we write the incremental patch so no crash loses data.
            appendRecord(.patch(
                timestamp: now.timeIntervalSince1970,
                loc: patch.location,
                del: patch.deletedText,
                ins: patch.insertedText,
                sb: [selectionBefore.location, selectionBefore.length],
                sa: [selectionAfter.location, selectionAfter.length]
            ))
            return true
        }

        let step = NoteHistoryStep(
            timestamp: now,
            patch: patch,
            selectionBefore: selectionBefore,
            selectionAfter: selectionAfter
        )
        undoStack.append(step)
        redoStack.removeAll()
        appendRecord(.patch(
            timestamp: now.timeIntervalSince1970,
            loc: patch.location,
            del: patch.deletedText,
            ins: patch.insertedText,
            sb: [selectionBefore.location, selectionBefore.length],
            sa: [selectionAfter.location, selectionAfter.length]
        ))
        return true
    }

    /// Steps backward one undo entry. Returns `nil` when there is nothing to undo.
    public func undo(now: Date = Date()) -> NoteHistoryTransition? {
        guard let step = undoStack.popLast(),
              let reverted = step.patch.revert(from: currentText)
        else { return nil }

        currentText = reverted.text
        redoStack.append(step)
        forceBoundaryNextEdit = true
        appendRecord(.undo(timestamp: now.timeIntervalSince1970))

        let clampedSelection = step.selectionBefore.clamped(toLength: (currentText as NSString).length)
        return NoteHistoryTransition(
            newText: currentText,
            replacementRange: reverted.replacementRange,
            replacementText: reverted.replacementText,
            newSelectedRange: clampedSelection.nsRange
        )
    }

    /// Steps forward one redo entry. Returns `nil` when there is nothing to redo.
    public func redo(now: Date = Date()) -> NoteHistoryTransition? {
        guard let step = redoStack.popLast(),
              let applied = step.patch.apply(to: currentText)
        else { return nil }

        currentText = applied.text
        undoStack.append(step)
        forceBoundaryNextEdit = true
        appendRecord(.redo(timestamp: now.timeIntervalSince1970))

        let clampedSelection = step.selectionAfter.clamped(toLength: (currentText as NSString).length)
        return NoteHistoryTransition(
            newText: currentText,
            replacementRange: applied.replacementRange,
            replacementText: applied.replacementText,
            newSelectedRange: clampedSelection.nsRange
        )
    }

    /// Drops history steps older than `retentionInterval` (default 7 days),
    /// advances `baseText` accordingly so remaining patches stay valid, and
    /// atomically rewrites `history.jsonl`.
    public func pruneAndCompact(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-retentionInterval)

        var newBase = baseText
        var newBaseTime = baseTimestamp
        var keptUndo: [NoteHistoryStep] = []
        var dropping = true

        for step in undoStack {
            if dropping && step.timestamp < cutoff {
                if let applied = step.patch.apply(to: newBase) {
                    newBase = applied.text
                    newBaseTime = step.timestamp
                } else {
                    // Should not happen, but stay safe by keeping the step.
                    dropping = false
                    keptUndo.append(step)
                }
            } else {
                dropping = false
                keptUndo.append(step)
            }
        }

        let keptRedo = redoStack.filter { $0.timestamp >= cutoff }

        baseText = newBase
        baseTimestamp = newBaseTime
        undoStack = keptUndo
        redoStack = keptRedo
        rewriteCompactFile()
    }

    // MARK: - Coalescing heuristic

    private func shouldCoalesce(previous: NotePatch, next: NotePatch) -> Bool {
        let prevIsInsert = previous.deletedText.isEmpty && !previous.insertedText.isEmpty
        let nextIsInsert = next.deletedText.isEmpty && !next.insertedText.isEmpty
        let prevIsDelete = previous.insertedText.isEmpty && !previous.deletedText.isEmpty
        let nextIsDelete = next.insertedText.isEmpty && !next.deletedText.isEmpty

        if prevIsInsert && nextIsInsert {
            // Only coalesce single small insertions directly following the previous insert,
            // and break on newlines so paragraphs undo cleanly.
            guard next.insertedText.count == 1,
                  !next.insertedText.contains("\n"),
                  !previous.insertedText.contains("\n")
            else { return false }
            let prevEnd = previous.location + (previous.insertedText as NSString).length
            return next.location == prevEnd
        }

        if prevIsDelete && nextIsDelete {
            guard next.deletedText.count == 1,
                  !next.deletedText.contains("\n"),
                  !previous.deletedText.contains("\n")
            else { return false }
            let nextEnd = next.location + (next.deletedText as NSString).length
            // Backspace deletes backwards immediately before previous.location.
            return nextEnd == previous.location || next.location == previous.location
        }

        return false
    }

    // MARK: - Persistence

    private enum LogRecord: Codable {
        case base(timestamp: Double, text: String)
        case patch(timestamp: Double, loc: Int, del: String, ins: String, sb: [Int], sa: [Int])
        case undo(timestamp: Double)
        case redo(timestamp: Double)

        enum CodingKeys: String, CodingKey {
            case t, ts, text, loc, del, ins, sb, sa
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let kind = try c.decode(String.self, forKey: .t)
            let ts = try c.decode(Double.self, forKey: .ts)
            switch kind {
            case "b":
                self = .base(timestamp: ts, text: try c.decode(String.self, forKey: .text))
            case "p":
                self = .patch(
                    timestamp: ts,
                    loc: try c.decode(Int.self, forKey: .loc),
                    del: try c.decode(String.self, forKey: .del),
                    ins: try c.decode(String.self, forKey: .ins),
                    sb: try c.decode([Int].self, forKey: .sb),
                    sa: try c.decode([Int].self, forKey: .sa)
                )
            case "u":
                self = .undo(timestamp: ts)
            case "r":
                self = .redo(timestamp: ts)
            default:
                throw DecodingError.dataCorruptedError(
                    forKey: .t,
                    in: c,
                    debugDescription: "Unknown history record type: \(kind)"
                )
            }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .base(let ts, let text):
                try c.encode("b", forKey: .t)
                try c.encode(ts, forKey: .ts)
                try c.encode(text, forKey: .text)
            case .patch(let ts, let loc, let del, let ins, let sb, let sa):
                try c.encode("p", forKey: .t)
                try c.encode(ts, forKey: .ts)
                try c.encode(loc, forKey: .loc)
                try c.encode(del, forKey: .del)
                try c.encode(ins, forKey: .ins)
                try c.encode(sb, forKey: .sb)
                try c.encode(sa, forKey: .sa)
            case .undo(let ts):
                try c.encode("u", forKey: .t)
                try c.encode(ts, forKey: .ts)
            case .redo(let ts):
                try c.encode("r", forKey: .t)
                try c.encode(ts, forKey: .ts)
            }
        }
    }

    private func loadAndReconcile(diskText: String, now: Date) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path),
              let raw = try? Data(contentsOf: fileURL),
              !raw.isEmpty
        else {
            baseText = diskText
            baseTimestamp = now
            currentText = diskText
            undoStack = []
            redoStack = []
            rewriteCompactFile()
            return
        }

        let lines = raw.split(separator: 0x0A, omittingEmptySubsequences: true)
        var loadedBase = ""
        var loadedBaseTime = now
        var hasBase = false
        var loadedUndo: [NoteHistoryStep] = []
        var loadedRedo: [NoteHistoryStep] = []
        var reconstructed = ""
        var hadCorruptLine = false
        var recordCount = 0

        for line in lines {
            guard let record = try? decoder.decode(LogRecord.self, from: Data(line)) else {
                hadCorruptLine = true
                continue
            }
            recordCount += 1
            switch record {
            case .base(let ts, let text):
                loadedBase = text
                loadedBaseTime = Date(timeIntervalSince1970: ts)
                reconstructed = text
                loadedUndo = []
                loadedRedo = []
                hasBase = true

            case .patch(let ts, let loc, let del, let ins, let sb, let sa):
                let patch = NotePatch(location: loc, deletedText: del, insertedText: ins)
                guard let applied = patch.apply(to: reconstructed) else {
                    hadCorruptLine = true
                    continue
                }
                let selBefore = sb.count == 2 ? NoteSelectionRange(location: sb[0], length: sb[1]) : NoteSelectionRange(location: loc, length: 0)
                let selAfter = sa.count == 2 ? NoteSelectionRange(location: sa[0], length: sa[1]) : NoteSelectionRange(location: loc + (ins as NSString).length, length: 0)
                let step = NoteHistoryStep(
                    timestamp: Date(timeIntervalSince1970: ts),
                    patch: patch,
                    selectionBefore: selBefore,
                    selectionAfter: selAfter
                )
                reconstructed = applied.text
                loadedUndo.append(step)
                loadedRedo.removeAll()

            case .undo:
                guard let step = loadedUndo.popLast(),
                      let reverted = step.patch.revert(from: reconstructed)
                else { continue }
                reconstructed = reverted.text
                loadedRedo.append(step)

            case .redo:
                guard let step = loadedRedo.popLast(),
                      let applied = step.patch.apply(to: reconstructed)
                else { continue }
                reconstructed = applied.text
                loadedUndo.append(step)
            }
        }

        if !hasBase {
            baseText = diskText
            baseTimestamp = now
            currentText = diskText
            undoStack = []
            redoStack = []
            rewriteCompactFile()
            return
        }

        baseText = loadedBase
        baseTimestamp = loadedBaseTime
        currentText = reconstructed
        undoStack = loadedUndo
        redoStack = loadedRedo

        // Coalesce consecutive single-char burst steps on reload so disk
        // append simplicity still yields smooth word/burst Cmd+Z.
        if !undoStack.isEmpty {
            coalesceLoadedUndoStack()
        }

        // If note.md was modified externally while the app wasn't running,
        // record a patch so external edits are preserved and undoable.
        if currentText != diskText {
            let patch = NotePatch.compute(from: currentText, to: diskText)
            let len = (diskText as NSString).length
            let step = NoteHistoryStep(
                timestamp: now,
                patch: patch,
                selectionBefore: NoteSelectionRange(location: min(patch.location, (currentText as NSString).length), length: 0),
                selectionAfter: NoteSelectionRange(location: min(patch.location + (patch.insertedText as NSString).length, len), length: 0)
            )
            currentText = diskText
            undoStack.append(step)
            redoStack.removeAll()
            appendRecord(.patch(
                timestamp: now.timeIntervalSince1970,
                loc: patch.location,
                del: patch.deletedText,
                ins: patch.insertedText,
                sb: [step.selectionBefore.location, step.selectionBefore.length],
                sa: [step.selectionAfter.location, step.selectionAfter.length]
            ))
        }

        // Prune entries older than 7 days, or rewrite if we saw corruption or lots of records.
        let cutoff = now.addingTimeInterval(-retentionInterval)
        let hasExpired = undoStack.first.map { $0.timestamp < cutoff } ?? false
            || redoStack.contains { $0.timestamp < cutoff }
        if hasExpired || hadCorruptLine || recordCount > undoStack.count + redoStack.count + 200 {
            pruneAndCompact(now: now)
        }
    }

    private func coalesceLoadedUndoStack() {
        // Reconstruct text at each boundary safely from baseText.
        var running = baseText
        var merged: [NoteHistoryStep] = []

        for step in undoStack {
            guard let applied = step.patch.apply(to: running) else {
                merged.append(step)
                continue
            }
            if let last = merged.last,
               redoStack.isEmpty,
               step.timestamp.timeIntervalSince(last.timestamp) <= coalesceInterval,
               shouldCoalesce(previous: last.patch, next: step.patch),
               let beforeLast = last.patch.revert(from: running)?.text {
                let combined = NotePatch.compute(from: beforeLast, to: applied.text)
                merged[merged.count - 1] = NoteHistoryStep(
                    timestamp: step.timestamp,
                    patch: combined,
                    selectionBefore: last.selectionBefore,
                    selectionAfter: step.selectionAfter
                )
            } else {
                merged.append(step)
            }
            running = applied.text
        }
        undoStack = merged
    }

    private func appendRecord(_ record: LogRecord) {
        guard var data = try? encoder.encode(record) else { return }
        data.append(0x0A) // '\n'

        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: fileURL.path) {
            try? data.write(to: fileURL, options: [.atomic])
            return
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else {
            rewriteCompactFile()
            return
        }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            rewriteCompactFile()
        }
    }

    private func rewriteCompactFile() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var output = Data()
        func appendLine(_ record: LogRecord) {
            if let data = try? encoder.encode(record) {
                output.append(data)
                output.append(0x0A)
            }
        }

        appendLine(.base(timestamp: baseTimestamp.timeIntervalSince1970, text: baseText))

        // Write undo stack in order, then redo stack in reverse (so we can emit
        // one undo per redo step and land on the exact current state).
        for step in undoStack {
            appendLine(.patch(
                timestamp: step.timestamp.timeIntervalSince1970,
                loc: step.patch.location,
                del: step.patch.deletedText,
                ins: step.patch.insertedText,
                sb: [step.selectionBefore.location, step.selectionBefore.length],
                sa: [step.selectionAfter.location, step.selectionAfter.length]
            ))
        }
        for step in redoStack.reversed() {
            appendLine(.patch(
                timestamp: step.timestamp.timeIntervalSince1970,
                loc: step.patch.location,
                del: step.patch.deletedText,
                ins: step.patch.insertedText,
                sb: [step.selectionBefore.location, step.selectionBefore.length],
                sa: [step.selectionAfter.location, step.selectionAfter.length]
            ))
        }
        for step in redoStack {
            appendLine(.undo(timestamp: step.timestamp.timeIntervalSince1970))
        }

        try? output.write(to: fileURL, options: [.atomic])
    }
}
