import AVFoundation
import Speech

/// Align suffixes of the recognizer's *revisable* transcript to a nearby part
/// of the script. Never count a repeated partial as newly spoken words.
struct ScriptAlignment {
    private let script: [String]
    private var cursor: Int
    private var previous: [String] = []
    private var previousCount = 0

    init(words: [String], at index: Int) {
        script = words.map(Self.normalize)
        cursor = min(words.count, max(0, index)) - 1
    }

    private static let numerals = ["zero","one","two","three","four","five","six","seven","eight","nine",
        "ten","eleven","twelve","thirteen","fourteen","fifteen","sixteen","seventeen","eighteen","nineteen","twenty"]
    private static func normalize(_ token: String) -> String {
        let key = token.lowercased().filter { $0.isLetter || $0.isNumber }
        if let n = numerals.firstIndex(of: key) { return String(n) }
        return key
    }

    mutating func newUtterance() {
        previous.removeAll(keepingCapacity: true)
        previousCount = 0
    }

    mutating func consume(_ partial: String) -> Int? {
        guard cursor + 1 < script.count else { return nil }
        let tokens = partial.split {
            !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’"
        }
        // Bound retained recognition text even on a long, unbroken monologue.
        let suffix = tokens.suffix(32).map { Self.normalize(String($0)) }
        let offset = tokens.count - suffix.count
        let sharedStart = offset - (previousCount - previous.count)
        var changed = 0
        while changed < suffix.count && previous.indices.contains(sharedStart + changed)
                && suffix[changed] == previous[sharedStart + changed] { changed += 1 }
        previous = suffix
        previousCount = tokens.count
        let before = cursor
        for i in changed..<suffix.count where !suffix[i].isEmpty {
            let phrase = suffix[max(0, i-11)...i]
            if let matched = match(phrase), matched > cursor { cursor = matched }
        }
        return cursor == before ? nil : cursor
    }

    private func match(_ phrase: ArraySlice<String>) -> Int? {
        // Local sequence alignment. A correctly recognized pair or phrase can
        // bridge skips. Earlier candidates remain eligible so a repeated phrase
        // doesn't advance to another copy further down the page.
        let low = max(0, cursor - 13), high = min(script.count, cursor + 33)
        var prior = Array(repeating: 0, count: high-low+1)
        var row = prior
        for word in phrase {
            for j in low..<high {
                let column = j-low+1
                let score = script[j] == word && !word.isEmpty ? 4 : -3
                row[column] = max(0, prior[column-1] + score, row[column-1] - 2, prior[column] - 2)
            }
            swap(&prior, &row)
        }
        var winner: Int?
        var best = Int.min
        for j in low..<high where script[j] == phrase.last {
            let ahead = j - cursor
            let evidence = prior[j-low+1]
            if ahead > 10 && evidence < 10 { continue }
            if ahead > 2 && evidence < 6 { continue }
            let rank = 10 * evidence - abs(ahead - 1)
            if rank > best { best = rank; winner = j }
        }
        return winner
    }
}

/// Conversion and request.append never run on the recorder's sample queue.
/// Only eight buffers can be pending, and stop invalidates old generations.
private final class SpeechFeed: @unchecked Sendable {
    private final class Session {
        let request: SFSpeechAudioBufferRecognitionRequest
        let target: AVAudioFormat
        let failed: () -> Void
        var converter: AVAudioConverter?

        init(_ request: SFSpeechAudioBufferRecognitionRequest, failed: @escaping () -> Void) {
            self.request = request
            self.target = request.nativeAudioFormat
            self.failed = failed
        }

