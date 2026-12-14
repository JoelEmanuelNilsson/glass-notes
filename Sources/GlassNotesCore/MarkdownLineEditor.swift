import Foundation

/// One edit to apply to a text buffer: replace `replacementRange` with
/// `replacementText`, then select `newSelectedRange`. All ranges are
/// UTF-16 offsets, matching `NSString` and `NSTextView`.
public struct MarkdownEditResult: Equatable, Sendable {
    public let replacementRange: NSRange
    public let replacementText: String
    public let newSelectedRange: NSRange

    public init(replacementRange: NSRange, replacementText: String, newSelectedRange: NSRange) {
        self.replacementRange = replacementRange
        self.replacementText = replacementText
        self.newSelectedRange = newSelectedRange
    }
}

/// Line-based markdown editing operations (todo/bullet prefix cycling,
/// heading cycling, inline wrap, Enter-key list continuation and checkbox
/// click hit-testing). Every range is a UTF-16 offset.
public enum MarkdownLineEditor {

    // MARK: - Todo toggle

    /// Cycles every covered line: `- [ ] ` -> `- [x] ` -> plain text,
    /// `- ` or `* ` -> `- [ ] `, plain text -> `- [ ] `. Leading
    /// spaces/tabs on each line are preserved.
    public static func toggleTodo(in text: String, selectedRange: NSRange) -> MarkdownEditResult {
        applyingLineTransform(in: text, selectedRange: selectedRange) { line in
            let indentLength = leadingIndentLength(of: line)
            let indent = utf16Substring(line, NSRange(location: 0, length: indentLength))
            let rest = utf16Substring(
                line,
                NSRange(location: indentLength, length: utf16Length(line) - indentLength)
            )

            if let item = parseListItem(line: line), case .todo(let checked) = item.kind {
                let content = utf16Substring(
                    line,
                    NSRange(location: item.contentStart, length: utf16Length(line) - item.contentStart)
                )
                if checked {
                    return CoveredLineTransform(
                        newText: indent + content,
                        indentLength: indentLength,
                        oldPrefixLength: item.contentStart,
                        newPrefixLength: indentLength
                    )
                }
                let space = item.markerLength > 5 ? " " : ""
                return CoveredLineTransform(
                    newText: indent + "- [x]" + space + content,
                    indentLength: indentLength,
                    oldPrefixLength: item.contentStart,
                    newPrefixLength: item.contentStart
                )
            }
            if rest.hasPrefix("- ") || rest.hasPrefix("* ") {
                let content = String(rest.dropFirst(2))
                return CoveredLineTransform(
                    newText: indent + "- [ ] " + content,
                    indentLength: indentLength,
                    oldPrefixLength: indentLength + 2,
                    newPrefixLength: indentLength + 6
                )
            }
            return CoveredLineTransform(
                newText: indent + "- [ ] " + rest,
                indentLength: indentLength,
                oldPrefixLength: indentLength,
                newPrefixLength: indentLength + 6
            )
        }
    }

    // MARK: - Bullet toggle

