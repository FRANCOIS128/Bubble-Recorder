import AVFoundation
import AppKit

/// Retain just the most recent hardware surfaces, including when a slide is static.
/// The timer, audio lanes, encoder and pause clock all have one serial owner.
final class Frames {
    private let lock = NSLock()
    private var screen: CVPixelBuffer?
    private var face: CVPixelBuffer?
    private var placement = Placement()
    private var micTime = 0.0, faceTime = 0.0
    private var cameraID = "", micID = ""
    func select(camera: String, mic: String) {
        lock.withLock {
            if cameraID != camera { face = nil; faceTime = 0 }
            if micID != mic { micTime = 0 }
            cameraID = camera
            micID = mic
        }
    }
    func receive(_ value: CVPixelBuffer, time: Double, from id: String) -> Bool {
        lock.withLock {
            guard id == cameraID else { return false }
            face = value; faceTime = time
            return true
        }
    }
    func receiveMic(time: Double, from id: String) -> Bool {
        lock.withLock {
            guard id == micID else { return false }
            micTime = time
            return true
        }
    }
    func set(screen value: CVPixelBuffer?) { lock.withLock { screen = value } }
    func set(face value: CVPixelBuffer?, at t: Double) { lock.withLock { face = value; faceTime = t } }
    func set(placement value: Placement) { lock.withLock { placement = value } }
    func heard(_ t: Double) { lock.withLock { micTime = t } }
    var timestamps: (mic: Double, face: Double) { lock.withLock { (micTime, faceTime) } }
    var latest: (CVPixelBuffer?, CVPixelBuffer?, Placement) { lock.withLock { (screen, face, placement) } }
}

struct RecordingClock {
    var start: Double
    var paused: Double?
    var offset: Double = 0
    var lastResume: Double = 0
    mutating func toggle(at t: Double) {
        if let paused {
            offset += t - paused
            self.paused = nil
            lastResume = t
        } else { paused = t }
    }
    func time(at t: Double) -> Double { max(0, (paused ?? t) - start - offset) }
}

final class Recorder {
    let paths: MoviePaths
    let frames: Frames
    let queue = DispatchQueue(label: "studio.bubble.encode", qos: .userInitiated)
    let compositor: Compositor
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var effects: PointerEffects
    private let mixer: AudioMixer?
    private var clock: RecordingClock?
    private var timer: DispatchSourceTimer?
    private var lastFrame: Int64 = -1
    private var held: CVPixelBuffer?
    private var muted = false
    private var reported = false
    private var stopped = false
    var onError: ((String) -> Void)?

