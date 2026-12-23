import AppKit
import AVFoundation
import CoreImage
import CoreText
import Speech

struct CaptionCue: Identifiable, Equatable {
    let id = UUID()
    let start: Double
    let end: Double
    var text: String
    var clean: String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}

enum Captions {
    typealias Progress = @MainActor (Double) -> Void
    static var permissionError: RecorderError {
        RecorderError(L("Allow Speech Recognition in System Settings → Privacy & Security.",
                        "请在“系统设置 → 隐私与安全性”中允许语音识别。"))
    }
    static var missingAudio: RecorderError {
        RecorderError(L("This recording has no audio track.", "这段录制没有音轨。"))
    }
    private static var invalid: RecorderError {
        RecorderError(L("Couldn’t read this local recording.", "无法读取这段本地录制。"))
    }
    private static var empty: RecorderError {
        RecorderError(L("No captions to export. Enter text in a caption first.", "请先填写字幕文字再导出。"))
    }
    static func timecode(_ seconds: Double) -> String {
        let ticks = max(0, Int((seconds * 1000).rounded()))
        return String(format:"%02d:%02d:%02d,%03d",ticks/3600000, ticks/60000%60, ticks/1000%60, ticks%1000)
    }

    // Recognition returns individual timed tokens. Group on pauses, punctuation,
    // speaking time and line length. Give short phrases a short reading tail.
    static func group(_ words: [CaptionCue], duration: Double) -> [CaptionCue] {
        var cues: [CaptionCue] = []
        var phrase = ""
        var start = 0.0, end = 0.0
        func finish(before next: Double) {
            let stop = min(next, duration, max(start + 0.7, end + 0.18))
            if !phrase.isEmpty && stop - start >= 0.01 {
                cues.append(CaptionCue(start:start, end:stop, text:phrase))
            }
            phrase = ""
        }
        for word in words where word.start.isFinite && word.end.isFinite && word.start >= 0 && word.start < duration {
            let text = word.clean
            guard !text.isEmpty else { continue }
            if word.start - end >= 0.7 || word.end - start > 4.8 || phrase.count + text.count > 68 ||
                phrase.last.map({ ".?!".contains($0) }) == true {
                finish(before:word.start)
            }
            if phrase.isEmpty { start = word.start }
            else if !".,?!:;’'".contains(text.first!) { phrase += " " }
            phrase += text
            end = max(word.start, word.end)
        }
        finish(before:duration)
        return cues
    }

    private static func fresh(_ source: URL, suffix: String, fileExtension: String) -> URL {
        let base = source.deletingPathExtension().lastPathComponent + suffix
        for i in 1...1000 {
            let name = i == 1 ? base : base + " (\(i))"
            let url = source.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension(fileExtension)
            if !FileManager.default.fileExists(atPath:url.path) { return url }
        }
        return source.deletingLastPathComponent().appendingPathComponent(UUID().uuidString).appendingPathExtension(fileExtension)
    }

    static func saveSRT(source: URL, cues: [CaptionCue]) throws -> URL {
        guard source.isFileURL else { throw invalid }
        let lines = cues.filter { !$0.clean.isEmpty }.enumerated().map { i, cue in
            "\(i+1)\r\n\(timecode(cue.start)) --> \(timecode(cue.end))\r\n\(cue.clean)\r\n\r\n"
        }
        guard !lines.isEmpty else { throw empty }
        let path = fresh(source, suffix:"", fileExtension:"srt")
        try Data(lines.joined().utf8).write(to:path, options:.withoutOverwriting)
        return path
    }