    /// If every covered line is a plain `- ` bullet (not a todo), removes
    /// `- ` from all of them. Otherwise converts every covered line
    /// (todo, `* ` or plain) to `- `. Leading whitespace is preserved.
    public static func toggleBullet(in text: String, selectedRange: NSRange) -> MarkdownEditResult {
        let ns = text as NSString
        let clamped = clampedRange(selectedRange, toLength: ns.length)
        let slices = lineSlices(in: ns)
        let covered = coveredLineSlices(slices: slices, clamped: clamped)
        let removeFromAll = covered.allSatisfy { slice in
            guard let item = parseListItem(line: slice.text), case .bullet = item.kind else {
                return false
            }
            return item.markerLength == 2
        }

        return applyingLineTransform(in: text, selectedRange: selectedRange) { line in
            let lineNS = line as NSString
            let indentLength = leadingIndentLength(of: line)
            let indent = utf16Substring(line, NSRange(location: 0, length: indentLength))

            if removeFromAll {
                let content = lineNS.substring(from: indentLength + 2)
                return CoveredLineTransform(
                    newText: indent + content,
                    indentLength: indentLength,
                    oldPrefixLength: indentLength + 2,
                    newPrefixLength: indentLength
                )
            }

            if let item = parseListItem(line: line) {
                let content = lineNS.substring(from: item.contentStart)
                return CoveredLineTransform(
                    newText: indent + "- " + content,
                    indentLength: indentLength,
                    oldPrefixLength: item.contentStart,
                    newPrefixLength: indentLength + 2
                )
            }

            let rest = lineNS.substring(from: indentLength)
            if rest.hasPrefix("* ") {
                let content = String(rest.dropFirst(2))
                return CoveredLineTransform(
                    newText: indent + "- " + content,
                    indentLength: indentLength,
                    oldPrefixLength: indentLength + 2,
                    newPrefixLength: indentLength + 2
                )
            }
            return CoveredLineTransform(
                newText: indent + "- " + rest,
                indentLength: indentLength,
                oldPrefixLength: indentLength,
                newPrefixLength: indentLength + 2
            )
        }
    }

    // MARK: - Heading toggle

    /// Cycles every covered line: plain -> `# ` -> `## ` -> plain,
    /// stripping any existing `#{1,6} ` prefix first.
    public static func toggleHeading(in text: String, selectedRange: NSRange) -> MarkdownEditResult {
        applyingLineTransform(in: text, selectedRange: selectedRange) { line in
            let lineNS = line as NSString
            let indentLength = leadingIndentLength(of: line)
            let indent = utf16Substring(line, NSRange(location: 0, length: indentLength))

            var hashCount = 0
            while indentLength + hashCount < lineNS.length,
                  lineNS.character(at: indentLength + hashCount) == 35 { // '#'
                hashCount += 1
            }

            var level = 0
            var oldMarkerLength = 0
            if hashCount >= 1, hashCount <= 6,
               indentLength + hashCount < lineNS.length,
               lineNS.character(at: indentLength + hashCount) == 32 { // ' '
                level = hashCount
                oldMarkerLength = hashCount + 1
            }

            let contentStart = indentLength + oldMarkerLength
            let content = lineNS.substring(from: contentStart)
            let newMarker: String
            switch level {
            case 0: newMarker = "# "
            case 1: newMarker = "## "
            default: newMarker = ""
            }

            return CoveredLineTransform(
                newText: indent + newMarker + content,
                indentLength: indentLength,
                oldPrefixLength: contentStart,
                newPrefixLength: indentLength + newMarker.utf16.count
            )
        }
    }

    // MARK: - Inline wrap

    /// Wraps or unwraps the selection with `marker` (for example `**`,
    /// `*` or a backtick). With an empty selection, inserts `marker`
    /// twice and leaves the cursor between them.
    public static func toggleInlineWrap(
        in text: String,
        selectedRange: NSRange,
        marker: String
    ) -> MarkdownEditResult {
        let ns = text as NSString
        let clamped = clampedRange(selectedRange, toLength: ns.length)
        let markerLength = marker.utf16.count
        let selectedText = ns.substring(with: clamped)

        guard markerLength > 0 else {
            return MarkdownEditResult(
                replacementRange: clamped,
                replacementText: selectedText,
                newSelectedRange: clamped
            )
        }

        // Empty selection: insert a marker pair, cursor between them.
        if clamped.length == 0 {
            return MarkdownEditResult(
                replacementRange: NSRange(location: clamped.location, length: 0),
                replacementText: marker + marker,
                newSelectedRange: NSRange(location: clamped.location + markerLength, length: 0)
            )
        }

        // The selection itself starts and ends with the marker: unwrap it.
        if clamped.length >= 2 * markerLength,
           selectedText.hasPrefix(marker),
           selectedText.hasSuffix(marker) {
            let inner = (selectedText as NSString).substring(
                with: NSRange(location: markerLength, length: clamped.length - 2 * markerLength)
            )
            return MarkdownEditResult(
                replacementRange: clamped,
                replacementText: inner,
                newSelectedRange: NSRange(location: clamped.location, length: inner.utf16.count)
            )
        }

        // Markers sit immediately outside the selection: remove both.
        let beforeRange = NSRange(location: clamped.location - markerLength, length: markerLength)
        let afterRange = NSRange(
            location: clamped.location + clamped.length,
            length: markerLength
        )
        if clamped.location >= markerLength,
           afterRange.location + afterRange.length <= ns.length,
           ns.substring(with: beforeRange) == marker,
           ns.substring(with: afterRange) == marker {
            return MarkdownEditResult(
                replacementRange: NSRange(
                    location: beforeRange.location,
                    length: clamped.length + 2 * markerLength
                ),
                replacementText: selectedText,
                newSelectedRange: NSRange(location: beforeRange.location, length: clamped.length)
            )
        }

        // Otherwise wrap the selection and keep the inner text selected.
        return MarkdownEditResult(
            replacementRange: clamped,
            replacementText: marker + selectedText + marker,
            newSelectedRange: NSRange(
                location: clamped.location + markerLength,
                length: clamped.length
            )
        )
    }

