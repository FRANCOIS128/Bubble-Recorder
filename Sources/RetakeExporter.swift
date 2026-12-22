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
                throw RecorderError("Missing video track.")
            }
            let audio = try await input.loadTracks(withMediaType:.audio).first
            let length = try await video.load(.timeRange).end.seconds
            let keep = timeline.kept(upTo:min(end, RetakeTimeline.frame(length)))
            guard !keep.isEmpty else { throw RecorderError("No material after the retake.") }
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
                throw RecorderError("MP4 export is unavailable.")
            }
            let work = folder.appendingPathComponent(".retake-" + UUID().uuidString + ".mp4")
            exporter.outputURL = work
            exporter.outputFileType = .mp4
            await exporter.export()
            guard exporter.status == .completed else {
                throw exporter.error ?? RecorderError("Couldn’t join the retakes.")
            }
            let output = AVURLAsset(url:work)
            let duration = try await output.load(.duration)
            let videos = try await output.loadTracks(withMediaType:.video)
            let sounds = try await output.loadTracks(withMediaType:.audio)
            guard try await output.load(.isPlayable), abs(duration.seconds-position.seconds) < 0.05,
                  videos.count == 1, sounds.count == (audio == nil ? 0 : 1),
                  try await videos[0].load(.naturalSize) == video.load(.naturalSize) else {
                throw RecorderError("The edited video did not pass playback checks.")
            }
            try fm.moveItem(at:work,to:final)
            return final
        } catch {
            throw RecorderError(error.localizedDescription + "\nUnedited recording saved at " + original.path)
        }
    }
}
