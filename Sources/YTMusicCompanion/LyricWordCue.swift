import Foundation

/// A word boundary in extended grapheme clusters, relative to the line start.
struct LyricWordCue: Codable, Equatable {
    let offset: Double
    let character: Int

    private static let tag = try! NSRegularExpression(pattern: #"<(\d+):(\d{2}(?:\.\d+)?)>"#)

    static func timestamp(in text: NSString, match: NSTextCheckingResult) -> Double? {
        guard let minutes = Double(text.substring(with: match.range(at: 1))),
              let seconds = Double(text.substring(with: match.range(at: 2))) else { return nil }
        let value = minutes * 60 + seconds
        guard value.isFinite, value <= Double(Int32.max) else { return nil }
        return value
    }

    static func parse(_ raw: String, startingAt start: Double) -> (String, [Self]?) {
        let ns = raw as NSString
        let matches = tag.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (raw.trimmingCharacters(in: .whitespaces), nil) }

        var plain = ""
        var cursor = 0
        var boundaries: [(time: Double, position: Int)] = []
        for match in matches {
            plain += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            if let time = timestamp(in: ns, match: match) {
                boundaries.append((time, plain.utf16.count))
            }
            cursor = NSMaxRange(match.range)
        }
        plain += ns.substring(from: cursor)
        let text = plain.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, boundaries.count == matches.count,
              let first = plain.range(of: text)?.lowerBound else { return (text, nil) }

        let leading = first.utf16Offset(in: plain)
        var cues: [Self] = []
        var character = 0
        var units = 0
        var next = text.startIndex
        for boundary in boundaries {
            let position = min(text.utf16.count, max(0, boundary.position - leading))
            while units < position && next < text.endIndex {
                units += text[next].utf16.count
                next = text.index(after: next)
                character += 1
            }
            // A timestamp splitting a grapheme, or a backwards timeline,
            // cannot be used safely. Preserve the text and use line progress.
            let offset = ((boundary.time - start) * 1_000).rounded() / 1_000
            guard units == position, offset >= (cues.last?.offset ?? 0) else { return (text, nil) }
            if cues.isEmpty && character > 0 { cues.append(Self(offset: 0, character: 0)) }
            if cues.last?.character == character { cues.removeLast() }
            cues.append(Self(offset: offset, character: character))
        }
        return (text, cues.isEmpty ? nil : cues)
    }
}

extension LyricLine {
    var enhancedText: String {
        guard let words, !words.isEmpty else { return text }
        var result = ""
        var previous = text.startIndex
        var previousCharacter = 0
        for cue in words {
            guard cue.character >= previousCharacter,
                  let index = text.index(previous, offsetBy: cue.character - previousCharacter, limitedBy: text.endIndex),
                  cue.offset.isFinite, cue.offset >= 0, time + cue.offset <= Double(Int32.max) else { return text }
            let milliseconds = Int(((time + cue.offset) * 1_000).rounded())
            result += text[previous..<index]
            result += String(format: "<%02ld:%02ld.%03ld>", milliseconds / 60_000,
                             milliseconds / 1_000 % 60, milliseconds % 1_000)
            previous = index
            previousCharacter = cue.character
        }
        result += text[previous...]
        return result
    }
}
