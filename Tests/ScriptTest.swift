// xcrun swiftc -target arm64-apple-macosx14.0 Sources/ScriptText.swift Tests/ScriptTest.swift -o /tmp/BubbleScriptTest
import CoreText
import Foundation

@main
struct ScriptTest {
    static func main() throws {
        let raw = "  🎤 Dr. Lee’s AI2 test scored 3.14, e.g. in Jan. 2026. We're ready!\r\n\r\nOne short line\nAnother? “Yes!”\n"
        let script = ScriptText(raw)
        let ns = raw as NSString
        precondition(script.text == raw)
        precondition(script.words == ["Dr", "Lee’s", "AI2", "test", "scored", "3", "14", "e", "g", "in",
                                      "Jan", "2026", "We're", "ready", "One", "short", "line", "Another", "Yes"],
                     "Unexpected tokens: \(script.words)")
        precondition(script.wordRanges.map(ns.substring(with:)) == script.words)
        precondition(script.wordRanges[1] == ns.range(of: "Lee’s"))
        let sentences = script.sentences.map(ns.substring(with:))
        precondition(sentences == ["🎤 Dr. Lee’s AI2 test scored 3.14, e.g. in Jan. 2026.", "We're ready!",
                                   "One short line", "Another?", "“Yes!”"], "Unexpected boundaries: \(sentences)")
        for index in script.words.indices {
            let sentence = script.sentence(atWord: index)
            precondition(NSLocationInRange(script.wordRanges[index].location, script.sentences[sentence]))
        }
        precondition(script.sentences.indices.map { script.firstWord(inSentence: $0) } == [0, 12, 14, 17, 18])
        precondition(script.sentence(atWord: -2) == 0 && script.sentence(atWord: 1000) == 4)
        precondition(script.firstWord(inSentence: -1) == 0 && script.firstWord(inSentence: 30) == 18)
        let initials = ScriptText("Prof. A. Smith works in the U.S. market. Next, see Fig. 2.\n\n—\nThe end.")
        precondition(initials.sentences.count == 3, "Incorrect title / initials split")
        let long = ScriptText(String(repeating: "🎙 Please review Dr. Kelly's slides. Move to step 2!\n", count: 1000))
        precondition(long.sentences.count == 2000 && long.words.count == 9000)
        let unicode = ScriptText("🚀 Cafe\u{301} 3D co-op.\u{2028}Researcher’s notes。结论！")
        precondition(unicode.words == ["Cafe\u{301}", "3D", "co", "op", "Researcher’s", "notes", "结论"])
        precondition(unicode.sentences.count == 3)
        let empty = ScriptText("\n…?! — \r\n")
        precondition(empty.words.isEmpty && empty.sentences.isEmpty)
        precondition(empty.firstWord(inSentence: 100) == 0 && empty.sentence(atWord: 20) == 0)
        print("PASS UTF-16 ranges, sentence boundaries, word navigation")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BubbleScript-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let txt = folder.appendingPathComponent("Script.TXT")
        try ("\u{feff}" + raw).write(to: txt, atomically: true, encoding: .utf8)
        let plain = try ScriptText.load(txt)
        precondition(plain == raw)
        try raw.write(to: txt, atomically: true, encoding: .utf16)
        let utf16 = try ScriptText.load(txt)
        precondition(utf16 == raw)
        let md = folder.appendingPathComponent("Demo.md")
        try """
        # Project **overview**
        - Read [our *paper*](https://example.invalid/alpha(beta)) first.
        - [x] Explain `AI2` with [the slides][slides].
        > 3.14% of _all_ users.
        ---
        1. Next step
        2. More at <https://example.invalid> and https://example.invalid/notes

        [slides]: https://example.invalid/report
        """.write(to: md, atomically: true, encoding: .utf8)
        let markdown = try ScriptText.load(md)
        let lines = markdown.components(separatedBy: .newlines).filter { !$0.isEmpty }
        precondition(lines == ["Project overview", "Read our paper first.", "Explain AI2 with the slides.",
                               "3.14% of all users.", "Next step", "More at and"], "Unexpected Markdown: \(markdown)")
        print("PASS TXT UTF-8 BOM / UTF-16 and local Markdown")

        let pdf = folder.appendingPathComponent("Handout.pdf")
        try makePDF(pdf, pages: ["First topic.", "Next page."])
        let imported = try ScriptText.load(pdf)
        precondition(ScriptText(imported).words == ["First", "topic", "Next", "page"], "Unexpected PDF: \(imported)")
        let scan = folder.appendingPathComponent("ImageOnly.pdf")
        try makePDF(scan, pages: [""])
        do {
            _ = try ScriptText.load(scan)
            preconditionFailure("Expected image-only PDF error")
        } catch {
            precondition(error.localizedDescription.lowercased().contains("ocr"), error.localizedDescription)
        }
        do {
            _ = try ScriptText.load(URL(string: "https://example.invalid/script.txt")!)
            preconditionFailure("Expected rejection of non-local URL")
        } catch {
            precondition(error.localizedDescription.lowercased().contains(L("local", "本机")))
        }
        print("PASS PDFKit two-page import, image-only PDF rejection and local-only guard")
    }

    private static func makePDF(_ url: URL, pages: [String]) throws {
        var bounds = CGRect(x: 0, y: 0, width: 440, height: 144)
        guard let context = CGContext(url as CFURL, mediaBox: &bounds, nil) else { throw CocoaError(.fileWriteUnknown) }
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        for page in pages {
            context.beginPDFPage(nil)
            context.fill(CGRect(x: 10, y: 40, width: 8, height: 8))
            context.textPosition = CGPoint(x: 30, y: 40)
            let text = NSAttributedString(string: page, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            context.endPDFPage()
        }
        context.closePDF()
    }
}
