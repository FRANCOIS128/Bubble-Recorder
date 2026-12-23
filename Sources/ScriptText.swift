import Foundation
import PDFKit

struct ScriptPage: Equatable {
    let title: String
    let slideNumber: Int?
    let isDemo: Bool
    let wordRange: Range<Int>
    let textRange: NSRange
}

/// All ranges, including those after an emoji or a combining mark, are in the
/// UTF-16 coordinate space used by NSTextStorage. Never normalize text in place.
struct ScriptText {
    let text: String
    let pages: [ScriptPage]
    let words: [String]
    let wordRanges: [NSRange]
    let sentences: [NSRange]
    private let sentenceForWord: [Int]
    private let sentenceStarts: [Int]

    private static let token = try! NSRegularExpression(
        pattern: #"[\p{L}\p{N}][\p{L}\p{M}\p{N}]*(?:['’][\p{L}\p{N}][\p{L}\p{M}\p{N}]*)*"#
    )
    // A heading must occupy its own line. Inline citations and other brackets
    // remain speech. Keep the original heading in the editor, never in Speech.
    private static let heading = try! NSRegularExpression(
        pattern: #"(?im)^\h*(?:#{1,6}\h+)?\[\h*((?:slide\h+([0-9]{1,7})|(demo))(?:\h*[-–—:：]\h*[^\]\r\n]+)?)\h*\]\h*$"#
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
        let headings = Self.heading.matches(in:raw,range:full)
        var pages = [ScriptPage](), ranges = [NSRange]()
        // The leading section preserves any opening remarks before Slide 1.
        // Empty headings have no addressable word and are skipped.
        for section in 0...headings.count {
            let heading = section == 0 ? nil : headings[section-1]
            let start = heading.map { NSMaxRange($0.range) } ?? 0
            let end = section < headings.count ? headings[section].range.location : source.length
            let body = NSRange(location:start,length:end-start)
            let firstWord = ranges.count
            ranges.append(contentsOf:Self.token.matches(in:raw,range:body).map(\.range))
            guard !headings.isEmpty, ranges.count > firstWord else { continue }
            let nonSpace = CharacterSet.whitespacesAndNewlines.inverted
            let first = source.rangeOfCharacter(from:nonSpace,range:body).location
            let last = NSMaxRange(source.rangeOfCharacter(from:nonSpace,options:.backwards,range:body))
            let title = heading.map { source.substring(with:$0.range(at:1)).trimmingCharacters(in:.whitespaces) } ?? ""
            let number = heading.flatMap { match -> Int? in
                let digits = match.range(at:2)
                return digits.location == NSNotFound ? nil : Int(source.substring(with:digits))
            }
            pages.append(ScriptPage(title:title,slideNumber:number,
                                    isDemo:heading.map { $0.range(at:3).location != NSNotFound } ?? false,
                                    wordRange:firstWord..<ranges.count,
                                    textRange:NSRange(location:first,length:last-first)))
        }
        self.pages = pages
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

    private enum ImportError: LocalizedError {
        case nonlocal, unreadablePDF, lockedPDF, scannedPDF, encoding, unsupported, empty

        var errorDescription: String? {
            switch self {
            case .nonlocal: return L("Choose a local script file.", "请选择本机上的讲稿文件。")
            case .unreadablePDF:
                return L("Cannot read this PDF. Check that the file is complete.", "无法读取这份 PDF，请检查文件是否完整。")
            case .lockedPDF:
                return L("Unlock the PDF before importing it.", "请先解锁 PDF 再导入。")
            case .scannedPDF:
                return L("This PDF has no selectable text. Run OCR on scanned pages, then import again.",
                         "这份 PDF 中没有可选取的文本。请先对扫描件进行 OCR 文字识别，再重新导入。")
            case .encoding:
                return L("Save the script as UTF-8 or UTF-16 text before importing it.",
                         "请将讲稿存为 UTF-8 或 UTF-16 编码的文本再导入。")
            case .unsupported:
                return L("Choose a TXT, Markdown or PDF file.", "请选择 TXT、Markdown 或 PDF 文件。")
            case .empty: return L("This script has no readable words.", "讲稿中没有可识别的文字。")
            }
        }
    }

    static func load(_ url: URL) throws -> String {
        guard url.isFileURL else { throw ImportError.nonlocal }
        let suffix = url.pathExtension.lowercased()
        let result: String
        switch suffix {
        case "pdf":
            guard let document = PDFDocument(url: url) else {
                throw ImportError.unreadablePDF
            }
            guard !document.isLocked else { throw ImportError.lockedPDF }
            result = (0..<document.pageCount).compactMap { document.page(at: $0)?.string }.joined(separator: "\n\n")
            if result.rangeOfCharacter(from: .alphanumerics) == nil {
                throw ImportError.scannedPDF
            }
        case "txt", "md", "markdown":
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            let utf16 = data.starts(with: [0xfe, 0xff]) || data.starts(with: [0xff, 0xfe])
            guard var plain = String(data: data, encoding: utf16 ? .utf16 : .utf8), !plain.utf8.contains(0) else {
                throw ImportError.encoding
            }
            if plain.first == "\u{feff}" { plain.removeFirst() }
            result = suffix == "txt" ? plain : try markdown(plain)
        default:
            throw ImportError.unsupported
        }
        guard result.rangeOfCharacter(from: .alphanumerics) != nil else {
            throw ImportError.empty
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
