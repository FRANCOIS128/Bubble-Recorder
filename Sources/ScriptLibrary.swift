import Foundation
import Combine

/// Only the editor opens the library. Test and rehearsal windows can use
/// an in-memory copy without reading or writing the private script folder.
@MainActor
final class ScriptLibrary: ObservableObject {
    struct Revision: Codable, Identifiable {
        var id = UUID()
        let date: Date
        let title: String
        let text: String
    }

    struct Document: Codable, Identifiable {
        var id = UUID()
        var title: String
        var text: String
        var updated = Date()
        var history: [Revision] = []

        var name: String {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return String(trimmed.prefix(60)) }
            let line = text.prefix(160).split(whereSeparator: \.isNewline).first
            let excerpt = line?.trimmingCharacters(in: .whitespaces) ?? ""
            return excerpt.isEmpty ? L("Untitled script", "未命名讲稿") : String(excerpt.prefix(45))
        }
    }

    private struct Archive: Codable {
        var format = 1
        var generation = UUID()
        let selected: UUID
        let documents: [Document]
    }

    private enum StorageIssue {
        case read, write, conflict

        var message: String {
            switch self {
            case .read:
                return L("Couldn’t open your script library. The original file is unchanged.",
                         "无法打开讲稿库，原文件未更改。")
            case .write:
                return L("Not saved. Check disk space and folder access, then retry.",
                         "保存失败。请检查磁盘空间和文件夹访问权限，然后重试。")
            case .conflict:
                return L("Scripts changed in another window. Copy your edits before reopening.",
                         "其他窗口已修改讲稿。请复制当前内容，再重新打开讲稿库。")
            }
        }
    }

    static var defaultDirectory: URL {
        URL.applicationSupportDirectory
            .appending(path: "Bubble Recorder/Scripts", directoryHint: .isDirectory)
    }

    @Published private(set) var documents: [Document]
    @Published private var index = 0
    @Published private(set) var saving = false
    @Published private var issue: StorageIssue?
    var saveError: String? { issue?.message }
    var current: Document { documents[index] }
    var temporary: Bool { storage == nil }
    var canRetry: Bool { storage?.blocked == false }
    private var coalescing = false
    private let storage: Storage?
    private var debounce: Task<Void, Never>?
    private var saveDeadline: ContinuousClock.Instant?
    private var change = 0

    init(directory: URL?, initialText: String = "") {
        documents = [Document(title: "", text: initialText)]
        storage = directory.map(Storage.init)
        do {
            if let archive = try storage?.read() {
                guard let selected = archive.documents.firstIndex(where: { $0.id == archive.selected }),
                      Set(archive.documents.map(\.id)).count == archive.documents.count
                else { throw CocoaError(.fileReadCorruptFile) }
                documents = archive.documents
                index = selected
            }
        } catch {
            storage?.blocked = true
            issue = .read
        }
    }

    var text: String {
        get { current.text }
        set {
            guard !current.text.utf8.elementsEqual(newValue.utf8) else { return }
            beginEdit()
            documents[index].text = newValue
            schedule()
        }
    }

    var title: String {
        get { current.title }
        set {
            guard current.title != newValue else { return }
            beginEdit()
            documents[index].title = newValue
            schedule()
        }
    }

    func select(_ id: UUID) {
        guard let i = documents.firstIndex(where: { $0.id == id }), i != index else { return }
        coalescing = false
        index = i
        schedule()
    }

    func newScript(title: String = "", text: String = "") {
        let script = Document(title: title, text: text)
        if current.title.isEmpty && current.text.isEmpty && current.history.isEmpty {
            documents[index] = script
        } else {
            documents.insert(script, at: 0)
            index = 0
        }
        coalescing = false
        schedule()
    }

    func removeCurrent() {
        if documents.count == 1 {
            documents = [Document(title: "", text: "")]
        } else {
            let removed = index
            index = 0
            documents.remove(at: removed)
        }
        coalescing = false
        schedule()
    }

    func restore(_ revision: Revision) {
        guard current.history.contains(where: { $0.id == revision.id }) else { return }
        coalescing = false
        beginEdit()
        documents[index].title = revision.title
        documents[index].text = revision.text
        coalescing = false
        schedule()
    }

    func replaceText(_ value: String) {
        coalescing = false
        text = value
        coalescing = false
    }

    private func beginEdit() {
        if !coalescing && !current.text.isEmpty {
            let old = Revision(date: current.updated, title: current.title, text: current.text)
            documents[index].history = [old] + current.history.prefix(19)
        }
        coalescing = true
        documents[index].updated = Date()
    }

    private func schedule() {
        guard let storage, !storage.blocked else { return }
        saving = true
        change += 1
        debounce?.cancel()
        // Pause briefly to coalesce typing. Also save during long continuous edits.
        let now = ContinuousClock.now
        let deadline = saveDeadline ?? now.advanced(by: .seconds(3))
        saveDeadline = deadline
        let due = min(deadline, now.advanced(by: .milliseconds(450)))
        debounce = Task { [weak self] in
            do { try await Task.sleep(until: due, clock: .continuous) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.saveDeadline = nil
            self.coalescing = false
            let snapshot = Archive(selected: self.current.id, documents: self.documents)
            let revision = self.change
            storage.queue.async { [weak self] in
                let error = storage.write(snapshot)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.change == revision else { return }
                    self.issue = error
                    self.saving = false
                }
            }
        }
    }

    /// Drain previous writes and persist the last keystroke before closing or quitting.
    @discardableResult func flush() -> Bool {
        guard let storage, !storage.blocked, saving || issue != nil else { return issue == nil }
        debounce?.cancel()
        saveDeadline = nil
        change += 1
        let snapshot = Archive(selected: current.id, documents: documents)
        issue = storage.queue.sync { storage.write(snapshot) }
        saving = false
        coalescing = false
        return issue == nil
    }

    private final class Storage {
        let queue = DispatchQueue(label: "BubbleRecorder.ScriptLibrary", qos: .utility)
        let directory: URL
        var blocked = false
        private var generation: UUID?
        private var file: URL { directory.appendingPathComponent("Library.json") }
        init(_ directory: URL) { self.directory = directory }

        func read() throws -> Archive? {
            let archive = try decode(file)
            generation = archive?.generation
            return archive
        }

        private func decode(_ url: URL) throws -> Archive? {
            do {
                let archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: url))
                guard archive.format == 1 else { throw CocoaError(.fileReadCorruptFile) }
                return archive
            } catch CocoaError.fileReadNoSuchFile { return nil }
        }

        func write(_ archive: Archive) -> StorageIssue? {
            let files = FileManager.default
            var result: StorageIssue?
            var coordinationError: NSError?
            do {
                try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                          attributes: [.posixPermissions: 0o700])
                let data = try JSONEncoder().encode(archive)
                // Coordinate simultaneous app instances; never overwrite a newer library.
                NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError) { url in
                    do {
                        guard try self.decode(url)?.generation == self.generation else {
                            result = .conflict
                            return
                        }
                        try data.write(to: url, options: .atomic)
                        self.generation = archive.generation
                        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                    } catch { result = .write }
                }
            } catch { return .write }
            return coordinationError == nil ? result : .write
        }
    }
}