    // MARK: - Enter key

    /// Handles Enter in a list item. Returns `nil` when the default
    /// newline should happen instead (selection is not empty, or the
    /// cursor is not inside a list item line).
    ///
    /// - Empty list item with the cursor at the end of the line: replaces
    ///   the whole line with an empty string (exits the list).
    /// - Non-empty todo/bullet: inserts a newline plus a fresh item
    ///   marker at the cursor.
    public static func handleNewline(in text: String, selectedRange: NSRange) -> MarkdownEditResult? {
        let ns = text as NSString
        let clamped = clampedRange(selectedRange, toLength: ns.length)
        guard clamped.length == 0 else {
            return nil
        }
        let cursor = clamped.location
        let slices = lineSlices(in: ns)
        guard let slice = slices.first(where: {
            cursor >= $0.range.location && cursor <= $0.range.location + $0.range.length
        }) ?? slices.last else {
            return nil
        }

        let line = slice.text
        let lineNS = line as NSString
        let lineStart = slice.range.location
        let lineEnd = lineStart + slice.range.length

        guard let item = parseListItem(line: line) else {
            return nil
        }

        let contentAfterMarker = lineNS.substring(from: item.contentStart)

        // Empty item, cursor at end of line: exit the list.
        if cursor == lineEnd,
           contentAfterMarker.allSatisfy({ $0 == " " || $0 == "\t" }) {
            return MarkdownEditResult(
                replacementRange: slice.range,
                replacementText: "",
                newSelectedRange: NSRange(location: lineStart, length: 0)
            )
        }

        // Non-empty item: continue with a fresh marker on the new line.
        let cursorInLine = cursor - lineStart
        guard cursorInLine > item.contentStart else {
            return nil
        }
        let prefixContent = utf16Substring(
            line,
            NSRange(
                location: item.contentStart,
                length: cursorInLine - item.contentStart
            )
        )
        guard !prefixContent.isEmpty,
              !prefixContent.allSatisfy({ $0 == " " || $0 == "\t" }) else {
            return nil
        }

        let indent = utf16Substring(line, NSRange(location: 0, length: item.indentLength))
        let insertion: String
        switch item.kind {
        case .todo:
            insertion = "\n\(indent)- [ ] "
        case .bullet:
            insertion = "\n\(indent)- "
        }
        return MarkdownEditResult(
            replacementRange: NSRange(location: cursor, length: 0),
            replacementText: insertion,
            newSelectedRange: NSRange(location: cursor + insertion.utf16.count, length: 0)
        )
    }

    // MARK: - Checkbox click

