import Foundation

public enum MarkdownTokenKind: Equatable, Sendable {
    case heading1
    case heading2
    case heading3
    case syntaxMarker
    case bold
    case italic
    case inlineCode
    case checkboxUnchecked
    case checkboxChecked
    case completedTaskBody
    case bulletMarker
}

/// A styled region of markdown text. `range` is a UTF-16 offset range
/// matching `NSString` / `NSTextView`.
public struct MarkdownStyleToken: Equatable, Sendable {
    public let kind: MarkdownTokenKind
    public let range: NSRange

    public init(kind: MarkdownTokenKind, range: NSRange) {
        self.kind = kind
        self.range = range
    }
}

/// Scans markdown text and emits style tokens: headings, todos,
/// bullets and inline code/bold/italic. Every emitted range lies
/// strictly inside the text's UTF-16 bounds.
public enum MarkdownStyleTokenizer {

    public static func tokenize(_ text: String) -> [MarkdownStyleToken] {
        let ns = text as NSString
        var tokens: [MarkdownStyleToken] = []

        for slice in lineSlices(in: ns) {
            let lineStart = slice.location
            let lineEnd = slice.location + slice.length
            guard slice.length > 0 else {
                continue
            }

            let indentLength = leadingIndentLength(in: ns, lineStart: lineStart, lineEnd: lineEnd)
            let contentStart = lineStart + indentLength

            var inlineStart = contentStart
            var handledByLineRule = false

            // Headings: hashes plus one space (or end of line) at the
            // first non-indent position.
            let hashCount = countHashes(in: ns, from: contentStart, to: lineEnd)
            if hashCount >= 1, hashCount <= 6 {
                let afterHashes = contentStart + hashCount
                let markerLength: Int
                if afterHashes < lineEnd, ns.character(at: afterHashes) == 32 {
                    markerLength = hashCount + 1
                } else if afterHashes == lineEnd {
                    markerLength = hashCount
                } else {
                    markerLength = 0
                }
                if markerLength > 0 {
                    handledByLineRule = true
                    tokens.append(MarkdownStyleToken(
                        kind: .syntaxMarker,
                        range: NSRange(location: contentStart, length: markerLength)
                    ))
                    let headingKind: MarkdownTokenKind?
                    switch hashCount {
                    case 1: headingKind = .heading1
                    case 2: headingKind = .heading2
                    case 3: headingKind = .heading3
                    default: headingKind = nil
                    }
                    if let headingKind {
                        tokens.append(MarkdownStyleToken(
                            kind: headingKind,
                            range: NSRange(location: lineStart, length: slice.length)
                        ))
                    }
                    inlineStart = contentStart + markerLength
                }
            }

            if !handledByLineRule, let todo = todoMarker(in: ns, at: contentStart, lineEnd: lineEnd) {
                tokens.append(MarkdownStyleToken(
                    kind: todo.checked ? .checkboxChecked : .checkboxUnchecked,
                    range: NSRange(location: contentStart, length: 5)
                ))
                inlineStart = contentStart + todo.markerLength
                if todo.checked, inlineStart < lineEnd {
                    tokens.append(MarkdownStyleToken(
                        kind: .completedTaskBody,
                        range: NSRange(location: inlineStart, length: lineEnd - inlineStart)
                    ))
                }
            } else if !handledByLineRule, isBulletStart(in: ns, at: contentStart, lineEnd: lineEnd) {
                tokens.append(MarkdownStyleToken(
                    kind: .bulletMarker,
                    range: NSRange(location: contentStart, length: 2)
                ))
                inlineStart = contentStart + 2
            }

            tokenizeInline(
                in: ns,
                from: inlineStart,
                to: lineEnd,
                appendingTo: &tokens
            )
        }

        return tokens
    }

    // MARK: - Inline scanning

