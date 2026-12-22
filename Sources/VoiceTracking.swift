import AVFoundation
import Speech

/// Short local alignment tolerates missing/misheard words. A distinctive
/// three-word sequence can relocate to another sentence anywhere in the script.
struct ScriptAlignment {
    private let script: [String]
    private let anchors: [[String]: Int]
    private let acronyms: Set<String>
    private let fillers: Set<String>
    private var cursor: Int
    private var previous: [String] = []
    private var previousCount = 0
    private var confirmedThrough = 0
    private var lastSpeechEnd: TimeInterval?

    init(words: [String], at index: Int) {
        script = words.map(Self.normalize)
        acronyms = Set(words.filter {
            (2...8).contains($0.count) && $0.allSatisfy(\.isUppercase)
        }.map(Self.normalize))
        fillers = Set(["um", "uh", "erm", "hmm"]).subtracting(script)
        cursor = min(words.count, max(0, index)) - 1
        var positions: [[String]: Int] = [:]
        for i in script.indices where i >= 2 {
            let key = Array(script[i-2...i])
            guard key.contains(where: { !Self.common.contains($0) }) else { continue }
            // Repeated phrases are ambiguous until a more specific word arrives.
            positions[key] = positions[key] == nil ? i : -1
        }
        anchors = positions
    }

    private static let numerals = ["zero","one","two","three","four","five","six","seven","eight","nine",
        "ten","eleven","twelve","thirteen","fourteen","fifteen","sixteen","seventeen","eighteen","nineteen","twenty"]
    private static let common: Set<String> = [
        "a", "an", "and", "are", "as", "at", "by", "for", "from", "i", "in", "is", "it", "of",
        "on", "or", "our", "so", "that", "the", "this", "to", "we", "will", "with", "you"
    ]
    private static func normalize(_ token: String) -> String {
        let key = token.lowercased().filter { $0.isLetter || $0.isNumber }
        if let n = numerals.firstIndex(of: key) { return String(n) }
        return key
    }

    mutating func newUtterance() {
        previous.removeAll(keepingCapacity: true)
        previousCount = 0
        confirmedThrough = 0
        lastSpeechEnd = nil
    }

    private func spokenWords(_ partial: String) -> [String] {
        let tokens = partial.split {
            !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’"
        }.map { Self.normalize(String($0)) }.filter { !$0.isEmpty && !fillers.contains($0) }
        guard !acronyms.isEmpty else { return tokens }
        // Join spelled letters only for abbreviations present in the script.
        var words: [String] = []
        var i = 0
        while i < tokens.count {
            var word = tokens[i], candidate = word
            var next = i + 1
            if word.count == 1 {
                for j in next..<min(tokens.count, i + 8) {
                    guard tokens[j].count == 1 else { break }
                    candidate += tokens[j]
                    if acronyms.contains(candidate) { word = candidate; next = j + 1 }
                }
            }
            words.append(word)
            i = next
        }
        return words
    }

    mutating func consume(_ partial: String, speechStart: TimeInterval? = nil,
                          speechEnd: TimeInterval? = nil) -> Int? {
        guard !script.isEmpty else { return nil }
        // A pause can start a new transcript within the same recognition task.
        // An overlapping audio range instead means a revised partial.
        if let start = speechStart, let lastSpeechEnd, start > lastSpeechEnd + 0.2 {
            newUtterance()
        }
        if let end = speechEnd, end > 0 { lastSpeechEnd = max(lastSpeechEnd ?? 0, end) }
        let tokens = spokenWords(partial)
        // Bound retained recognition text even on a long, unbroken monologue.
        let suffix = Array(tokens.suffix(32))
        let offset = tokens.count - suffix.count
        let sharedStart = offset - (previousCount - previous.count)
        var changed = 0
        while changed < suffix.count && previous.indices.contains(sharedStart + changed)
                && suffix[changed] == previous[sharedStart + changed] { changed += 1 }
        previous = suffix
        previousCount = tokens.count
        let before = cursor
        for i in changed..<suffix.count where !suffix[i].isEmpty {
            let end = offset + i + 1
            if i >= 2, let anchor = anchors[Array(suffix[i-2...i])], anchor >= 0 {
                // Apple's partial hypotheses can shrink and grow again.
                // Only rewind on *new* speech, never on a revised old prefix.
                if anchor >= cursor || end > confirmedThrough {
                    cursor = anchor
                    confirmedThrough = max(confirmedThrough, end)
                }
                continue
            }
            let phrase = suffix[max(0, i-11)...i]
            if let matched = match(phrase), matched > cursor {
                cursor = matched
                confirmedThrough = max(confirmedThrough, end)
            }
        }
        return cursor == before ? nil : cursor
    }

