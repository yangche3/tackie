import SwiftUI
import AppKit

/// The note editor: a plain-text view with Notes-style lists.
///   "- " or "* " at the start of a line becomes a bullet (⌘Z right after turns it back);
///   "1. ", "a) " or "i. " starts a numbered list. Nested levels get their own bullet
///   (• ◦ ▪) and numbering (1. a. i.). Return continues the list; Return on an empty item
///   outdents it, then ends the list. Delete right after a bullet outdents, then removes it.
///   Tab / ⇧Tab indent and outdent list lines (the whole selection if it spans several).
///   ⇧⌘7 / ⇧⌘9 turn the selected lines into a bulleted / numbered list, or back.
///   Wrapped lines line up under the item text, and numbers stay in order as you edit.
struct NoteTextEditor: NSViewRepresentable {
    var text: String
    var font: NSFont
    /// Bumped when the window is shown, to put the cursor back in the note.
    var focusRequest: Int
    var onChange: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        // TextKit 1, built by hand so the text view can be our subclass.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)

        let tv = NoteTextView(frame: .zero, textContainer: container)
        tv.autoresizingMask = [.width]
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.baseFont = font
        tv.string = text
        tv.delegate = context.coordinator

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = tv

        tv.focusSoon(moveToEnd: true)     // keep writing where you left off
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NoteTextView else { return }
        // Follow the sticky's forced light look (or the system's, for glass).
        scroll.appearance = NSAppearance(named: context.environment.colorScheme == .dark ? .darkAqua : .aqua)
        if tv.baseFont != font { tv.baseFont = font }
        if tv.string != text && !tv.hasMarkedText() { tv.string = text }
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            tv.focusSoon(moveToEnd: false)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteTextEditor
        var focusRequest: Int
        init(_ parent: NoteTextEditor) {
            self.parent = parent
            focusRequest = parent.focusRequest
        }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.onChange(tv.string)
        }
    }
}

final class NoteTextView: NSTextView, NSTextStorageDelegate {
    var baseFont = NSFont.systemFont(ofSize: 13) {
        didSet {
            guard baseFont != oldValue else { return }
            font = baseFont
            restyleAll()
        }
    }
    private var isRenumbering = false
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    override init(frame: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        textStorage?.delegate = self
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        drawsBackground = false
        textColor = .labelColor
        textContainerInset = NSSize(width: 0, height: 4)
        usesFindBar = true                        // ⌘F
        isIncrementalSearchingEnabled = true
        isContinuousSpellCheckingEnabled = true
        isAutomaticQuoteSubstitutionEnabled = NSSpellChecker.isAutomaticQuoteSubstitutionEnabled
        isAutomaticDashSubstitutionEnabled = NSSpellChecker.isAutomaticDashSubstitutionEnabled
        isAutomaticTextReplacementEnabled = NSSpellChecker.isAutomaticTextReplacementEnabled
        isAutomaticSpellingCorrectionEnabled = NSSpellChecker.isAutomaticSpellingCorrectionEnabled
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Puts the cursor in the note once the view is in a window that can take it.
    func focusSoon(moveToEnd: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
            if moveToEnd { self.setSelectedRange(NSRange(location: self.text.length, length: 0)) }
            self.scrollRangeToVisible(self.selectedRange())
        }
    }

