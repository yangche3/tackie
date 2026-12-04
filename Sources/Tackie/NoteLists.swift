import Foundation

/// A list line in a note: "\t◦ milk", "2. eggs", "a) flour", "- from pasted Markdown".
struct NoteListItem: Equatable {
    var indent: String      // leading tabs / spaces
    var marker: String      // "•", "◦", "▪", "-", "*", "12.", "b)", "iv."
    var text: String        // everything after the marker and its space

    var prefix: String { indent + marker + " " }
    var prefixLength: Int { prefix.utf16.count }
    var isNumbered: Bool { marker.last == "." || marker.last == ")" }
    /// Indentation width: a tab counts as four spaces.
    var depth: Int { indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }
    var isEmpty: Bool { text.allSatisfy { $0 == " " || $0 == "\t" } }
}

/// How a numbered level counts: 1, 2, 3 / a, b, c / i, ii, iii.
enum NumberStyle {
    case decimal, letter, roman

    /// Top level 1. 2. 3., then a. b. c., then i. ii. iii., and around again.
    static func forLevel(_ level: Int) -> NumberStyle { [.decimal, .letter, .roman][level % 3] }

    func format(_ n: Int) -> String {
        switch self {
        case .decimal: return String(n)
        case .letter:  return n >= 1 && n <= 26 ? String(UnicodeScalar(UInt8(96 + n))) : String(n)
        case .roman:   return NumberStyle.roman(n) ?? String(n)
        }
    }

    /// Reads a label like "12", "b" or "iv". A lone "i" reads as roman one, not the letter i.
    static func parse(_ label: Substring) -> (style: NumberStyle, value: Int)? {
        if let n = Int(label) { return (.decimal, n) }
        if label == "i" { return (.roman, 1) }
        if label.count == 1, let c = label.unicodeScalars.first, ("a"..."z").contains(c) {
            return (.letter, Int(c.value) - 96)
        }
        if let n = (1...399).first(where: { roman($0) == String(label) }) { return (.roman, n) }
        return nil
    }

    private static func roman(_ n: Int) -> String? {
        guard n >= 1 && n < 400 else { return nil }
        let table: [(Int, String)] = [(100, "c"), (90, "xc"), (50, "l"), (40, "xl"), (10, "x"),
                                      (9, "ix"), (5, "v"), (4, "iv"), (1, "i")]
        var n = n, out = ""
        for (value, symbol) in table { while n >= value { out += symbol; n -= value } }
        return out
    }
}

/// The plain-text rules behind lists in notes. The editor (`NoteTextView`) decides when to
/// apply them; everything here works on line strings, without the newline.
enum NoteLists {
    /// Bullets by nesting level: •, then ◦, then ▪, and around again.
    static let bullets = ["•", "◦", "▪"]
    static var bullet: String { bullets[0] }

    static func parse(_ line: String) -> NoteListItem? {
        let pattern = #/([ \t]*)(•|◦|▪|-|\*|\d{1,3}[.)]|[a-z][.)]|[ivxlc]{2,6}[.)]) /#
        guard let m = line.prefixMatch(of: pattern) else { return nil }
        let marker = String(m.2)
        if marker.count > 2, Int(marker.dropLast()) == nil,
           NumberStyle.parse(marker.dropLast()) == nil { return nil }     // "civil." isn't a numeral
        return NoteListItem(indent: String(m.1), marker: marker, text: String(line[m.range.upperBound...]))
    }

    /// What Return starts the next line with: the same bullet, or the next number / letter.
    static func nextPrefix(after item: NoteListItem) -> String {
        guard item.isNumbered, let delimiter = item.marker.last,
              let (style, n) = NumberStyle.parse(item.marker.dropLast()) else { return item.prefix }
        return "\(item.indent)\(style.format(n + 1))\(delimiter) "
    }

    static func indented(_ line: String) -> String? {
        parse(line) == nil ? nil : "\t" + line
    }

    /// One level less indentation, or nil when the line isn't an indented list item.
    static func outdented(_ line: String) -> String? {
        guard parse(line) != nil else { return nil }
        if line.hasPrefix("\t") { return String(line.dropFirst()) }
        let spaces = line.prefix(4).prefix(while: { $0 == " " }).count
        return spaces > 0 ? String(line.dropFirst(spaces)) : nil
    }

    /// Markers to fix in a block of consecutive list lines, as (line index, correct marker).
    ///   • Bullets take their level's shape (• ◦ ▪). Typed "-" and "*" are left alone.
    ///   • Numbered siblings count up in the style of the first one.
    ///   • A nested numbered list starts at 1 in its level's style (a., then i.).
    ///   • A top-level list keeps the number and style it was started with ("3.", "a)").
    static func normalized(_ lines: [String]) -> [(line: Int, marker: String)] {
        var levels: [(depth: Int, style: NumberStyle?, last: Int)] = []
        var fixes: [(line: Int, marker: String)] = []
        for (i, line) in lines.enumerated() {
            guard let item = parse(line) else { levels.removeAll(); continue }
            while let top = levels.last, top.depth > item.depth { levels.removeLast() }
            if levels.last?.depth != item.depth { levels.append((item.depth, nil, 0)) }
            let level = levels.count - 1
            var want = item.marker

            if item.isNumbered, let delimiter = item.marker.last {
                let style: NumberStyle, n: Int
                if let previous = levels[level].style {               // next sibling
                    (style, n) = (previous, levels[level].last + 1)
                } else if level == 0, let own = NumberStyle.parse(item.marker.dropLast()) {
                    (style, n) = own                                   // keep how the list was started
                } else {
                    (style, n) = (NumberStyle.forLevel(level), 1)      // a fresh nested list
                }
                levels[level].style = style
                levels[level].last = n
                want = style.format(n) + String(delimiter)
            } else {
                levels[level].style = nil
                if bullets.contains(item.marker) { want = bullets[level % bullets.count] }
            }
            if want != item.marker { fixes.append((i, want)) }
        }
        return fixes
    }

    /// Turns lines into a bulleted (or numbered) list, or back into plain lines when they
    /// already all are one. Blank lines are skipped unless it's the only line.
    /// (`normalized` then gives nested lines their own bullet shape or numbering.)
    static func toggled(_ lines: [String], numbered: Bool) -> [String] {
        let targets = lines.indices.filter { lines.count == 1 || !lines[$0].allSatisfy(\.isWhitespace) }
        let items = lines.map(parse)
        let alreadyAll = !targets.isEmpty && targets.allSatisfy { i in
            items[i].map { $0.isNumbered == numbered } ?? false
        }
        let marker = numbered ? "1." : bullet
        var out = lines
        for i in targets {
            if let item = items[i] {
                out[i] = alreadyAll ? item.indent + item.text : "\(item.indent)\(marker) \(item.text)"
            } else {
                let indent = lines[i].prefix(while: { $0 == " " || $0 == "\t" })
                out[i] = "\(indent)\(marker) \(lines[i].dropFirst(indent.count))"
            }
        }
        return out
    }
}