    private func match(_ phrase: ArraySlice<String>) -> Int? {
        // Local sequence alignment. A correctly recognized pair or phrase can
        // bridge skips. Earlier candidates remain eligible so a repeated phrase
        // doesn't advance to another copy further down the page.
        let low = max(0, cursor - 13), high = min(script.count, cursor + 11)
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
            if ahead > 2 {
                guard evidence >= 6, phrase.count >= 2,
                      script[j-1] == phrase[phrase.endIndex-2],
                      !Self.common.contains(script[j-1]) || !Self.common.contains(script[j])
                else { continue }
            }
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

struct SpeechWindow {
    let started: TimeInterval
    var lastSpeech: TimeInterval?

    func shouldRenew(at time: TimeInterval) -> Bool {
        // Look for a pause from 45 s onwards. Leave headroom for on-device
        // recognizer limits even when someone is speaking continuously.
        let age = time - started
        return age >= 54 || (age >= 45 && time - (lastSpeech ?? started) >= 1.5)
    }
}

@MainActor
final class VoiceTracker {
    var onWord: ((Int) -> Void)?
    var onError: ((String) -> Void)?
    private(set) var lastFailure: Failure?

    enum Failure {
        case noScript, noMic, permission, unavailable, interrupted, format

        var message: String {
            switch self {
            case .noScript:
                return L("Add an English script first.", "请先添加英文讲稿。")
            case .noMic:
                return L("Enable a microphone to follow your speech.", "请启用麦克风后再使用语音跟读。")
            case .permission:
                return L("Allow Speech Recognition in System Settings → Privacy & Security.",
                         "请在“系统设置 → 隐私与安全性”中允许语音识别。")
            case .unavailable:
                return L("On-device English (US) speech recognition is unavailable on this Mac.",
                         "本机暂时无法识别美式英语。")
            case .interrupted:
                return L("On-device transcription could not continue. Check English (US) speech availability.",
                         "本机语音识别已中断，请检查美式英语语音识别是否可用。")
            case .format:
                return L("The microphone format could not be converted for speech recognition.",
                         "无法将麦克风音频转换为语音识别所需的格式。")
            }
        }
    }

    private nonisolated let feed = SpeechFeed()
    private var alignment: ScriptAlignment?
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var timer: Task<Void,Never>?
    private var generation = 0
    private var rapidFailures = 0
    private var window = SpeechWindow(started: 0)

    nonisolated func append(_ sample: CMSampleBuffer) { feed.append(sample) }

    func start(words: [String], at index: Int) {
        stop()
        lastFailure = nil
        guard !words.isEmpty else { fail(.noScript); return }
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

    private func fail(_ failure: Failure) {
        stop()
        lastFailure = failure
        onError?(failure.message)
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
            fail(.permission)
            return
        }
        if recognizer == nil { recognizer = SFSpeechRecognizer(locale: Locale(identifier:"en-US")) }
        guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            fail(.unavailable)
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
        window = SpeechWindow(started: started)
        recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let transcript = result?.bestTranscription
            let text = transcript?.formattedString
            let first = transcript?.segments.first?.timestamp
            let end = transcript?.segments.last.map { $0.timestamp + $0.duration }
            let failed = error != nil
            let finished = result?.isFinal == true || failed
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                if let text, !text.isEmpty { self.window.lastSpeech = ProcessInfo.processInfo.systemUptime }
                if let text, let index = self.alignment?.consume(text, speechStart: first, speechEnd: end) {
                    self.onWord?(index)
                }
                guard finished, self.generation == token else { return }
                let fast = failed && ProcessInfo.processInfo.systemUptime - started < 3
                self.rapidFailures = fast ? self.rapidFailures + 1 : 0
                if self.rapidFailures > 3 {
                    self.fail(.interrupted)
                    return
                }
                self.endTask()
                if fast { self.schedule(after: 1) } else { self.begin() }
            }
        }
        feed.attach(request) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                self.fail(.format)
            }
        }
        // Renew before long utterances approach the system task time limit.
        schedule(after: 45)
    }

    private func schedule(after seconds: UInt64) {
        let token = generation
        timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            guard let self, self.generation == token, self.alignment != nil else { return }
            if self.recognition != nil && !self.window.shouldRenew(at: ProcessInfo.processInfo.systemUptime) {
                self.schedule(after: 1)
                return
            }
            self.endTask()
            self.begin()
        }
    }
}