    // Decode only one window at a time. Respect the timestamps of the edited
    // movie, including gaps and the AAC priming samples at a cut.
    static func samples(source: URL, from: Double, until: Double) async throws -> [Float] {
        guard source.isFileURL, from >= 0, until > from, until - from <= 60 else { throw invalid }
        let asset = AVURLAsset(url:source)
        guard let track = try await asset.loadTracks(withMediaType:.audio).first else { throw missingAudio }
        let reader = try AVAssetReader(asset:asset)
        let rate = 16000
        reader.timeRange = CMTimeRange(start:CMTime(seconds:from,preferredTimescale:16000),
                                       end:CMTime(seconds:until,preferredTimescale:16000))
        let out = AVAssetReaderTrackOutput(track:track,outputSettings:[
            AVFormatIDKey:kAudioFormatLinearPCM, AVSampleRateKey:rate, AVNumberOfChannelsKey:1,
            AVLinearPCMBitDepthKey:32, AVLinearPCMIsFloatKey:true, AVLinearPCMIsNonInterleaved:false
        ])
        guard reader.canAdd(out) else { throw invalid }
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? invalid }
        var samples = [Float](repeating:0,count:max(1,Int(((until - from) * Double(rate)).rounded())))
        while let buffer = out.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = buffer.dataBuffer, buffer.presentationTimeStamp.isNumeric else { throw invalid }
            let index = Int(((buffer.presentationTimeStamp.seconds - from) * Double(rate)).rounded())
            let skip = max(0,-index), dst = max(0,index)
            let n = min(buffer.numSamples - skip, samples.count - dst)
            if n <= 0 { continue }
            let copied = samples.withUnsafeMutableBufferPointer { target in
                CMBlockBufferCopyDataBytes(block,atOffset:skip*4,dataLength:n*4,destination:target.baseAddress! + dst)
            }
            guard copied == noErr else { throw invalid }
        }
        guard reader.status == .completed else { throw reader.error ?? invalid }
        return samples
    }

    // Include one second of context on each side of a boundary. Assign each
    // word to exactly one core window by its midpoint, in movie time.
    static func transcribe(source: URL, progress: @escaping Progress) async throws -> [CaptionCue] {
        guard source.isFileURL else { throw invalid }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw permissionError }
        let duration = try await AVURLAsset(url:source).load(.duration).seconds
        return try await windowedRecognition(duration:duration,progress:progress) { first, last in
            let data = try await samples(source:source,from:first,until:last)
            if !data.contains(where:{ abs($0) > 0.0001 }) { return [] }
            return try await LocalDictation().recognize(data)
        }
    }

    static func windowedRecognition(duration:Double, progress:Progress,
                                    recognize: (Double, Double) async throws -> [CaptionCue]) async throws -> [CaptionCue] {
        guard duration.isFinite && duration > 0 else { throw invalid }
        var words = [CaptionCue]()
        var cursor = 0.0
        while cursor < duration {
            try Task.checkCancellation()
            let end = min(cursor+42, duration)
            let first = max(0, cursor-1)
            let segment = try await recognize(first,min(duration,end+1))
            for part in segment {
                let midpoint = first + (part.start+part.end)/2
                guard midpoint >= cursor && midpoint < end else { continue }
                let start = first + part.start
                if let last = words.last, start < last.start ||
                    (start < last.end && part.text.lowercased() == last.text.lowercased()) { continue }
                words.append(CaptionCue(start:start, end:first+part.end, text:part.text))
            }
            cursor = end
            await progress(end/duration)
        }
        try Task.checkCancellation()
        let cues = group(words,duration:duration)
        guard !cues.isEmpty else {
            throw RecorderError(L("No English speech detected. Check the recording’s audio.",
                                  "未检测到英文语音，请检查录制的声音。"))
        }
        return cues
    }

    private static let previewContext = CIContext(options:[.cacheIntermediates:false])

    static func preview(source: URL, cue: CaptionCue?) async throws -> CGImage {
        guard source.isFileURL else { throw invalid }
        let generator = AVAssetImageGenerator(asset:AVURLAsset(url:source))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width:1080,height:1080)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value:1,timescale:15)
        let time = cue?.start ?? 0
        let (frame,_) = try await generator.image(at:CMTime(seconds:time,preferredTimescale:6000))
        try Task.checkCancellation()
        guard let cue, !cue.clean.isEmpty else { return frame }
        let image = try SubtitleRenderer(cues:[cue]).render(CIImage(cgImage:frame),at:time)
        guard let preview = previewContext.createCGImage(image,from:image.extent) else { throw invalid }
        return preview
    }

    static func burn(source: URL, cues: [CaptionCue], progress: @escaping Progress) async throws -> URL {
        guard source.isFileURL else { throw invalid }
        let active = cues.filter { !$0.clean.isEmpty }
        guard !active.isEmpty else { throw empty }
        let asset = AVURLAsset(url:source,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true])
        guard let track = try await asset.loadTracks(withMediaType:.video).first else { throw invalid }
        let duration = try await asset.load(.duration)
        let size = try await track.load(.naturalSize)
        let audioCount = try await asset.loadTracks(withMediaType:.audio).count
        let renderer = SubtitleRenderer(cues:active)
        let composition = AVVideoComposition(asset:asset,applyingCIFiltersWithHandler: { request in
            autoreleasepool {
                do {
                    let image = try renderer.render(request.sourceImage,at:request.compositionTime.seconds)
                    request.finish(with:image,context:nil)
                } catch { request.finish(with:error) }
            }
        })
        guard let exporter = AVAssetExportSession(asset:asset,presetName:AVAssetExportPresetHighestQuality),
              exporter.supportedFileTypes.contains(.mp4) else { throw invalid }
        let target = fresh(source,suffix:" - Captions",fileExtension:"mp4")
        let work = target.deletingLastPathComponent().appendingPathComponent(".captions-\(UUID().uuidString).mp4")
        // Clean up only the incomplete file created by this job.
        defer { if FileManager.default.fileExists(atPath:work.path) { try? FileManager.default.removeItem(at:work) } }
        exporter.outputURL = work
        exporter.outputFileType = .mp4
        exporter.videoComposition = composition
        try Task.checkCancellation()
        let monitor = Task {
            while !Task.isCancelled {
                await progress(Double(exporter.progress))
                do { try await Task.sleep(nanoseconds:200_000_000) } catch { return }
            }
        }
        defer { monitor.cancel() }
        await withTaskCancellationHandler {
            await exporter.export()
        } onCancel: { exporter.cancelExport() }
        try Task.checkCancellation()
        guard exporter.status == .completed else { throw exporter.error ?? invalid }
        let output = AVURLAsset(url:work)
        guard try await output.load(.isPlayable),
              let video = try await output.loadTracks(withMediaType:.video).first,
              try await video.load(.naturalSize) == size,
              try await output.loadTracks(withMediaType:.audio).count == audioCount,
              abs(try await output.load(.duration).seconds - duration.seconds) <= 0.05 else {
            throw RecorderError(L("The captioned movie did not pass playback checks.", "字幕视频未通过播放检查。"))
        }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at:work,to:target)
        return target
    }
}