        func send(_ sample: CMSampleBuffer) -> Bool {
            guard let desc = sample.formatDescription, desc.mediaSubType.rawValue == kAudioFormatLinearPCM
            else { return false }
            let source = AVAudioFormat(cmAudioFormatDescription: desc)
            guard source.sampleRate > 0, target.sampleRate > 0, source.channelCount > 0,
                  let pcm = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: UInt32(sample.numSamples))
            else { return false }
            pcm.frameLength = pcm.frameCapacity
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0,
                frameCount: Int32(sample.numSamples), into: pcm.mutableAudioBufferList) == noErr else { return false }
            if source == target { request.append(pcm); return true }
            if converter?.inputFormat != source {
                converter = AVAudioConverter(from: source, to: target)
                converter?.primeMethod = .none
                converter?.downmix = source.channelCount > target.channelCount
            }
            let frames = ceil(Double(sample.numSamples) * target.sampleRate / source.sampleRate) + 128
            guard let converter, let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: UInt32(frames))
            else { return false }
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, status in
                if supplied { status.pointee = .noDataNow; return nil }
                supplied = true
                status.pointee = .haveData
                return pcm
            }
            guard status != .error else { return false }
            if output.frameLength > 0 { request.append(output) }
            return true
        }
    }

    // Only immutable, fully delivered microphone samples cross the queue.
    // The worker is the sole consumer and the sole owner of converter state.
    private struct Packet: @unchecked Sendable {
        let session: Session
        let sample: CMSampleBuffer
    }

    private let lock = NSLock()
    private var active: Session?
    private let slots = DispatchSemaphore(value: 8)
    private let queue = DispatchQueue(label: "bubble.local-speech", qos: .userInitiated)

    func attach(_ request: SFSpeechAudioBufferRecognitionRequest, failed: @escaping () -> Void) {
        let session = Session(request, failed: failed)
        lock.withLock { active = session }
    }

    func detach() {
        let previous = lock.withLock { () -> Session? in
            defer { active = nil }
            return active
        }
        // Synchronize only with the single in-flight conversion. Pending work
        // checks identity before touching the request.
        queue.sync { previous?.request.endAudio() }
    }

    func append(_ sample: CMSampleBuffer) {
        guard let session = lock.withLock({ active }), sample.isValid, sample.dataReadiness == .ready,
              sample.numSamples > 0, slots.wait(timeout: .now()) == .success else { return }
        let packet = Packet(session: session, sample: sample)
        queue.async { [self] in
            let session = packet.session
            defer { slots.signal() }
            guard lock.withLock({ session === active }) else { return }
            if !session.send(packet.sample) {
                lock.withLock { if session === active { active = nil } }
                session.failed()
            }
        }
    }
}

@MainActor
final class VoiceTracker {
    var onWord: ((Int) -> Void)?
    var onError: ((String) -> Void)?

    private nonisolated let feed = SpeechFeed()
    private var alignment: ScriptAlignment?
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var timer: Task<Void,Never>?
    private var generation = 0
    private var rapidFailures = 0

    nonisolated func append(_ sample: CMSampleBuffer) { feed.append(sample) }

    func start(words: [String], at index: Int) {
        stop()
        guard !words.isEmpty else { onError?("Add an English script first."); return }
        alignment = ScriptAlignment(words: words, at: index)
        rapidFailures = 0
        // Only the setup sheet may trigger a system permission dialog.
        begin()
    }

    func stop() {
        alignment = nil
        endTask()
        recognizer = nil
    }

    private func fail(_ message: String) {
        stop()
        onError?(message)
    }

    private func endTask() {
        generation &+= 1
        timer?.cancel()
        timer = nil
        feed.detach()
        recognition?.cancel()
        recognition = nil
    }

    private func begin() {
        guard alignment != nil, recognition == nil else { return }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            fail("Allow Speech Recognition in System Settings → Privacy & Security.")
            return
        }
        if recognizer == nil { recognizer = SFSpeechRecognizer(locale: Locale(identifier:"en-US")) }
        guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            fail("On-device English (US) speech recognition is unavailable on this Mac.")
            return
        }
        recognizer.queue = .main
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.taskHint = .dictation
        request.shouldReportPartialResults = true
        request.addsPunctuation = false
        alignment?.newUtterance()
        let token = generation
        let started = ProcessInfo.processInfo.systemUptime
        recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let failed = error != nil
            let finished = result?.isFinal == true || failed
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                if let text, let index = self.alignment?.consume(text) { self.onWord?(index) }
                guard finished, self.generation == token else { return }
                let fast = failed && ProcessInfo.processInfo.systemUptime - started < 3
                self.rapidFailures = fast ? self.rapidFailures + 1 : 0
                if self.rapidFailures > 3 {
                    self.fail("On-device transcription could not continue. Check English (US) speech availability.")
                    return
                }
                self.endTask()
                if fast { self.schedule(after: 1) } else { self.begin() }
            }
        }
        feed.attach(request) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                self.fail("The microphone format could not be converted for speech recognition.")
            }
        }
        // Renew before long utterances approach the system task time limit.
        schedule(after: 50)
    }

    private func schedule(after seconds: UInt64) {
        let token = generation
        timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            guard let self, self.generation == token, self.alignment != nil else { return }
            self.endTask()
            self.begin()
        }
    }
}
