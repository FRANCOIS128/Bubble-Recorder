import Foundation

@main
struct PolicyChecks {
    static func main() throws {
        // Exclude every instance, independently of localized app or window titles.
        let visible = [WindowOwner(pid:23,bundle:"other"), WindowOwner(pid:5,bundle:"recorder"), WindowOwner(pid:7,bundle:"recorder")]
        let allowed = try RecordingPrivacy.excluded(owners:visible, current:5, bundle:"recorder", panelOwner:5)
        precondition(allowed == [5,7])
        let invalid = try? RecordingPrivacy.excluded(owners:visible, current:5, bundle:"recorder",panelOwner:23)
        precondition(invalid == nil)
        let missing = try? RecordingPrivacy.excluded(owners:visible, current:18, bundle:"recorder",panelOwner:nil)
        precondition(missing == nil)
        let hidden = try RecordingPrivacy.excluded(owners:visible, current:5, bundle:"recorder",panelOwner:nil)
        precondition(hidden.contains(5))
        var clock = PromptProgress()
        clock.seek(0,count:100,now:100)
        clock.advance(now:102.25, wpm:120, count:100)
        precondition(clock.index == 4)
        clock.advance(now:102.5,wpm:120,count:100)
        precondition(clock.index == 5)
        clock.rebase(at:200)
        clock.advance(now:201,wpm:180,count:100)
        precondition(clock.index == 8)
        clock.seek(-1,count:100,now:202)
        precondition(clock.index == 0)
        clock.seek(98,count:100,now:210)
        clock.advance(now:212,wpm:150,count:100)
        precondition(clock.index == 99 && clock.finished)
        clock.seek(0,count:0,now:213)
        precondition(clock.index == 0 && clock.finished)
        print("PASS display privacy, 2 instances, bad owner, missing process, timing, pause, speed, seek, end")
    }
}
