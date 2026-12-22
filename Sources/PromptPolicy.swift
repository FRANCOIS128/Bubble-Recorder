import Foundation

struct WindowOwner {
    let pid: pid_t
    let bundle: String
}

enum RecordingPrivacy {
    enum Failure: LocalizedError {
        case unverified
        var errorDescription: String? {
            L("Cannot verify teleprompter exclusion. No recording was started. Show the recorder and try again.",
              "无法确认提词器已从画面中排除，录制尚未开始。请打开录制窗口后重试。")
        }
    }

    static func excluded(owners:[WindowOwner], current:pid_t, bundle:String?, panelOwner:pid_t?) throws -> Set<pid_t> {
        let ids = Set(owners.filter { source in
            source.pid == current || (!source.bundle.isEmpty && source.bundle == bundle)
        }.map(\.pid))
        guard ids.contains(current), panelOwner == nil || panelOwner == current else { throw Failure.unverified }
        return ids
    }
}

struct PromptProgress {
    private var position = 0.0
    private var previous = 0.0
    private(set) var index = 0
    private(set) var finished = false
    mutating func rebase(at now:Double) { previous = now }
    mutating func seek(_ value:Int, count:Int, now:Double) {
        index = min(max(0,value),max(0,count-1))
        position = Double(index)
        finished = count == 0
        rebase(at:now)
    }
    mutating func advance(now:Double, wpm:Double, count:Int) {
        position += max(0,now - previous) * wpm / 60
        previous = now
        finished = position >= Double(count)
        index = min(max(0,count-1),Int(position))
    }
}
