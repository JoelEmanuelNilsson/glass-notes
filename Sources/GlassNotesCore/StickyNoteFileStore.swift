import Foundation

/// File-backed persistence for the sticky board.
///
/// Layout of the base directory:
///
///     GlassNotes/
///       board-layout.json   (visibility, active note, frames, timestamps)
///       notes/
///         <note-id>.md      (plain markdown, one file per note)
public final class StickyNoteFileStore: Sendable {
    public let baseDirectoryURL: URL
    public let notesDirectoryURL: URL
    public let layoutFileURL: URL

    public static func defaultDirectoryURL() -> URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("GlassNotes", isDirectory: true)
    }

    public init(baseDirectoryURL: URL = StickyNoteFileStore.defaultDirectoryURL()) {
        self.baseDirectoryURL = baseDirectoryURL
        self.notesDirectoryURL = baseDirectoryURL.appendingPathComponent("notes", isDirectory: true)
        self.layoutFileURL = baseDirectoryURL.appendingPathComponent("board-layout.json", isDirectory: false)
    }

    /// Loads the saved board. Returns an empty hidden board when no layout
    /// file exists yet. A note whose markdown file is missing loads with
    /// empty content. At most `StickyBoardState.maxNoteCount` notes load.
    public func loadBoardState() throws -> StickyBoardState {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: layoutFileURL.path) else {
            return StickyBoardState()
        }
        let data = try Data(contentsOf: layoutFileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let layout = try decoder.decode(PersistedBoardLayout.self, from: data)

        let notes = try layout.notes.prefix(StickyBoardState.maxNoteCount).map { persisted -> StickyNoteRecord in
            let noteFileURL = notesDirectoryURL.appendingPathComponent(persisted.id.filename, isDirectory: false)
            let markdownContent: String
            if fileManager.fileExists(atPath: noteFileURL.path) {
                markdownContent = try String(contentsOf: noteFileURL, encoding: .utf8)
            } else {
                markdownContent = ""
            }
            return StickyNoteRecord(
                id: persisted.id,
                frame: persisted.frame,
                markdownContent: markdownContent,
                createdAt: persisted.createdAt,
                updatedAt: persisted.updatedAt
            )
        }

        var state = StickyBoardState(
            visibility: layout.visibility,
            notes: notes,
            activeNoteId: layout.activeNoteId
        )
        if let activeNoteId = state.activeNoteId,
           !notes.contains(where: { $0.id == activeNoteId }) {
            state.activeNoteId = notes.last?.id
        }
        return state
    }

    /// Atomically writes the layout (no markdown) as pretty-printed
    /// ISO8601 JSON, creating directories as needed.
    public func saveLayout(for state: StickyBoardState) throws {
        try FileManager.default.createDirectory(
            at: baseDirectoryURL,
            withIntermediateDirectories: true
        )
        let layout = PersistedBoardLayout(
            visibility: state.visibility,
            activeNoteId: state.activeNoteId,
            notes: state.notes.map {
                PersistedNote(
                    id: $0.id,
                    frame: $0.frame,
                    createdAt: $0.createdAt,
                    updatedAt: $0.updatedAt
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(layout)
        try data.write(to: layoutFileURL, options: [.atomic])
    }

    /// Atomically writes the note's markdown to `notes/<id>.md`, then saves
    /// the layout for `state`.
    public func saveNote(_ note: StickyNoteRecord, in state: StickyBoardState) throws {
        try FileManager.default.createDirectory(
            at: notesDirectoryURL,
            withIntermediateDirectories: true
        )
        let noteFileURL = notesDirectoryURL.appendingPathComponent(note.id.filename, isDirectory: false)
        try note.markdownContent.write(to: noteFileURL, atomically: true, encoding: .utf8)
        try saveLayout(for: state)
    }

    /// Deletes `notes/<id>.md` when it exists, then saves the layout for
    /// `state`.
    public func deleteNoteFile(id: StickyNoteId, in state: StickyBoardState) throws {
        let noteFileURL = notesDirectoryURL.appendingPathComponent(id.filename, isDirectory: false)
        if FileManager.default.fileExists(atPath: noteFileURL.path) {
            try FileManager.default.removeItem(at: noteFileURL)
        }
        try saveLayout(for: state)
    }

    // MARK: - Persisted layout payload

    private struct PersistedNote: Codable, Sendable {
        let id: StickyNoteId
        let frame: StickyNoteFrame
        let createdAt: Date
        let updatedAt: Date
    }

    private struct PersistedBoardLayout: Codable, Sendable {
        let visibility: StickyBoardVisibility
        let activeNoteId: StickyNoteId?
        let notes: [PersistedNote]
    }
}
