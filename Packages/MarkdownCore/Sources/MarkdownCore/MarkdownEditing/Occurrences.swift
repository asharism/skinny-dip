import Foundation

/// Occurrence selection (#117): ⌘D adds the next occurrence, ⇧⌘L selects all,
/// ⌘U undoes the last selection step. Matching is case-sensitive and ignores
/// the find bar's options. A search started from an empty caret matches whole
/// words; one started from a selection matches substrings (Sublime's rule).
/// Matches inside fenced code count too: this is text, not parsed Markdown.
extension MarkdownEditing {
    /// The search a ⌘D/⇧⌘L session starts from: the word under an empty caret
    /// (whole-word matching), or the selected text (substring matching).
    /// `range` is the selection the first press leaves behind.
    public static func occurrenceTerm(
        in state: EditorState
    ) -> (term: String, wholeWord: Bool, range: Range<Int>)? {
        if state.selection.isEmpty {
            guard let word = occurrenceWordRange(around: state.selection.lowerBound, in: state.text) else { return nil }
            return ((state.text as NSString).substring(with: NSRange(location: word.lowerBound, length: word.count)), true, word)
        }
        let term = (state.text as NSString).substring(with: NSRange(location: state.selection.lowerBound, length: state.selection.count))
        guard !term.isEmpty else { return nil }
        return (term, false, state.selection)
    }

    /// Every case-sensitive match of `term` in `text`, in document order.
    /// With `wholeWord`, a match only counts when neither neighbour belongs to
    /// the same occurrence word under Sublime's default word separators.
    public static func occurrences(of term: String, wholeWord: Bool, in text: String) -> [Range<Int>] {
        guard !term.isEmpty else { return [] }
        let ns = text as NSString
        var result: [Range<Int>] = []
        var search = NSRange(location: 0, length: ns.length)
        while search.length > 0 {
            let found = ns.range(of: term, options: [.literal], range: search)
            guard found.location != NSNotFound else { break }
            let range = found.location..<NSMaxRange(found)
            if !wholeWord || isWholeWord(range, in: ns) {
                result.append(range)
            }
            // Advance one unit, so substring mode also finds overlapping
            // matches ("aa" in "aaa"), as VS Code's occurrence search does.
            let next = found.location + 1
            search = NSRange(location: next, length: ns.length - next)
        }
        return result
    }

    /// The next match after `primary`, wrapping at the end, skipping ranges
    /// already selected. `nil` when every match is already selected.
    public static func nextOccurrence(
        of term: String,
        wholeWord: Bool,
        after primary: Range<Int>,
        existing: [Range<Int>],
        in text: String
    ) -> Range<Int>? {
        let matches = occurrences(of: term, wholeWord: wholeWord, in: text)
        let after = matches.filter { $0.lowerBound >= primary.upperBound }
        let wrapped = matches.filter { $0.lowerBound < primary.upperBound }
        for match in after + wrapped where !existing.contains(match) {
            return match
        }
        return nil
    }

    private static func isWholeWord(_ range: Range<Int>, in ns: NSString) -> Bool {
        if range.lowerBound > 0, isOccurrenceWordCharacter(at: range.lowerBound - 1, in: ns) { return false }
        if range.upperBound < ns.length, isOccurrenceWordCharacter(at: range.upperBound, in: ns) { return false }
        return true
    }

    /// Sublime Text 4 Build 4215's default `word_separators` from
    /// `Default.sublime-package/Preferences.sublime-settings`. `_` appears only
    /// in `sub_word_separators`, so Quick Add Next keeps it inside the word.
    private static let occurrenceWordSeparators: Set<Character> = Set("./\\()\"'-:,.;<>~!@#$%^&*|+=[]{}`~?")

    /// Occurrence words use Sublime's literal separators, independently of the
    /// linguistic `wordRange` used by Markdown emphasis commands.
    private static func occurrenceWordRange(around caret: Int, in text: String) -> Range<Int>? {
        let line = lineRange(containing: caret, in: text)
        var characters: [(offset: Int, isWord: Bool)] = []
        var offset = line.start
        for character in line.text(in: text) {
            characters.append((offset, isOccurrenceWordCharacter(character)))
            offset += character.utf16.count
        }
        characters.append((offset, false))
        guard let index = characters.firstIndex(where: { $0.offset >= caret }) else { return nil }
        var lower = index
        while lower > 0, characters[lower - 1].isWord { lower -= 1 }
        var upper = index
        while upper < characters.count - 1, characters[upper].isWord { upper += 1 }
        guard lower < upper else { return nil }
        return characters[lower].offset..<characters[upper].offset
    }

    /// Compare whole grapheme clusters so a combining mark or a surrogate half
    /// never forms a boundary. Sublime documents separators, not a complete
    /// locale-sensitive word specification; non-separator non-whitespace
    /// graphemes therefore remain in the occurrence word.
    private static func isOccurrenceWordCharacter(at index: Int, in ns: NSString) -> Bool {
        let composed = ns.rangeOfComposedCharacterSequence(at: index)
        let character = ns.substring(with: composed).first
        return character.map(isOccurrenceWordCharacter) ?? false
    }

    private static func isOccurrenceWordCharacter(_ character: Character) -> Bool {
        !character.isWhitespace && !occurrenceWordSeparators.contains(character)
    }
}