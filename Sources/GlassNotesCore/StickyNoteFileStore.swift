import Foundation

/// File-backed persistence for the single continuous note.
///
/// Layout of the base directory:
///
///     GlassNotes/
///       note.md         (the single continuous markdown file)
///       state.json      (visibility, frame, updatedAt)
///       history.jsonl   (append-only 7-day undo/redo history)
///
/// If a legacy multi-note store (`board-layout.json` + `notes/<uuid>.md`) is
/// present and `state.json` / `note.md` do not exist yet, it is migrated
/// automatically without deleting the legacy files.
public final class StickyNoteFileStore: Sendable {
    public let baseDirectoryURL: URL
    public let noteFileURL: URL
    public let stateFileURL: URL
    public let historyFileURL: URL

    // Legacy paths for one-time migration.
    public let legacyLayoutFileURL: URL
    public let legacyNotesDirectoryURL: URL

    public static func defaultDirectoryURL() -> URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("GlassNotes", isDirectory: true)
    }

    public init(baseDirectoryURL: URL = StickyNoteFileStore.defaultDirectoryURL()) {
        self.baseDirectoryURL = baseDirectoryURL
        self.noteFileURL = baseDirectoryURL.appendingPathComponent("note.md", isDirectory: false)
        self.stateFileURL = baseDirectoryURL.appendingPathComponent("state.json", isDirectory: false)
        self.historyFileURL = baseDirectoryURL.appendingPathComponent("history.jsonl", isDirectory: false)
        self.legacyLayoutFileURL = baseDirectoryURL.appendingPathComponent("board-layout.json", isDirectory: false)
        self.legacyNotesDirectoryURL = baseDirectoryURL.appendingPathComponent("notes", isDirectory: true)
    }

    /// Loads the saved single note, migrating from the legacy multi-note
    /// format if needed. Returns a default hidden empty state when no files
    /// exist yet.
    public func loadState() throws -> SingleNoteState {
        let fm = FileManager.default

        if fm.fileExists(atPath: stateFileURL.path) || fm.fileExists(atPath: noteFileURL.path) {
            let markdownContent: String
            if fm.fileExists(atPath: noteFileURL.path) {
                markdownContent = try String(contentsOf: noteFileURL, encoding: .utf8)
            } else {
                markdownContent = ""
            }

            if fm.fileExists(atPath: stateFileURL.path) {
                let data = try Data(contentsOf: stateFileURL)
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let persisted = try decoder.decode(PersistedNoteState.self, from: data)
                return SingleNoteState(
                    visibility: persisted.visibility,
                    frame: persisted.frame,
                    markdownContent: markdownContent,
                    updatedAt: persisted.updatedAt
                )
            }

            return SingleNoteState(
                visibility: .hidden,
                frame: nil,
                markdownContent: markdownContent
            )
        }

        if let migrated = try migrateLegacyBoardIfPresent() {
            try saveNoteContent(migrated.markdownContent)
            try saveMetadata(for: migrated)
            return migrated
        }

        return SingleNoteState()
    }

    /// Atomically writes `state.json` (visibility, frame, updatedAt).
    public func saveMetadata(for state: SingleNoteState) throws {
        try FileManager.default.createDirectory(
            at: baseDirectoryURL,
            withIntermediateDirectories: true
        )
        let persisted = PersistedNoteState(
            visibility: state.visibility,
            frame: state.frame,
            updatedAt: state.updatedAt
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(persisted)
        try data.write(to: stateFileURL, options: [.atomic])
    }

    /// Atomically writes `note.md`.
    public func saveNoteContent(_ content: String) throws {
        try FileManager.default.createDirectory(
            at: baseDirectoryURL,
            withIntermediateDirectories: true
        )
        try content.write(to: noteFileURL, atomically: true, encoding: .utf8)
    }

    /// Atomically writes `note.md` and `state.json`.
    public func save(state: SingleNoteState) throws {
        try saveNoteContent(state.markdownContent)
        try saveMetadata(for: state)
    }

    // MARK: - Legacy migration

    private func migrateLegacyBoardIfPresent() throws -> SingleNoteState? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyLayoutFileURL.path) else {
            return nil
        }

        let data = try Data(contentsOf: legacyLayoutFileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let layout = try decoder.decode(LegacyBoardLayout.self, from: data)

        guard !layout.notes.isEmpty else {
            return SingleNoteState(visibility: layout.visibility)
        }

        let activeNote = layout.notes.first(where: { $0.id == layout.activeNoteId }) ?? layout.notes.first!
        var nonEmptyTexts: [String] = []
        var latestUpdated = activeNote.updatedAt

        for note in layout.notes {
            if note.updatedAt > latestUpdated {
                latestUpdated = note.updatedAt
            }
            let fileURL = legacyNotesDirectoryURL.appendingPathComponent(
                "\(note.id.rawValue.uuidString.lowercased()).md",
                isDirectory: false
            )
            if fm.fileExists(atPath: fileURL.path),
               let content = try? String(contentsOf: fileURL, encoding: .utf8),
               !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                nonEmptyTexts.append(content)
            }
        }

        let mergedContent = nonEmptyTexts.joined(separator: "\n\n---\n\n")
        return SingleNoteState(
            visibility: layout.visibility,
            frame: activeNote.frame,
            markdownContent: mergedContent,
            updatedAt: latestUpdated
        )
    }

    // MARK: - Codable payloads

    private struct PersistedNoteState: Codable, Sendable {
        let visibility: StickyBoardVisibility
        let frame: StickyNoteFrame?
        let updatedAt: Date
    }

    private struct LegacyNoteId: Hashable, Codable, Sendable {
        let rawValue: UUID
    }

    private struct LegacyNote: Codable, Sendable {
        let id: LegacyNoteId
        let frame: StickyNoteFrame
        let createdAt: Date
        let updatedAt: Date
    }

    private struct LegacyBoardLayout: Codable, Sendable {
        let visibility: StickyBoardVisibility
        let activeNoteId: LegacyNoteId?
        let notes: [LegacyNote]
    }
}
