import Foundation
import PDFKit

/// All ranges, including those after an emoji or a combining mark, are in the
/// UTF-16 coordinate space used by NSTextStorage. Never normalize text in place.
struct ScriptText {
    let text: String
    let words: [String]
    let wordRanges: [NSRange]
    let sentences: [NSRange]
    private let sentenceForWord: [Int]
    private let sentenceStarts: [Int]

    private static let token = try! NSRegularExpression(
        pattern: #"[\p{L}\p{N}][\p{L}\p{M}\p{N}]*(?:['’][\p{L}\p{N}][\p{L}\p{M}\p{N}]*)*"#
    )
    private static let ending = try! NSRegularExpression(pattern: #"[.!?。！？…]+[)\]}»”’"']*"#)
    private static let abbreviations: Set<String> = [
        "dr", "mr", "ms", "mrs", "mx", "prof", "hon", "st", "jr", "sr", "rev",
        "vs", "fig", "eq", "ref", "sec", "vol", "no", "pp", "approx", "dept",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec"
    ]

    init(_ raw: String) {
        let source = raw as NSString
        let full = NSRange(location: 0, length: source.length)
        let ranges = Self.token.matches(in: raw, range: full).map(\.range)
        let tokens = ranges.map(source.substring(with:))
        var spans: [NSRange] = [], starts: [Int] = [], indices: [Int] = []
        var i = 0
        source.enumerateSubstrings(in: full, options: [.byLines, .substringNotRequired]) { _, line, _, _ in
            let limit = NSMaxRange(line)
            var start = line.location
            guard i < ranges.count, ranges[i].location < limit else { return }
            starts.append(i)
            while i < ranges.count, ranges[i].location < limit {
                indices.append(spans.count)
                let previous = i
                i += 1
                let last = i == ranges.count || ranges[i].location >= limit
                let end: Int
                if last {
                    end = limit
                } else {
                    let left = NSMaxRange(ranges[previous])
                    let gap = NSRange(location: left, length: ranges[i].location - left)
                    guard let stop = Self.ending.firstMatch(in: raw, range: gap)?.range else { continue }
                    // A single period between digits or initials is not a sentence boundary.
                    if source.substring(with: stop) == "." {
                        let word = tokens[previous]
                        if gap.length == 1 || Self.abbreviations.contains(word.lowercased()) ||
                            (word.count == 1 && word.first?.isLetter == true) ||
                            (word.lowercased() == "al" && previous > 0 && tokens[previous - 1].lowercased() == "et") {
                            continue
                        }
                    }
                    end = NSMaxRange(stop)
                    starts.append(i)
                }
                let candidate = NSRange(location: start, length: end - start)
                let nonSpace = CharacterSet.whitespacesAndNewlines.inverted
                let first = source.rangeOfCharacter(from: nonSpace, options: [], range: candidate)
                let final = source.rangeOfCharacter(from: nonSpace, options: .backwards, range: candidate)
                spans.append(NSRange(location: first.location, length: NSMaxRange(final) - first.location))
                start = end
            }
        }
        text = raw
        words = tokens
        wordRanges = ranges
        sentences = spans
        sentenceStarts = starts
        sentenceForWord = indices
    }

    func sentence(atWord index: Int) -> Int {
        sentenceForWord.isEmpty ? 0 : sentenceForWord[min(max(0, index), sentenceForWord.count - 1)]
    }

    func firstWord(inSentence index: Int) -> Int {
        sentenceStarts.isEmpty ? 0 : sentenceStarts[min(max(0, index), sentenceStarts.count - 1)]
    }

    private struct ImportError: LocalizedError {
        var errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func load(_ url: URL) throws -> String {
        guard url.isFileURL else { throw ImportError("Choose a local script file.") }
        let suffix = url.pathExtension.lowercased()
        let result: String
        switch suffix {
        case "pdf":
            guard let document = PDFDocument(url: url) else {
                throw ImportError("Cannot read this PDF. Check that the file is complete.")
            }
            guard !document.isLocked else { throw ImportError("Unlock the PDF before importing it.") }
            result = (0..<document.pageCount).compactMap { document.page(at: $0)?.string }.joined(separator: "\n\n")
            if result.rangeOfCharacter(from: .alphanumerics) == nil {
                throw ImportError("This PDF has no selectable text. Run OCR on scanned pages, then import again.")
            }
        case "txt", "md", "markdown":
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            let utf16 = data.starts(with: [0xfe, 0xff]) || data.starts(with: [0xff, 0xfe])
            guard var plain = String(data: data, encoding: utf16 ? .utf16 : .utf8), !plain.utf8.contains(0) else {
                throw ImportError("Save the script as UTF-8 or UTF-16 text before importing it.")
            }
            if plain.first == "\u{feff}" { plain.removeFirst() }
            result = suffix == "txt" ? plain : try markdown(plain)
        default:
            throw ImportError("Choose a TXT, Markdown or PDF file.")
        }
        guard result.rangeOfCharacter(from: .alphanumerics) != nil else {
            throw ImportError("This script has no readable words.")
        }
        return result
    }

    private static func markdown(_ source: String) throws -> String {
        // Foundation parses link labels and reference definitions locally. No
        // HTML renderer, attachment loader or URL request is involved.
        let parsed = try AttributedString(markdown: source, options: .init(interpretedSyntax: .full))
        var plain = ""
        var block: Int?
        for run in parsed.runs {
            let next = run.presentationIntent?.components.first?.identity
            if block != next && !plain.isEmpty { plain.append("\n") }
            block = next
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.softBreak) || intent.contains(.lineBreak) {
                plain.append("\n")
            } else if run.imageURL == nil && !intent.contains(.inlineHTML) {
                plain.append(contentsOf: parsed[run.range].characters)
            }
        }
        return plain
            .replacingOccurrences(of: #"(?i)\b(?:https?://|www\.|mailto:)\S+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^\h*\[[ xX]\]\h+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\h+"#, with: " ", options: .regularExpression)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0 != "⸻" }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
