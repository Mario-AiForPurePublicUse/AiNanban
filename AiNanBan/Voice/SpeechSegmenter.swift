import Foundation

/// Cuts an answer that is still being written into sentences that can be spoken as soon as they are
/// complete, so the assistant starts talking before it has finished writing.
///
/// It is given all the words so far each time (not just the new ones), because that is what the chat
/// holds. A sentence is complete when its end mark is followed by white space: a "." at the very end
/// of the text so far could be the start of "3.5", so it waits for the next character.
struct SpeechSegmenter: Equatable {
    private(set) var spokenLength = 0
    /// A sentence longer than this is cut at its last comma or space, so a long run-on still starts speaking.
    var longestSentence = 280

    private static let endMarks: Set<Character> = [".", "!", "?", "。", "！", "？", "।", "؟"]

    /// The sentences that became complete since the last call.
    mutating func push(_ visible: String) -> [String] {
        if visible.count < spokenLength { spokenLength = 0 } // a different, shorter text replaced it
        var sentences: [String] = []
        let pending = Array(visible.dropFirst(spokenLength))
        var start = 0
        var index = 0
        while index < pending.count {
            let character = pending[index]
            let nextIsSpace = index + 1 < pending.count && pending[index + 1].isWhitespace
            let endsSentence = (Self.endMarks.contains(character) && nextIsSpace) || character == "\n"
            if endsSentence {
                append(String(pending[start...index]), to: &sentences)
                start = index + 1
            } else if index - start >= longestSentence, let cut = lastBreak(in: pending, from: start, to: index) {
                append(String(pending[start...cut]), to: &sentences)
                start = cut + 1
            }
            index += 1
        }
        spokenLength += start
        return sentences
    }

    /// Whatever is left when the answer is complete.
    mutating func finish(_ visible: String) -> [String] {
        var sentences = push(visible)
        let rest = visible.dropFirst(min(spokenLength, visible.count))
        append(String(rest), to: &sentences)
        spokenLength = visible.count
        return sentences
    }

    private func lastBreak(in characters: [Character], from start: Int, to end: Int) -> Int? {
        (start...end).reversed().first { characters[$0] == "," || characters[$0] == " " }
    }

    private func append(_ raw: String, to sentences: inout [String]) {
        let spoken = Self.speakable(raw)
        if !spoken.isEmpty { sentences.append(spoken) }
    }

    /// Removes formatting marks that would be read out ("asterisk asterisk") and tidies white space.
    static func speakable(_ text: String) -> String {
        var cleaned = text
        for mark in ["**", "__", "`", "#"] { cleaned = cleaned.replacingOccurrences(of: mark, with: "") }
        cleaned = cleaned.replacingOccurrences(of: "*", with: "")
        return cleaned.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