    /// Toggles the checkbox on the line containing `index` when `index`
    /// falls inside the todo marker (from the indent start through `]`
    /// plus one optional following space). Returns `nil` otherwise.
    public static func toggleCheckbox(atUTF16Index index: Int, in text: String) -> MarkdownEditResult? {
        let ns = text as NSString
        guard index >= 0, index <= ns.length else {
            return nil
        }
        let slices = lineSlices(in: ns)
        guard let slice = slices.first(where: {
            index >= $0.range.location && index <= $0.range.location + $0.range.length
        }) ?? slices.last else {
            return nil
        }

        guard let item = parseListItem(line: slice.text), case .todo(let checked) = item.kind else {
            return nil
        }

        let markerStart = slice.range.location
        let markerEnd = slice.range.location + item.contentStart
        guard index >= markerStart, index < markerEnd else {
            return nil
        }

        let bracketContentLocation = slice.range.location + item.indentLength + 3
        return MarkdownEditResult(
            replacementRange: NSRange(location: bracketContentLocation, length: 1),
            replacementText: checked ? " " : "x",
            newSelectedRange: NSRange(location: index, length: 0)
        )
    }

    // MARK: - Private helpers

    private enum ListItemKind: Equatable {
        case todo(checked: Bool)
        case bullet
    }

    private struct ListItemInfo {
        let indentLength: Int
        /// Marker length after the indent, including one trailing space
        /// when present (for example 6 for `- [ ] `, 2 for `- `).
        let markerLength: Int
        let kind: ListItemKind
        /// UTF-16 offset in the line where the item content starts.
        var contentStart: Int { indentLength + markerLength }
    }

    private struct CoveredLineTransform {
        let newText: String
        let indentLength: Int
        let oldPrefixLength: Int
        let newPrefixLength: Int
    }

    private struct LineSlice {
        let range: NSRange
        let text: String
    }

    private static func utf16Length(_ string: String) -> Int {
        string.utf16.count
    }

    private static func utf16Substring(_ string: String, _ range: NSRange) -> String {
        (string as NSString).substring(with: range)
    }

    private static func clampedRange(_ range: NSRange, toLength length: Int) -> NSRange {
        let location = min(max(range.location, 0), length)
        let selectionLength = min(max(range.length, 0), length - location)
        return NSRange(location: location, length: selectionLength)
    }

    private static func leadingIndentLength(of line: String) -> Int {
        let ns = line as NSString
        var index = 0
        while index < ns.length {
            let character = ns.character(at: index)
            if character == 32 || character == 9 { // space, tab
                index += 1
            } else {
                break
            }
        }
        return index
    }

    /// Splits `ns` into lines at `\n`. Each slice excludes its newline;
    /// a trailing newline produces a final empty slice.
    private static func lineSlices(in ns: NSString) -> [LineSlice] {
        var slices: [LineSlice] = []
        var start = 0
        while true {
            var end = start
            while end < ns.length && ns.character(at: end) != 10 { // '\n'
                end += 1
            }
            slices.append(LineSlice(
                range: NSRange(location: start, length: end - start),
                text: ns.substring(with: NSRange(location: start, length: end - start))
            ))
            if end >= ns.length {
                break
            }
            start = end + 1
        }
        return slices
    }

    private static func coveredLineSlices(slices: [LineSlice], clamped: NSRange) -> [LineSlice] {
        func lineIndex(containing position: Int) -> Int {
            for (index, slice) in slices.enumerated()
            where position >= slice.range.location
                && position <= slice.range.location + slice.range.length {
                return index
            }
            return slices.count - 1
        }

        let first = lineIndex(containing: clamped.location)
        let endPosition = clamped.location + clamped.length
        var last = lineIndex(containing: endPosition)
        // A selection that ends exactly at the start of a line does not
        // cover that line.
        if clamped.length > 0, last > first,
           slices[last].range.location == endPosition {
            last -= 1
        }
        last = max(first, last)
        return Array(slices[first...last])
    }

