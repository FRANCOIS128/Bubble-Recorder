import AVFoundation

/// The capture writer is never interrupted by edits. Only a movie with retakes
/// needs a second pass. Keep the complete take separate from submission files.
enum RetakeExporter {
    static func finish(source: URL, final: URL, timeline: RetakeTimeline, end: Int) async throws -> URL {
        let fm = FileManager.default
        let folder = final.deletingLastPathComponent()
        let backup = folder.appendingPathComponent("Original Takes", isDirectory:true)
        try fm.createDirectory(at:backup,withIntermediateDirectories:true)
        let name = final.deletingPathExtension().lastPathComponent
        var original = backup.appendingPathComponent(name + " - unedited.mp4")
        if fm.fileExists(atPath:original.path) {
            original = backup.appendingPathComponent(name + " - " + UUID().uuidString + ".mp4")
        }
        try fm.moveItem(at:source,to:original)
        do {
            let input = AVURLAsset(url:original,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true])
            guard let video = try await input.loadTracks(withMediaType:.video).first else {
                throw RecorderError(L("Missing video track.", "找不到视频轨道。"))
            }
            let audio = try await input.loadTracks(withMediaType:.audio).first
            let length = try await video.load(.timeRange).end.seconds
            let keep = timeline.kept(upTo:min(end, RetakeTimeline.frame(length)))
            guard !keep.isEmpty else { throw RecorderError(L("No material after the retake.", "重录后没有可保留的片段。")) }
            let cut = AVMutableComposition()
            var position = CMTime.zero
            for range in keep {
                let window = CMTimeRange(start: CMTime(value:Int64(range.lowerBound),timescale:30),
                                         duration: CMTime(value:Int64(range.count),timescale:30))
                try await cut.insertTimeRange(window, of:input, at:position)
                position = CMTimeAdd(position,window.duration)
            }
            // Frame-accurate cuts (including inside a GOP). Passthrough can expose
            // discarded frames to players that ignore MP4 edit lists.
            guard let exporter = AVAssetExportSession(asset:cut,presetName:AVAssetExportPresetHighestQuality),
                  exporter.supportedFileTypes.contains(.mp4) else {
                throw RecorderError(L("MP4 export is unavailable.", "无法导出 MP4 文件。"))
            }
            let work = folder.appendingPathComponent(".retake-" + UUID().uuidString + ".mp4")
            exporter.outputURL = work
            exporter.outputFileType = .mp4
            await exporter.export()
            guard exporter.status == .completed else {
                throw exporter.error ?? RecorderError(L("Couldn’t join the retakes.", "无法合并重录片段。"))
            }
            let output = AVURLAsset(url:work)
            let duration = try await output.load(.duration)
            let videos = try await output.loadTracks(withMediaType:.video)
            let sounds = try await output.loadTracks(withMediaType:.audio)
            guard try await output.load(.isPlayable), abs(duration.seconds-position.seconds) < 0.05,
                  videos.count == 1, sounds.count == (audio == nil ? 0 : 1),
                  try await videos[0].load(.naturalSize) == video.load(.naturalSize) else {
                throw RecorderError(L("The edited video did not pass playback checks.", "剪辑后的视频未通过播放检查。"))
            }
            try fm.moveItem(at:work,to:final)
            return final
        } catch {
            throw RecorderError(error.localizedDescription + L("\nUnedited recording saved at ", "\n未剪辑的原片已保存至 ") + original.path)
        }
    }
}
