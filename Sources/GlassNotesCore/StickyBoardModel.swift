import Foundation

/// Unique identity of a single sticky note.
public struct StickyNoteId: Hashable, Codable, Sendable {
    public let rawValue: UUID

    public init(_ rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }

    /// File name of the note on disk, for example
    /// `3f2504e0-4f89-41d3-9a0c-0305e82c3301.md`.
    public var filename: String {
        "\(rawValue.uuidString.lowercased()).md"
    }
}

/// Screen frame of one sticky note.
public struct StickyNoteFrame: Equatable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let defaultWidth: Double = 300
    public static let defaultHeight: Double = 320
    public static let minWidth: Double = 240
    public static let minHeight: Double = 190

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// One sticky note: identity, frame, markdown text and timestamps.
public struct StickyNoteRecord: Equatable, Codable, Sendable {
    public let id: StickyNoteId
    public var frame: StickyNoteFrame
    public var markdownContent: String
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: StickyNoteId = StickyNoteId(),
        frame: StickyNoteFrame,
        markdownContent: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.frame = frame
        self.markdownContent = markdownContent
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum StickyBoardVisibility: String, Codable, Equatable, Sendable {
    case hidden
    case visible
}

/// Whole board state: visibility, the notes on the board and the active note.
public struct StickyBoardState: Equatable, Sendable {
    public static let maxNoteCount: Int = 10

    public var visibility: StickyBoardVisibility
    public var notes: [StickyNoteRecord]
    public var activeNoteId: StickyNoteId?

    public var canAddNote: Bool {
        notes.count < Self.maxNoteCount
    }

    public init(
        visibility: StickyBoardVisibility = .hidden,
        notes: [StickyNoteRecord] = [],
        activeNoteId: StickyNoteId? = nil
    ) {
        self.visibility = visibility
        self.notes = notes
        self.activeNoteId = activeNoteId
    }
}

/// Every way the board state can change.
public enum StickyBoardAction: Sendable {
    case toggleVisibility(screenVisibleFrame: StickyNoteFrame, now: Date)
    case showBoard(screenVisibleFrame: StickyNoteFrame, now: Date)
    case hideBoard
    case addNote(screenVisibleFrame: StickyNoteFrame, now: Date)
    case deleteNote(id: StickyNoteId)
    case updateNoteContent(id: StickyNoteId, markdownContent: String, now: Date)
    case updateNoteFrame(id: StickyNoteId, frame: StickyNoteFrame)
    case focusNote(id: StickyNoteId)
}

/// Side effect the caller has to perform after a reduction.
public enum StickyBoardEffect: Equatable, Sendable {
    case none
    case persistLayout
    case persistNoteAndLayout(StickyNoteId)
    case deleteNoteFileAndPersistLayout(StickyNoteId)
    case noteLimitReached
}

/// Pure reducer for `StickyBoardState`: takes an action, mutates the state
/// and reports the side effect the caller must perform.
public enum StickyBoardReducer {
    public static func reduce(_ state: inout StickyBoardState, action: StickyBoardAction) -> StickyBoardEffect {
        switch action {
        case .toggleVisibility(let screenVisibleFrame, let now):
            if state.visibility == .visible {
                state.visibility = .hidden
                return .persistLayout
            }
            return showBoard(&state, screenVisibleFrame: screenVisibleFrame, now: now)

        case .showBoard(let screenVisibleFrame, let now):
            if state.visibility == .visible {
                return .none
            }
            return showBoard(&state, screenVisibleFrame: screenVisibleFrame, now: now)

        case .hideBoard:
            if state.visibility == .hidden {
                return .none
            }
            state.visibility = .hidden
            return .persistLayout

        case .addNote(let screenVisibleFrame, let now):
            guard state.notes.count < StickyBoardState.maxNoteCount else {
                return .noteLimitReached
            }
            let frame: StickyNoteFrame
            if let anchor = anchorNote(in: state) {
                var offset = anchor.frame
                offset.x += 28
                offset.y -= 28
                frame = clamped(offset, inside: screenVisibleFrame)
            } else {
                frame = centeredFrame(in: screenVisibleFrame)
            }
            let note = StickyNoteRecord(frame: frame, createdAt: now, updatedAt: now)
            state.notes.append(note)
            state.visibility = .visible
            state.activeNoteId = note.id
            return .persistNoteAndLayout(note.id)

        case .deleteNote(let id):
            guard let index = state.notes.firstIndex(where: { $0.id == id }) else {
                return .none
            }
            state.notes.remove(at: index)
            if state.notes.isEmpty {
                state.visibility = .hidden
                state.activeNoteId = nil
            } else if state.activeNoteId == id || !hasValidActiveNote(in: state) {
                state.activeNoteId = state.notes.last?.id
            }
            return .deleteNoteFileAndPersistLayout(id)

        case .updateNoteContent(let id, let markdownContent, let now):
            guard let index = state.notes.firstIndex(where: { $0.id == id }) else {
                return .none
            }
            guard state.notes[index].markdownContent != markdownContent else {
                return .none
            }
            state.notes[index].markdownContent = markdownContent
            state.notes[index].updatedAt = now
            return .persistNoteAndLayout(id)

        case .updateNoteFrame(let id, let frame):
            guard let index = state.notes.firstIndex(where: { $0.id == id }) else {
                return .none
            }
            let clampedFrame = StickyNoteFrame(
                x: frame.x,
                y: frame.y,
                width: max(frame.width, StickyNoteFrame.minWidth),
                height: max(frame.height, StickyNoteFrame.minHeight)
            )
            guard state.notes[index].frame != clampedFrame else {
                return .none
            }
            state.notes[index].frame = clampedFrame
            return .persistLayout

        case .focusNote(let id):
            guard state.notes.contains(where: { $0.id == id }), state.activeNoteId != id else {
                return .none
            }
            state.activeNoteId = id
            return .persistLayout
        }
    }

