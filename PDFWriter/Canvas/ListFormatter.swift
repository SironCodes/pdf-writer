import Foundation

enum ListStyle {
    case bullet
    case numbered
}

/// The rules for bulleted and numbered lists in text boxes.
///
/// A list item is simply a line that starts with "• " or with a number, a full stop and a
/// space ("3. "). Keeping lists as ordinary characters means they survive in the saved PDF as
/// plain text that any PDF app can show, search and edit.
enum ListFormatter {
    static let bullet = "• "

    /// The list marker at the start of a line.
    struct Prefix: Equatable {
        let style: ListStyle
        /// The marker exactly as written, including its trailing space.
        let text: String
        /// The item's number; zero for a bullet.
        let number: Int
    }

    static func prefix(of line: String) -> Prefix? {
        if line.hasPrefix(bullet) {
            return Prefix(style: .bullet, text: bullet, number: 0)
        }
        // One to three digits: "12. " starts a list item, but "2024. " is most likely a year.
        var digits = ""
        for character in line {
            guard character.isASCII, character.isNumber, digits.count < 4 else { break }
            digits.append(character)
        }
        guard (1...3).contains(digits.count),
              line.dropFirst(digits.count).hasPrefix(". "),
              let number = Int(digits)
        else { return nil }
        return Prefix(style: .numbered, text: digits + ". ", number: number)
    }

    /// The line without its list marker.
    static func strip(_ line: String) -> String {
        guard let found = prefix(of: line) else { return line }
        return String(line.dropFirst(found.text.count))
    }

    /// The marker for the item that follows one with the given marker.
    static func nextPrefix(after prefix: Prefix) -> String {
        prefix.style == .bullet ? bullet : "\(prefix.number + 1). "
    }

    /// Turns a list style on or off for some lines. If every line already has the style it is
    /// removed; otherwise every line gets it (replacing the other style if present).
    /// `previousLine` is the line just above, so numbering can carry on from it.
    static func toggle(_ style: ListStyle, lines: [String], previousLine: String?) -> [String] {
        if lines.allSatisfy({ prefix(of: $0)?.style == style }) {
            return lines.map(strip)
        }
        switch style {
        case .bullet:
            return lines.map { bullet + strip($0) }
        case .numbered:
            var number = 1
            if let previous = previousLine.flatMap(prefix(of:)), previous.style == .numbered {
                number = previous.number + 1
            }
            return lines.map { line in
                defer { number += 1 }
                return "\(number). " + strip(line)
            }
        }
    }

    /// The changes needed to make every run of numbered lines count upwards one at a time.
    /// The first number of a run is left as the user wrote it (they may be answering
    /// "question 3"); only the ones after it are corrected. Ranges are in UTF-16 units, the
    /// units AppKit text uses, and refer to the text as given.
    static func renumberEdits(in text: String) -> [(range: NSRange, replacement: String)] {
        var edits: [(range: NSRange, replacement: String)] = []
        var expected: Int?
        var location = 0
        for line in text.components(separatedBy: "\n") {
            if let found = prefix(of: line), found.style == .numbered {
                if let number = expected {
                    if found.number != number {
                        edits.append((NSRange(location: location, length: (found.text as NSString).length),
                                      "\(number). "))
                    }
                    expected = number + 1
                } else {
                    expected = found.number + 1
                }
            } else {
                expected = nil
            }
            location += (line as NSString).length + 1
        }
        return edits
    }

    /// `text` with `renumberEdits` applied.
    static func renumbered(_ text: String) -> String {
        let result = NSMutableString(string: text)
        for edit in renumberEdits(in: text).reversed() {
            result.replaceCharacters(in: edit.range, with: edit.replacement)
        }
        return result as String
    }
}