    /// Left-to-right scan for `` `code` ``, `**bold**` and `*italic*`.
    /// The style token covers the whole span; delimiters also get a
    /// `syntaxMarker` token each.
    private static func tokenizeInline(
        in ns: NSString,
        from start: Int,
        to end: Int,
        appendingTo tokens: inout [MarkdownStyleToken]
    ) {
        var index = start
        while index < end {
            let character = ns.character(at: index)

            if character == 96 { // '`'
                if let closing = findCharacter(96, in: ns, from: index + 1, to: end), closing > index + 1 {
                    tokens.append(MarkdownStyleToken(
                        kind: .syntaxMarker,
                        range: NSRange(location: index, length: 1)
                    ))
                    tokens.append(MarkdownStyleToken(
                        kind: .inlineCode,
                        range: NSRange(location: index, length: closing - index + 1)
                    ))
                    tokens.append(MarkdownStyleToken(
                        kind: .syntaxMarker,
                        range: NSRange(location: closing, length: 1)
                    ))
                    index = closing + 1
                    continue
                }
                index += 1
                continue
            }

            if character == 42, // '*'
               index + 1 < end,
               ns.character(at: index + 1) == 42 {
                if let closing = findDoubleStar(in: ns, from: index + 2, to: end), closing > index + 2 {
                    tokens.append(MarkdownStyleToken(
                        kind: .syntaxMarker,
                        range: NSRange(location: index, length: 2)
                    ))
                    tokens.append(MarkdownStyleToken(
                        kind: .bold,
                        range: NSRange(location: index, length: closing - index + 2)
                    ))
                    tokens.append(MarkdownStyleToken(
                        kind: .syntaxMarker,
                        range: NSRange(location: closing, length: 2)
                    ))
                    index = closing + 2
                    continue
                }
                index += 1
                continue
            }

            if character == 42 { // '*'
                if let closing = findCharacter(42, in: ns, from: index + 1, to: end), closing > index + 1 {
                    tokens.append(MarkdownStyleToken(
                        kind: .syntaxMarker,
                        range: NSRange(location: index, length: 1)
                    ))
                    tokens.append(MarkdownStyleToken(
                        kind: .italic,
                        range: NSRange(location: index, length: closing - index + 1)
                    ))
                    tokens.append(MarkdownStyleToken(
                        kind: .syntaxMarker,
                        range: NSRange(location: closing, length: 1)
                    ))
                    index = closing + 1
                    continue
                }
                index += 1
                continue
            }

            index += 1
        }
    }

    // MARK: - Private helpers

    private static func lineSlices(in ns: NSString) -> [NSRange] {
        var slices: [NSRange] = []
        var start = 0
        while true {
            var end = start
            while end < ns.length && ns.character(at: end) != 10 { // '\n'
                end += 1
            }
            slices.append(NSRange(location: start, length: end - start))
            if end >= ns.length {
                break
            }
            start = end + 1
        }
        return slices
    }

    private static func leadingIndentLength(in ns: NSString, lineStart: Int, lineEnd: Int) -> Int {
        var index = lineStart
        while index < lineEnd {
            let character = ns.character(at: index)
            if character == 32 || character == 9 {
                index += 1
            } else {
                break
            }
        }
        return index - lineStart
    }

    private static func countHashes(in ns: NSString, from start: Int, to end: Int) -> Int {
        var index = start
        while index < end && ns.character(at: index) == 35 { // '#'
            index += 1
        }
        return index - start
    }

    /// Matches `- [ ]` / `- [x]` / `- [X]` at `start`, returning whether
    /// the box is checked and the marker length including one following
    /// space when present.
    private static func todoMarker(
        in ns: NSString,
        at start: Int,
        lineEnd: Int
    ) -> (checked: Bool, markerLength: Int)? {
        guard lineEnd - start >= 5,
              ns.character(at: start) == 45, // '-'
              ns.character(at: start + 1) == 32, // ' '
              ns.character(at: start + 2) == 91, // '['
              ns.character(at: start + 4) == 93 else { // ']'
            return nil
        }
        let inside = ns.character(at: start + 3)
        guard inside == 32 || inside == 120 || inside == 88 else {
            return nil
        }
        let markerLength = lineEnd - start > 5 && ns.character(at: start + 5) == 32 ? 6 : 5
        return (checked: inside != 32, markerLength: markerLength)
    }

    private static func isBulletStart(in ns: NSString, at start: Int, lineEnd: Int) -> Bool {
        lineEnd - start >= 2
            && ns.character(at: start) == 45 // '-'
            && ns.character(at: start + 1) == 32 // ' '
    }

    private static func findCharacter(_ target: unichar, in ns: NSString, from start: Int, to end: Int) -> Int? {
        var index = start
        while index < end {
            if ns.character(at: index) == target {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func findDoubleStar(in ns: NSString, from start: Int, to end: Int) -> Int? {
        var index = start
        while index + 1 < end {
            if ns.character(at: index) == 42 && ns.character(at: index + 1) == 42 {
                return index
            }
            index += 1
        }
        return nil
    }
}
