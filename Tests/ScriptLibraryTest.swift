import Foundation

@main
struct ScriptLibraryTest {
    @MainActor static func main() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("ScriptLibraryTests-\(UUID())")
        let folder = root.appendingPathComponent("Library")
        let first = "I’m presenting café\u{301} today. 👋\n\n这是第二段。"
        let library = ScriptLibrary(directory: folder)
        precondition(library.text.isEmpty && library.documents.count == 1)
        precondition(!files.fileExists(atPath: folder.path))
        let firstID = library.current.id
        library.title = "My presentation"
        library.text = "Incomplete"
        library.text = first

        // Idle autosave must persist the final keystroke without an explicit close.
        for _ in 0..<80 {
            if !library.saving { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let auto = ScriptLibrary(directory: folder)
        precondition(!library.saving && library.saveError == nil)
        precondition(auto.text.utf8.elementsEqual(first.utf8) && auto.current.id == firstID)
        precondition(auto.title == "My presentation" && auto.current.history.isEmpty)
        let saved = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)[0]
        for item in [folder, saved] {
            let attributes = try files.attributesOfItem(atPath: item.path)
            precondition((attributes[.posixPermissions] as! NSNumber).intValue & 0o077 == 0)
        }

        // A pending edit, immediate switch, and quit must all be durable.
        let revised = "Version two. With a new ending."
        library.text = revised
        library.newScript(title: "Demo", text: "This is the browser.")
        let secondID = library.current.id
        precondition(firstID != secondID)
        library.text += " And here are the results."
        precondition(library.flush())
        let reopened = ScriptLibrary(directory: folder)
        precondition(reopened.current.id == secondID)
        precondition(reopened.text == "This is the browser. And here are the results.")
        precondition(reopened.documents.count == 2)
        reopened.select(firstID)
        precondition(reopened.text == revised)
        precondition(reopened.current.history.first?.text == first)
        reopened.restore(reopened.current.history[0])
        precondition(reopened.text == first)
        precondition(reopened.current.history.first?.text == revised)
        precondition(reopened.flush())
        let restored = ScriptLibrary(directory: folder)
        precondition(restored.current.id == firstID && restored.text == first)
        restored.select(secondID)
        precondition(restored.text == "This is the browser. And here are the results.")
        restored.removeCurrent()
        precondition(restored.current.id == firstID && restored.documents.count == 1)
        precondition(restored.flush())
        precondition(ScriptLibrary(directory: folder).documents.count == 1)

        // A different window or an unreadable file must not be overwritten.
        auto.text = "Late edit from an older copy"
        precondition(!auto.flush() && auto.saveError != nil)
        precondition(ScriptLibrary(directory: folder).text == first)
        let corrupted = Data("test fixture - invalid archive".utf8)
        try corrupted.write(to: saved, options: .atomic)
        let invalid = ScriptLibrary(directory: folder)
        precondition(invalid.saveError != nil)
        invalid.text = "Keep this in memory"
        precondition(!invalid.flush())
        let untouched = try Data(contentsOf: saved)
        precondition(untouched == corrupted)

        // A bulk replacement right after typing still has a way back. Emptying the
        // library must not resurrect the script that happened to be on the panel.
        let another = root.appendingPathComponent("History")
        let history = ScriptLibrary(directory: another)
        history.text = "An unfinished draft"
        history.replaceText("A different talk")
        precondition(history.current.history.first?.text == "An unfinished draft")
        for i in 1...35 { history.replaceText("Number \(i)") }
        precondition(history.flush())
        let versions = ScriptLibrary(directory: another)
        precondition(versions.current.history.count == 20)
        precondition(versions.current.history.first?.text == "Number 34")
        precondition(versions.current.history.last?.text == "Number 15")
        versions.removeCurrent()
        precondition(versions.flush())
        let empty = ScriptLibrary(directory: another, initialText: "A stale panel")
        precondition(empty.text.isEmpty && empty.current.history.isEmpty && empty.documents.count == 1)

        // Temporary editor instances used by UI verification never hit a user's library.
        let scratch = ScriptLibrary(directory: nil, initialText: "Synthetic script")
        scratch.text = "Preview text"
        precondition(scratch.flush() && scratch.text == "Preview text")
        precondition(!scratch.saving && scratch.saveError == nil)
        print("Script library passed — autosave, private storage, selection, revisions, restoration, conflicts and corruption")
    }
}
