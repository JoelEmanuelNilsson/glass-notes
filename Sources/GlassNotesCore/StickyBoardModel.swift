import Foundation

/// Screen frame of the single note panel.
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

    public static func centered(in visibleFrame: StickyNoteFrame) -> StickyNoteFrame {
        StickyNoteFrame(
            x: visibleFrame.x + max(0, (visibleFrame.width - defaultWidth) / 2),
            y: visibleFrame.y + max(0, (visibleFrame.height - defaultHeight) / 2),
            width: defaultWidth,
            height: defaultHeight
        )
    }

    public func clampedToMinSize() -> StickyNoteFrame {
        StickyNoteFrame(
            x: x,
            y: y,
            width: max(width, Self.minWidth),
            height: max(height, Self.minHeight)
        )
    }
}

public enum StickyBoardVisibility: String, Codable, Equatable, Sendable {
    case hidden
    case visible
}

/// Complete state of the single continuous note.
public struct SingleNoteState: Equatable, Sendable {
    public var visibility: StickyBoardVisibility
    public var frame: StickyNoteFrame?
    public var markdownContent: String
    public var updatedAt: Date

    public init(
        visibility: StickyBoardVisibility = .hidden,
        frame: StickyNoteFrame? = nil,
        markdownContent: String = "",
        updatedAt: Date = Date(timeIntervalSince1970: 0)
    ) {
        self.visibility = visibility
        self.frame = frame
        self.markdownContent = markdownContent
        self.updatedAt = updatedAt
    }
}

/// Every way the single-note state can change.
public enum SingleNoteAction: Sendable {
    case toggleVisibility(screenVisibleFrame: StickyNoteFrame)
    case show(screenVisibleFrame: StickyNoteFrame)
    case hide
    case updateContent(markdownContent: String, now: Date)
    case updateFrame(frame: StickyNoteFrame)
}

/// Side effect the caller has to perform after a reduction.
public enum SingleNoteEffect: Equatable, Sendable {
    case none
    case persistMetadata
    case persistContentAndMetadata
}

/// Pure reducer for `SingleNoteState`.
public enum SingleNoteReducer {
    public static func reduce(_ state: inout SingleNoteState, action: SingleNoteAction) -> SingleNoteEffect {
        switch action {
        case .toggleVisibility(let screenVisibleFrame):
            if state.visibility == .visible {
                state.visibility = .hidden
                return .persistMetadata
            }
            state.visibility = .visible
            if state.frame == nil {
                state.frame = StickyNoteFrame.centered(in: screenVisibleFrame)
            }
            return .persistMetadata

        case .show(let screenVisibleFrame):
            let wasHidden = state.visibility != .visible
            let neededFrame = state.frame == nil
            state.visibility = .visible
            if neededFrame {
                state.frame = StickyNoteFrame.centered(in: screenVisibleFrame)
            }
            return (wasHidden || neededFrame) ? .persistMetadata : .none

        case .hide:
            guard state.visibility != .hidden else {
                return .none
            }
            state.visibility = .hidden
            return .persistMetadata

        case .updateContent(let markdownContent, let now):
            guard state.markdownContent != markdownContent else {
                return .none
            }
            state.markdownContent = markdownContent
            state.updatedAt = now
            return .persistContentAndMetadata

        case .updateFrame(let frame):
            let clamped = frame.clampedToMinSize()
            guard state.frame != clamped else {
                return .none
            }
            state.frame = clamped
            return .persistMetadata
        }
    }
}