// AVFoundation can request frames out of order. Binary search for the current
// phrase, rasterize once, and retain only the last small transparent strip.
private final class SubtitleRenderer: @unchecked Sendable {
    private let cues: [CaptionCue]
    private let lock = NSLock()
    private var cached: (Int, CGSize, CIImage)?
    init(cues: [CaptionCue]) { self.cues = cues }

    func render(_ image: CIImage, at time: Double) throws -> CIImage {
        var lo=0, hi=cues.count
        while lo < hi {
            let mid = (lo+hi)/2
            if cues[mid].start <= time { lo = mid+1 } else { hi = mid }
        }
        guard lo > 0 && time < cues[lo-1].end else { return image }
        let index = lo-1, size = image.extent.size
        let subtitle = try lock.withLock { () throws -> CIImage in
            if let cached, cached.0 == index, cached.1 == size { return cached.2 }
            let strip = try Self.title(cues[index].clean,size:size)
            cached = (index,size,strip)
            return strip
        }
        let dx = floor(image.extent.midX - subtitle.extent.width/2)
        let dy = floor(image.extent.minY + size.height*0.062)
        return subtitle.transformed(by:CGAffineTransform(translationX:dx,y:dy)).composited(over:image)
    }

    private static func title(_ text: String, size: CGSize) throws -> CIImage {
        let maxWidth = size.width*0.80
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        var pointSize = min(size.height*0.046,size.width*0.04)
        while pointSize >= 4 {
            let caption = NSAttributedString(string:text, attributes:[
                .font:NSFont.systemFont(ofSize:pointSize,weight:.semibold),
                .foregroundColor:NSColor.white, .paragraphStyle:paragraph])
            let typesetter = CTFramesetterCreateWithAttributedString(caption)
            let fit = CTFramesetterSuggestFrameSizeWithConstraints(typesetter, CFRange(),nil,
                CGSize(width:maxWidth,height:CGFloat.greatestFiniteMagnitude),nil)
            let padding = ceil(pointSize*0.43)
            let width = min(maxWidth,ceil(fit.width)+3) + 2*padding
            let height = ceil(fit.height)+2*padding
            if height > size.height*0.25 { pointSize *= 0.86; continue }
            guard let ctx = CGContext(data:nil,width:Int(ceil(width)),height:Int(height),
                bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),
                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { break }
            let bounds = CGRect(x:0,y:0,width:width,height:height)
            ctx.setFillColor(CGColor(gray:0.035,alpha:0.82))
            ctx.addPath(CGPath(roundedRect:bounds,cornerWidth:padding,cornerHeight:padding,transform:nil))
            ctx.fillPath()
            let path = CGPath(rect:bounds.insetBy(dx:padding,dy:padding-1),transform:nil)
            let frame = CTFramesetterCreateFrame(typesetter, CFRange(), path, nil)
            if CTFrameGetVisibleStringRange(frame).length != caption.length { pointSize *= 0.86; continue }
            CTFrameDraw(frame,ctx)
            if let image = ctx.makeImage() { return CIImage(cgImage:image) }
            break
        }
        throw RecorderError(L("Shorten the longest caption and try again.", "请缩短过长的字幕后再试。"))
    }
}

