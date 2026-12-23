import AVFoundation

/// All selections refer to the current preview. Retained spans always refer to
/// the original movie, so even many edits need only one encoding pass.
struct EditPlan: Equatable {
    private(set) var segments: [Range<Int>]
    var count: Int { segments.reduce(0) { $0 + $1.count } }
    static func time(_ frame: Int) -> CMTime { CMTime(value:Int64(frame),timescale:30) }

    static func load(_ source: URL) async throws -> EditPlan {
        let asset = AVURLAsset(url:source)
        guard let video = try await asset.loadTracks(withMediaType:.video).first else {
            throw RecorderError(L("Missing video track.", "找不到视频轨道。"))
        }
        let seconds = try await video.load(.timeRange).end.seconds
        guard seconds.isFinite, seconds > 0, seconds < Double(Int.max / 31) else {
            throw RecorderError(L("Invalid recording duration.", "录制时长无效。"))
        }
        return EditPlan(segments:[0..<max(1,Int((seconds * 30 - 0.0001).rounded(.up)))])
    }

    func applying(_ selection: Range<Int>, keep: Bool) -> EditPlan? {
        guard !selection.isEmpty, selection.lowerBound >= 0, selection.upperBound <= count else { return nil }
        let spans = keep ? [selection] : [0..<selection.lowerBound,selection.upperBound..<count]
        var result = [Range<Int>]()
        var cursor = 0
        for segment in segments {
            let end = cursor + segment.count
            for span in spans {
                let start = max(cursor,span.lowerBound), stop = min(end,span.upperBound)
                if start < stop {
                    let delta = segment.lowerBound - cursor
                    result.append((delta+start)..<(delta+stop))
                }
            }
            cursor = end
        }
        guard !result.isEmpty, result != segments else { return nil }
        return EditPlan(segments:result)
    }

    func composition(from source: URL) async throws -> AVComposition {
        let input = AVURLAsset(url:source,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true])
        let limit = try await input.load(.duration)
        let cut = AVMutableComposition()
        var position = CMTime.zero
        for span in segments {
            try Task.checkCancellation()
            let start = Self.time(span.lowerBound)
            let end = min(Self.time(span.upperBound),limit)
            guard end > start else { throw RecorderError(L("The source changed.", "源文件已更改。")) }
            let window = CMTimeRange(start:start,end:end)
            try await cut.insertTimeRange(window,of:input,at:position)
            position = CMTimeAdd(position,window.duration)
        }
        if let original = try await input.loadTracks(withMediaType:.video).first,
           let track = try await cut.loadTracks(withMediaType:.video).first {
            track.preferredTransform = try await original.load(.preferredTransform)
        }
        return cut
    }

    func export(from source: URL, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let cut = try await composition(from:source)
        guard let session = AVAssetExportSession(asset:cut,presetName:AVAssetExportPresetHighestQuality),
              session.supportedFileTypes.contains(.mp4) else {
            throw RecorderError(L("MP4 export is unavailable.", "无法导出 MP4 文件。"))
        }
        let directory = source.deletingLastPathComponent()
        let work = directory.appendingPathComponent(".editing-" + UUID().uuidString + ".mp4")
        defer { if FileManager.default.fileExists(atPath:work.path) { try? FileManager.default.removeItem(at:work) } }
        session.outputURL = work
        session.outputFileType = .mp4
        let observer = Task {
            while !Task.isCancelled {
                await progress(Double(session.progress))
                try? await Task.sleep(nanoseconds:150_000_000)
            }
        }
        defer { observer.cancel() }
        try Task.checkCancellation()
        await withTaskCancellationHandler(operation:{ await session.export() },onCancel:{ session.cancelExport() })
        try Task.checkCancellation()
        guard session.status == .completed else {
            throw session.error ?? RecorderError(L("Export failed.", "导出失败。"))
        }
        let output = AVURLAsset(url:work)
        let length = try await output.load(.duration).seconds
        let audio = try await output.loadTracks(withMediaType:.audio)
        let needsAudio = try await !cut.loadTracks(withMediaType:.audio).isEmpty
        guard try await output.load(.isPlayable), abs(length - Double(count)/30) < 0.08,
              try await !output.loadTracks(withMediaType:.video).isEmpty, !needsAudio || !audio.isEmpty else {
            throw RecorderError(L("The edited video failed playback checks.", "剪辑后的视频未通过播放检查。"))
        }
        try Task.checkCancellation()
        let base = String(source.deletingPathExtension().lastPathComponent.prefix(80)) + " - Edited"
        var target = directory.appendingPathComponent(base + ".mp4")
        var index = 2
        while FileManager.default.fileExists(atPath:target.path) {
            target = directory.appendingPathComponent(base + " \(index).mp4")
            index += 1
        }
        try FileManager.default.moveItem(at:work,to:target)
        return target
    }
}