    /// Parses `<indent>- [ ]`, `<indent>- [x]`, `<indent>- [X]`
    /// (with optional space after `]`), `<indent>- ` and `<indent>-`.
    private static func parseListItem(line: String) -> ListItemInfo? {
        let ns = line as NSString
        let indentLength = leadingIndentLength(of: line)
        let restLength = ns.length - indentLength
        guard restLength > 0 else {
            return nil
        }
        let rest = ns.substring(from: indentLength)
        let restNS = rest as NSString

        if restLength >= 5,
           restNS.character(at: 0) == 45, // '-'
           restNS.character(at: 1) == 32, // ' '
           restNS.character(at: 2) == 91, // '['
           restNS.character(at: 4) == 93 { // ']'
            let inside = restNS.character(at: 3)
            guard inside == 32 || inside == 120 || inside == 88 else { // ' ', 'x', 'X'
                return nil
            }
            let markerLength = restLength > 5 && restNS.character(at: 5) == 32 ? 6 : 5
            return ListItemInfo(
                indentLength: indentLength,
                markerLength: markerLength,
                kind: .todo(checked: inside != 32)
            )
        }

        if rest.hasPrefix("- ") {
            return ListItemInfo(
                indentLength: indentLength,
                markerLength: 2,
                kind: .bullet
            )
        }
        if rest == "-" {
            return ListItemInfo(
                indentLength: indentLength,
                markerLength: 1,
                kind: .bullet
            )
        }
        return nil
    }

    /// Applies `transform` to every covered line and remaps the selection
    /// through the transforms: positions inside the old marker land after
    /// the new marker, positions before the first character of content
    /// stay with the content, and positions after the covered region
    /// shift by the total length delta.
    private static func applyingLineTransform(
        in text: String,
        selectedRange: NSRange,
        transform: (String) -> CoveredLineTransform
    ) -> MarkdownEditResult {
        let ns = text as NSString
        let clamped = clampedRange(selectedRange, toLength: ns.length)
        let slices = lineSlices(in: ns)
        let covered = coveredLineSlices(slices: slices, clamped: clamped)
        let transforms = covered.map { transform($0.text) }

        let replacementStart = covered.first?.range.location ?? clamped.location
        let lastEnd = (covered.last?.range.location ?? replacementStart)
            + (covered.last?.range.length ?? 0)
        let replacementRange = NSRange(
            location: replacementStart,
            length: lastEnd - replacementStart
        )
        let replacementText = transforms.map(\.newText).joined(separator: "\n")

        func mapPosition(_ position: Int) -> Int {
            let clampedPosition = min(max(position, 0), ns.length)
            if clampedPosition < replacementStart {
                return clampedPosition
            }
            if clampedPosition > lastEnd {
                return clampedPosition
                    + (replacementText.utf16.count - replacementRange.length)
            }
            var newLineStart = replacementStart
            for (index, slice) in covered.enumerated() {
                let lineStart = slice.range.location
                let lineEnd = lineStart + slice.range.length
                if clampedPosition >= lineStart && clampedPosition <= lineEnd {
                    let lineTransform = transforms[index]
                    let offset = clampedPosition - lineStart
                    let newOffset: Int
                    if offset < lineTransform.indentLength {
                        newOffset = offset
                    } else if offset < lineTransform.oldPrefixLength {
                        newOffset = lineTransform.newPrefixLength
                    } else if offset == lineTransform.indentLength {
                        newOffset = lineTransform.newPrefixLength
                    } else {
                        newOffset = lineTransform.newPrefixLength
                            + (offset - lineTransform.oldPrefixLength)
                    }
                    return newLineStart + newOffset
                }
                newLineStart += transforms[index].newText.utf16.count + 1 // '\n'
            }
            return min(clampedPosition, replacementStart + replacementText.utf16.count)
        }

        let newStart = mapPosition(clamped.location)
        let newEnd = mapPosition(clamped.location + clamped.length)
        let newSelectedRange = NSRange(
            location: min(newStart, newEnd),
            length: abs(newEnd - newStart)
        )

        return MarkdownEditResult(
            replacementRange: replacementRange,
            replacementText: replacementText,
            newSelectedRange: newSelectedRange
        )
    }
}