// Confine Speech task setup, teardown, cancellation and continuation ownership
// to the main actor. File decoding and compositing run off the UI thread.
@MainActor private final class LocalDictation {
    private var continuation: CheckedContinuation<[CaptionCue], Error>?
    private var recognition: SFSpeechRecognitionTask?
    private var timeout: Task<Void, Never>?

    func recognize(_ samples: [Float]) async throws -> [CaptionCue] {
        try Task.checkCancellation()
        guard let recognizer = SFSpeechRecognizer(locale:Locale(identifier:"en-US")),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            throw RecorderError(L("On-device English (US) speech recognition is unavailable. Check the English dictation language in System Settings.",
                                  "本机暂不支持美式英语识别，请在系统设置中检查英文听写语言。"))
        }
        recognizer.queue = .main
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.taskHint = .dictation
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        guard let format = AVAudioFormat(standardFormatWithSampleRate:16000, channels:1),
              let buffer = AVAudioPCMBuffer(pcmFormat:format, frameCapacity:AVAudioFrameCount(samples.count)),
              let destination = buffer.floatChannelData?[0] else { throw Captions.missingAudio }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { destination.update(from:$0.baseAddress!,count:$0.count) }
        defer {
            withExtendedLifetime(recognizer) {}
            timeout?.cancel()
            recognition = nil
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                recognition = recognizer.recognitionTask(with:request) { [weak self] result,error in
                    guard result?.isFinal == true || error != nil else { return }
                    let words = result?.bestTranscription.segments.map {
                        CaptionCue(start:$0.timestamp,end:$0.timestamp+$0.duration,text:$0.substring)
                    }
                    Task { @MainActor [weak self] in
                        if let error, (error as NSError).code != 1110 { self?.finish(.failure(error)) }
                        else { self?.finish(.success(words ?? [])) }
                    }
                }
                timeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds:90_000_000_000) } catch { return }
                    self?.finish(.failure(RecorderError(L("Speech recognition timed out. Try again.",
                                                          "语音识别超时，请重试。"))))
                }
                request.append(buffer)
                request.endAudio()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
        }
    }
    private func finish(_ result: Result<[CaptionCue], Error>) {
        guard let continuation else { return }
        self.continuation = nil
        if case .failure = result { recognition?.cancel() }
        continuation.resume(with:result)
    }
}