    // MARK: Typing

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        let typed = (string as? String) ?? (string as? NSAttributedString)?.string
        guard typed == " ", !hasMarkedText() else { return }
        // "- " or "* " at the start of a line → "• " (or ◦ / ▪ when nested). Done a moment
        // later so it's its own undo step: ⌘Z gives back the "- " you typed.
        let marker = selectedRange().location - 2
        guard isDashAtLineStart(marker) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isDashAtLineStart(marker) else { return }
            self.setMarker(self.bulletShape(forLineAt: marker), at: marker)
        }
    }

    /// The bullet a list line at `location` should get, given how deep it sits in its list.
    private func bulletShape(forLineAt location: Int) -> String {
        guard let (block, index) = listBlock(containing: location),
              let item = NoteLists.parse(block[index].text) else { return NoteLists.bullet }
        var lines = block.map(\.text)
        lines[index] = item.indent + NoteLists.bullet + " " + item.text
        return NoteLists.normalized(lines).first(where: { $0.line == index })?.marker ?? NoteLists.bullet
    }

    /// Swaps the one-character marker at `location` ("-" ↔ "•") as its own undo step.
    /// Undo and redo leave the cursor just after the marker, ready to keep typing.
    private func setMarker(_ marker: String, at location: Int) {
        let old = text.substring(with: NSRange(location: location, length: 1))
        let undoing = undoManager?.isUndoing == true || undoManager?.isRedoing == true
        breakUndoCoalescing()
        allowsUndo = false
        isRenumbering = true          // nothing else may change unrecorded while undo is off
        replace(NSRange(location: location, length: 1), with: marker,
                select: undoing ? NSRange(location: location + 2, length: 0) : selectedRange())
        isRenumbering = false
        allowsUndo = true
        undoManager?.registerUndo(withTarget: self) { $0.setMarker(old, at: location) }
        breakUndoCoalescing()
    }

    /// Return: continue the list, or step out of it on an empty item.
    override func insertNewline(_ sender: Any?) {
        let sel = selectedRange()
        let (range, line) = self.line(at: sel.location)
        guard !hasMarkedText(), let item = NoteLists.parse(line),
              sel.location >= range.location + item.prefixLength,
              NSMaxRange(sel) <= NSMaxRange(range)
        else { return super.insertNewline(sender) }

        breakUndoCoalescing()
        if item.isEmpty {
            let stepped = NoteLists.outdented(line) ?? ""
            replace(range, with: stepped, select: NSRange(location: range.location + stepped.utf16.count, length: 0))
        } else {
            replace(sel, with: "\n" + NoteLists.nextPrefix(after: item))
        }
    }

    /// ⇧Return: a plain new line, without a bullet.
    override func insertLineBreak(_ sender: Any?) {
        super.insertNewline(sender)
    }

    override func insertTab(_ sender: Any?) {
        if !hasMarkedText(), shiftListLines(by: 1) { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        if !hasMarkedText(), shiftListLines(by: -1) { return }
        super.insertBacktab(sender)
    }

    /// Delete right after a bullet: outdent it, or (at the left edge) turn it back into plain text.
    override func deleteBackward(_ sender: Any?) {
        let sel = selectedRange()
        if sel.length == 0, !hasMarkedText() {
            let (range, line) = self.line(at: sel.location)
            if let item = NoteLists.parse(line), sel.location == range.location + item.prefixLength {
                let stepped = NoteLists.outdented(line) ?? item.indent + item.text
                let cursor = range.location + stepped.utf16.count - item.text.utf16.count
                breakUndoCoalescing()
                replace(range, with: stepped, select: NSRange(location: cursor, length: 0))
                return
            }
        }
        super.deleteBackward(sender)
    }

    // MARK: List commands

    @objc func toggleBulletedList(_ sender: Any?) {
        rewriteSelectedLines { NoteLists.toggled($0, numbered: false) }
    }

    @objc func toggleNumberedList(_ sender: Any?) {
        rewriteSelectedLines { NoteLists.toggled($0, numbered: true) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !hasMarkedText() else { return super.performKeyEquivalent(with: event) }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.characters(byApplyingModifiers: [])?.lowercased()
        switch (mods, key) {
        case ([.command, .shift], "7"): toggleBulletedList(nil)
        case ([.command, .shift], "9"): toggleNumberedList(nil)
        case ([.command], "f"):          findAction(.showFindInterface)
        case ([.command], "g"):          findAction(.nextMatch)
        case ([.command, .shift], "g"):  findAction(.previousMatch)
        default:                         return super.performKeyEquivalent(with: event)
        }
        return true
    }

    private func findAction(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let bullets = NSMenuItem(title: "Bulleted List", action: #selector(toggleBulletedList(_:)), keyEquivalent: "7")
        let numbers = NSMenuItem(title: "Numbered List", action: #selector(toggleNumberedList(_:)), keyEquivalent: "9")
        for item in [bullets, numbers] {
            item.keyEquivalentModifierMask = [.command, .shift]
            item.target = self
        }
        menu.insertItem(bullets, at: 0)
        menu.insertItem(numbers, at: 1)
        menu.insertItem(.separator(), at: 2)
        return menu
    }

    // MARK: Keeping numbers in order

    override func didChangeText() {
        super.didChangeText()
        renumberAroundCursor()
    }

    /// Fixes the markers (numbers, letters, bullet shapes) of the list the cursor is in,
    /// or of the one starting just below it.
    private func renumberAroundCursor() {
        guard !isRenumbering, !hasMarkedText(),
              undoManager?.isUndoing != true, undoManager?.isRedoing != true else { return }
        var location = selectedRange().location
        if NoteLists.parse(line(at: location).text) == nil {
            location = NSMaxRange(text.lineRange(for: NSRange(location: location, length: 0)))
        }
        guard let (block, _) = listBlock(containing: location) else { return }

        let fixes = NoteLists.normalized(block.map(\.text))
        guard !fixes.isEmpty, let storage = textStorage else { return }
        isRenumbering = true
        defer { isRenumbering = false }
        var sel = selectedRange()
        for fix in fixes.reversed() {               // back to front, so earlier ranges stay valid
            let (range, line) = block[fix.line]
            guard let item = NoteLists.parse(line) else { continue }
            let old = NSRange(location: range.location + item.indent.utf16.count, length: item.marker.utf16.count)
            guard shouldChangeText(in: old, replacementString: fix.marker) else { continue }
            storage.replaceCharacters(in: old, with: fix.marker)
            let delta = fix.marker.utf16.count - old.length
            if sel.location >= NSMaxRange(old) { sel.location += delta }
            else if NSMaxRange(sel) > old.location { sel.length = max(0, sel.length + delta) }
            setSelectedRange(sel)
            didChangeText()
        }
    }

    /// The run of consecutive list lines around `location`, and which of them holds it.
    private func listBlock(containing location: Int) -> (lines: [(range: NSRange, text: String)], index: Int)? {
        let length = text.length
        guard location <= length else { return nil }
        let current = line(at: location)
        guard NoteLists.parse(current.text) != nil else { return nil }
        var block = [current]
        while let first = block.first, first.range.location > 0 {
            let previous = line(at: first.range.location - 1)
            guard NoteLists.parse(previous.text) != nil else { break }
            block.insert(previous, at: 0)
        }
        let index = block.count - 1
        while let last = block.last {
            let next = NSMaxRange(text.lineRange(for: last.range))
            guard next < length else { break }
            let following = line(at: next)
            guard NoteLists.parse(following.text) != nil else { break }
            block.append(following)
        }
        return (block, index)
    }

    // MARK: Look: hanging indents and links

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        restyle(editedRange, in: textStorage)
    }

    private func restyleAll() {
        guard let storage = textStorage else { return }
        storage.beginEditing()
        restyle(NSRange(location: 0, length: storage.length), in: storage)
        storage.endEditing()
        typingAttributes[.font] = baseFont
    }

    /// Restyles the paragraphs touching `range`. Only attributes change, never the text.
    private func restyle(_ range: NSRange, in storage: NSTextStorage) {
        let string = storage.string as NSString
        let paragraphs = string.paragraphRange(for: range)
        let tab = (baseFont.pointSize * 1.5).rounded()
        storage.addAttribute(.font, value: baseFont, range: paragraphs)
        string.enumerateSubstrings(in: paragraphs, options: .byParagraphs) { line, _, enclosing, _ in
            let style = NSMutableParagraphStyle()
            style.tabStops = []
            style.defaultTabInterval = tab
            if let line, let item = NoteLists.parse(line) {
                style.headIndent = self.width(of: item.prefix, tab: tab)   // wrapped lines align with the text
                style.paragraphSpacing = self.baseFont.pointSize * 0.15
            }
            storage.addAttribute(.paragraphStyle, value: style, range: enclosing)
        }
        storage.removeAttribute(.link, range: paragraphs)
        for match in Self.linkDetector?.matches(in: storage.string, range: paragraphs) ?? [] {
            if let url = match.url { storage.addAttribute(.link, value: url, range: match.range) }
        }
    }

    private func width(of prefix: String, tab: CGFloat) -> CGFloat {
        let space = (" " as NSString).size(withAttributes: [.font: baseFont]).width
        var x: CGFloat = 0
        let rest = prefix.drop(while: { c in
            guard c == "\t" || c == " " else { return false }
            x = c == "\t" ? (floor(x / tab) + 1) * tab : x + space
            return true
        })
        return x + (String(rest) as NSString).size(withAttributes: [.font: baseFont]).width
    }

    // MARK: Helpers

    private var text: NSString { string as NSString }

    /// The line containing `location`, without its newline.
    private func line(at location: Int) -> (range: NSRange, text: String) {
        var range = text.lineRange(for: NSRange(location: location, length: 0))
        if range.length > 0, text.character(at: NSMaxRange(range) - 1) == 10 { range.length -= 1 }
        return (range, text.substring(with: range))
    }

    /// True when the two characters at `location` are "- " or "* " with only indentation before them.
    private func isDashAtLineStart(_ location: Int) -> Bool {
        guard location >= 0, location + 2 <= text.length else { return false }
        let (range, _) = line(at: location)
        let before = text.substring(with: NSRange(location: range.location, length: location + 2 - range.location))
        return before.wholeMatch(of: #/[ \t]*[-*] /#) != nil
    }

    /// Indents (+1) or outdents (−1) the list lines in the selection.
    /// False when the selection has no list lines, so Tab can do its usual thing.
    private func shiftListLines(by step: Int) -> Bool {
        let lines = text.substring(with: text.lineRange(for: selectedRange())).components(separatedBy: "\n")
        guard lines.contains(where: { NoteLists.parse($0) != nil }) else { return false }
        rewriteSelectedLines { lines in
            lines.map { (step > 0 ? NoteLists.indented($0) : NoteLists.outdented($0)) ?? $0 }
        }
        return true
    }

    /// Rewrites the lines the selection touches, keeping the cursor on the same text.
    private func rewriteSelectedLines(_ transform: ([String]) -> [String]) {
        let sel = selectedRange()
        let block = text.lineRange(for: sel)
        let blockText = text.substring(with: block)
        let endsWithNewline = (blockText as NSString).hasSuffix("\n")
        var old = blockText.components(separatedBy: "\n")
        if endsWithNewline { old.removeLast() }
        let new = transform(old)
        guard new != old else { return }

        func map(_ p: Int, keepLineStart: Bool = false) -> Int {
            var oldStart = block.location, newStart = block.location
            for (o, n) in zip(old, new) {
                let ol = o.utf16.count, nl = n.utf16.count
                if keepLineStart && p == oldStart { return newStart }   // a selection keeps whole lines
                if p <= oldStart + ol { return newStart + min(max(p - oldStart + nl - ol, 0), nl) }
                oldStart += ol + 1
                newStart += nl + 1
            }
            return newStart
        }
        let start = map(sel.location, keepLineStart: sel.length > 0), end = map(NSMaxRange(sel))
        breakUndoCoalescing()
        replace(block, with: new.joined(separator: "\n") + (endsWithNewline ? "\n" : ""),
                select: NSRange(location: start, length: max(0, end - start)))
    }

    /// Edits like typing would: undoable, and the note hears about it.
    private func replace(_ range: NSRange, with string: String, select: NSRange? = nil) {
        guard shouldChangeText(in: range, replacementString: string) else { return }
        textStorage?.replaceCharacters(in: range, with: string)
        setSelectedRange(select ?? NSRange(location: range.location + string.utf16.count, length: 0))
        didChangeText()
    }
}