    // MARK: - Private helpers

    private static func showBoard(
        _ state: inout StickyBoardState,
        screenVisibleFrame: StickyNoteFrame,
        now: Date
    ) -> StickyBoardEffect {
        state.visibility = .visible
        if state.notes.isEmpty {
            let note = StickyNoteRecord(
                frame: centeredFrame(in: screenVisibleFrame),
                createdAt: now,
                updatedAt: now
            )
            state.notes.append(note)
            state.activeNoteId = note.id
            return .persistNoteAndLayout(note.id)
        }
        if !hasValidActiveNote(in: state) {
            state.activeNoteId = state.notes.last?.id
        }
        return .persistLayout
    }

    private static func hasValidActiveNote(in state: StickyBoardState) -> Bool {
        guard let activeNoteId = state.activeNoteId else {
            return false
        }
        return state.notes.contains(where: { $0.id == activeNoteId })
    }

    private static func anchorNote(in state: StickyBoardState) -> StickyNoteRecord? {
        if let activeNoteId = state.activeNoteId,
           let active = state.notes.first(where: { $0.id == activeNoteId }) {
            return active
        }
        return state.notes.last
    }

    private static func centeredFrame(in screenVisibleFrame: StickyNoteFrame) -> StickyNoteFrame {
        StickyNoteFrame(
            x: screenVisibleFrame.x + max(0, (screenVisibleFrame.width - StickyNoteFrame.defaultWidth) / 2),
            y: screenVisibleFrame.y + max(0, (screenVisibleFrame.height - StickyNoteFrame.defaultHeight) / 2),
            width: StickyNoteFrame.defaultWidth,
            height: StickyNoteFrame.defaultHeight
        )
    }

    private static func clamped(_ frame: StickyNoteFrame, inside visibleFrame: StickyNoteFrame) -> StickyNoteFrame {
        let maxX = max(visibleFrame.x, visibleFrame.x + visibleFrame.width - frame.width)
        let maxY = max(visibleFrame.y, visibleFrame.y + visibleFrame.height - frame.height)
        return StickyNoteFrame(
            x: min(max(frame.x, visibleFrame.x), maxX),
            y: min(max(frame.y, visibleFrame.y), maxY),
            width: frame.width,
            height: frame.height
        )
    }
}