    init(directory: URL, size: MovieSize, frames: Frames, audio: Bool,
         enhanceVoice: Bool = false, effects: PointerEffects = PointerEffects()) throws {
        self.frames = frames
        paths = try MoviePaths(directory: directory)
        writer = try AVAssetWriter(outputURL: paths.partial, fileType: .mp4)
        compositor = Compositor(size)
        self.effects = effects
        mixer = audio ? AudioMixer(enhanceVoice:enhanceVoice) : nil
        let rate = size.videoBitrate
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height, AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: rate, AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalKey: 60, AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ])
        video.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ])
        guard writer.canAdd(video) else {
            throw RecorderError(L("H.264 is unavailable for this display size. Choose 1080p.",
                                  "当前分辨率不支持 H.264 编码。请选择 1080p。"))
        }
        writer.add(video)
        if let mixer {
            guard writer.canAdd(mixer.input) else { throw RecorderError(L("Cannot add the AAC track.", "无法添加 AAC 音轨。")) }
            writer.add(mixer.input)
        }
        writer.movieFragmentInterval = CMTime(value: 10, timescale: 1)
        writer.initialMovieFragmentInterval = CMTime(value: 2, timescale: 1)
    }

    func start(muted: Bool) throws -> Double {
        try queue.sync {
            guard frames.latest.0 != nil else { throw RecorderError(L("The display has not delivered a frame.", "尚未收到屏幕画面。")) }
            guard writer.startWriting() else { throw writer.error ?? RecorderError(L("Cannot create movie.", "无法创建视频文件。")) }
            writer.startSession(atSourceTime: .zero)
            self.muted = muted
            let t = hostSeconds()
            clock = RecordingClock(start: t)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            self.timer = timer
            timer.schedule(deadline: .now(), repeating: .nanoseconds(33_333_333), leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in autoreleasepool { self?.tick() } }
            timer.resume()
            return t
        }
    }

    func audio(_ sample: CMSampleBuffer, host: Double, microphone: Bool) {
        queue.async { [weak self] in
            guard let self, !stopped, let clock, let mixer, clock.paused == nil,
                  host >= max(clock.start, clock.lastResume), (!microphone || !muted) else { return }
            mixer.push(sample, at: clock.time(at: host), microphone: microphone)
        }
    }
    func mute(_ value: Bool) { queue.async { self.muted = value } }
    func click(_ point: CGPoint, at host: Double) {
        queue.async {
            guard let clock = self.clock, clock.paused == nil, !self.stopped,
                  host >= max(clock.start,clock.lastResume) else { return }
            self.effects.click(point,at:clock.time(at:host))
        }
    }
    func togglePause(at t: Double) {
        queue.async {
            self.clock?.toggle(at:t)
            self.effects.reset()
            self.mixer?.markDiscontinuity(at:self.clock?.time(at:t) ?? 0)
        }
    }

    private func fail(_ reason: String) {
        guard !reported else { return }
        reported = true
        onError?(writer.error?.localizedDescription ?? reason)
    }

    // Reuse the last encoded surface if scheduling jitter skips a frame slot.
    // Never invent new capture time or retain an unbounded queue of hardware surfaces.
    private func fill(before index: Int64) {
        guard let held else { return }
        while lastFrame + 1 < index && video.isReadyForMoreMediaData {
            let t = CMTime(value: lastFrame + 1, timescale: 30)
            guard adaptor.append(held, withPresentationTime:t) else { fail(L("Cannot hold video frame.", "无法写入重复帧。")); return }
            lastFrame += 1
        }
    }

    private func tick() {
        guard let clock, clock.paused == nil, !stopped, !reported else { return }
        guard writer.status == .writing else { fail(L("The MP4 writer stopped unexpectedly.", "MP4 写入意外中断。")); return }
        let elapsed = clock.time(at: hostSeconds())
        mixer?.flush(through: elapsed - 0.22)
        if let error = mixer?.failure { fail(error); return }
        let index = lastFrame == -1 ? 0 : Int64((elapsed * 30).rounded())
        guard index > lastFrame else { return }
        guard index - lastFrame < 150 else {
            fail(L("Video stalled. Try 1080p or a faster destination.", "视频写入停滞。请改用 1080p 或选择写入速度更快的磁盘。"))
            return
        }
        fill(before:index)
        guard index == lastFrame + 1, video.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { return }
        let (display, camera, placement) = frames.latest
        guard let display else { return }
        var pixel: CVPixelBuffer?
        let limits = [kCVPixelBufferPoolAllocationThresholdKey as String: 10] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limits, &pixel) == kCVReturnSuccess, let pixel else { return }
        compositor.render(screen: display, camera: camera, placement: placement,
                          effects: effects.sample(at:elapsed), to: pixel)
        if adaptor.append(pixel, withPresentationTime: CMTime(value: index, timescale: 30)) {
            held = pixel
            lastFrame = index
        } else { fail(L("Failed to append a video frame.", "无法写入视频帧。")) }
    }

    func finish(at host: Double, keepSource: Bool = false, completion: @escaping (Result<URL, Error>) -> Void) {
        queue.async { [self] in
            guard !stopped else { return }
            stopped = true
            timer?.cancel()
            timer = nil
            guard let clock, lastFrame >= 0, writer.status == .writing else {
                completion(.failure(writer.error ?? RecorderError(L("No video frames were written.", "没有写入任何视频帧。"))))
                return
            }
            let end = max(lastFrame + 1, Int64((clock.time(at: host) * 30).rounded()))
            let duration = CMTime(value: end, timescale: 30)
            let deadline = hostSeconds() + 3
            while lastFrame+1 < end && end - lastFrame < 150 && hostSeconds() < deadline && writer.status == .writing {
                fill(before:end)
                if lastFrame+1 < end { Thread.sleep(forTimeInterval:0.002) }
            }
            held = nil
            if let mixer {
                repeat {
                    mixer.flush(through: duration.seconds)
                    if mixer.writtenSeconds >= duration.seconds - 1/48000 || mixer.failure != nil { break }
                    Thread.sleep(forTimeInterval: 0.005)
                } while hostSeconds() < deadline && writer.status == .writing
                if mixer.writtenSeconds < duration.seconds - 1/48000 { fail(mixer.failure ?? L("Audio ended early.", "音频提前结束。")) }
            }
            writer.endSession(atSourceTime: duration)
            video.markAsFinished()
            mixer?.input.markAsFinished()
            writer.finishWriting { [self] in
                guard writer.status == .completed else {
                    completion(.failure(writer.error ?? RecorderError(L("Finalizing failed. Check the partial recording.",
                                                                       "视频封装失败。请检查录制目录中的 .partial.mp4 文件。"))))
                    return
                }
                if keepSource {
                    completion(.success(paths.partial))
                    return
                }
                do {
                    try FileManager.default.moveItem(at: paths.partial, to: paths.final)
                    completion(.success(paths.final))
                } catch { completion(.failure(error)) }
            }
        }
    }
}
