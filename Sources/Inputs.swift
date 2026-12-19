import AppKit
import AVFoundation
import ScreenCaptureKit

private struct InputError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// Never substitute callback arrival time for presentation time. Camera, audio hardware
// and WindowServer can have different clock origins, rates, and delivery latencies.
private func hostTime(_ sample: CMSampleBuffer, clock: CMClock?) -> Double? {
    let pts = sample.presentationTimeStamp
    guard pts.isNumeric else { return nil }
    let host = CMClockGetHostTimeClock()
    let time = clock.map { CMSyncConvertTime(pts, from: $0, to: host) } ?? pts
    return time.isNumeric ? time.seconds : nil
}

/// The app sets the closures once before configuring any sources. Media callbacks
/// run on serial sample queues and should return quickly. Errors go to the main queue.
final class Inputs: NSObject, SCStreamOutput, SCStreamDelegate {
    static var cameras: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                         mediaType: .video, position: .unspecified).devices
    }
    static var microphones: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external],
                                         mediaType: .audio, position: .unspecified).devices
    }

    var onCamera: ((CVPixelBuffer, Double, String) -> Void)?
    var onMic: ((CMSampleBuffer, Double, String) -> Void)?
    var onScreen: ((CVPixelBuffer, Double) -> Void)?
    var onSystem: ((CMSampleBuffer, Double) -> Void)?
    var onError: ((String) -> Void)?

    private let devices = DispatchQueue(label: "bubble.devices", qos: .userInitiated)
    private var cameraSource: DeviceSource?
    private var micSource: DeviceSource?
    private let displayQueue = DispatchQueue(label: "bubble.display", qos: .userInitiated)
    private let audioQueue = DispatchQueue(label: "bubble.system", qos: .userInitiated)
    private let lock = NSLock()
    private var current: SCStream?
    private var generation = 0
    private var reportedFailure = false

    // Independent sessions keep the microphone clock running during camera changes.
    func configure(camera: String?, mic: String?) {
        devices.async { [weak self] in
            guard let self else { return }
            micSource = reconcile(micSource, requested: mic, media: .audio)
            cameraSource = reconcile(cameraSource, requested: camera, media: .video)
        }
    }

    private func reconcile(_ existing: DeviceSource?, requested: String?, media: AVMediaType) -> DeviceSource? {
        if let existing, existing.id == requested, existing.session.isRunning,
           AVCaptureDevice.authorizationStatus(for: media) == .authorized {
            return existing
        }
        existing?.stop()
        guard let requested else { return nil }
        do {
            let source = try DeviceSource(id: requested, media: media)
            source.deliver = { [weak self] sample, time in
                if media == .audio {
                    self?.onMic?(sample, time, requested)
                } else if let image = sample.imageBuffer {
                    self?.onCamera?(image, time, requested)
                }
            }
            source.failed = { [weak self, weak source] message in
                self?.devices.async { [weak self, weak source] in
                    guard let self, let source else { return }
                    if self.cameraSource === source { self.cameraSource = nil }
                    else if self.micSource === source { self.micSource = nil }
                    else { return }
                    source.stop()
                    self.report(message)
                }
            }
            source.session.startRunning()
            guard source.session.isRunning else {
                source.stop()
                throw InputError("Could not start \(source.name). Check permissions and device availability.")
            }
            return source
        } catch {
            report(error.localizedDescription)
            return nil
        }
    }

    private func report(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.onError?(message) }
    }

    func startScreen(display: CGDirectDisplayID, width: Int, height: Int,
                     cursor: Bool, systemAudio: Bool, promptWindow: CGWindowID? = nil,
                     testStage: (id: CGWindowID, pid: pid_t)? = nil) async throws {
        let token = try lock.withLock { () throws -> Int in
            guard current == nil else { throw InputError("A display capture is already running.") }
            generation += 1
            return generation
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let screen = content.displays.first(where: { $0.displayID == display }) else {
            throw InputError("The selected display is no longer available. Choose another display.")
        }
        // Exclude the *owner* of the prompter plus all recorder instances. This
        // protects the editor, controls and windows shown after startCapture as well.
        // exceptingWindows on an exclusion filter would put those windows BACK.
        let promptOwner = promptWindow.flatMap { id in
            content.windows.first { $0.windowID == id }?.owningApplication?.processID
        }
        if let promptWindow {
            guard promptWindow != 0 else { throw RecordingPrivacy.Failure.unverified }
            // A private panel may be absent in SCShareableContent. In that case
            // verify AppKit ownership without relying on the panel's sharingType.
            let local = await MainActor.run {
                NSApp.windows.contains { $0.windowNumber == Int(promptWindow) }
            }
            guard local else { throw RecordingPrivacy.Failure.unverified }
        }
        let owners = content.applications.map { WindowOwner(pid:$0.processID, bundle:$0.bundleIdentifier) }
        let excluded = try RecordingPrivacy.excluded(owners:owners, current:getpid(),
                                                       bundle:Bundle.main.bundleIdentifier, panelOwner:promptOwner)
        let privateApps = content.applications.filter { excluded.contains($0.processID) }
        if let testStage {
            guard let stage = content.windows.first(where: { $0.windowID == testStage.id }),
                  stage.owningApplication?.processID == testStage.pid,
                  !excluded.contains(testStage.pid), stage.isOnScreen,
                  stage.frame.width >= CGFloat(screen.width)-2, stage.frame.height >= CGFloat(screen.height)-2
            else { throw InputError("The local test background is unavailable. Capture cancelled.") }
            print("Excluded prompter",promptWindow ?? 0,"local owner",getpid(),"protected processes",privateApps.count)
        }
        let filter = SCContentFilter(display:screen, excludingApplications:privateApps, exceptingWindows:[])
        if #available(macOS 14.2, *) { filter.includeMenuBar = false }
        let settings = SCStreamConfiguration()
        settings.width = width
        settings.height = height
        settings.preservesAspectRatio = true
        settings.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        settings.queueDepth = 5
        settings.showsCursor = cursor
        settings.pixelFormat = kCVPixelFormatType_32BGRA
        settings.colorSpaceName = CGColorSpace.sRGB
        settings.capturesAudio = systemAudio
        settings.excludesCurrentProcessAudio = true
        settings.sampleRate = 48_000
        settings.channelCount = 2

        let stream = SCStream(filter: filter, configuration: settings, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: displayQueue)
            if systemAudio {
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
            }
            try lock.withLock {
                guard generation == token else { throw CancellationError() }
                reportedFailure = false
                current = stream
            }
            try await stream.startCapture()
            guard isCurrent(stream) else {
                try? await stream.stopCapture()
                throw CancellationError()
            }
        } catch {
            lock.withLock { if current === stream { current = nil } }
            detach(stream)
            throw error
        }
    }

    func stopScreen() async {
        let previous = lock.withLock { () -> SCStream? in
            generation += 1
            defer { current = nil }
            return current
        }
        if let previous {
            try? await previous.stopCapture()
            detach(previous)
        }
    }

    private func detach(_ stream: SCStream) {
        try? stream.removeStreamOutput(self, type: .screen)
        try? stream.removeStreamOutput(self, type: .audio)
    }

    private func isCurrent(_ stream: SCStream) -> Bool {
        lock.withLock { current === stream }
    }

    // A Control Center stop can trigger multiple delegate methods. Report only
    // once and never let a delayed error stop a subsequent recording.
    private func report(_ message: String, for stream: SCStream) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let shouldReport = self.lock.withLock {
                guard self.current === stream, !self.reportedFailure else { return false }
                self.reportedFailure = true
                return true
            }
            if shouldReport { self.onError?(message) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        report("Display capture stopped. \(error.localizedDescription)", for: stream)
    }

    func userDidStopStream(_ stream: SCStream) {
        report("Display capture was stopped in Control Center.", for: stream)
    }

    func outputVideoEffectDidStart(for stream: SCStream) {
        report("Turn off macOS Presenter Overlay to avoid recording the camera twice.", for: stream)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard isCurrent(stream), sample.isValid, sample.dataReadiness == .ready,
              let time = hostTime(sample, clock: stream.synchronizationClock) else { return }
        switch type {
        case .screen:
            guard let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
                  let image = sample.imageBuffer else { return }
            onScreen?(image, time)
        case .audio:
            if sample.numSamples > 0 { onSystem?(sample, time) }
        @unknown default: break
        }
    }
}

private final class DeviceSource: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
                                  AVCaptureAudioDataOutputSampleBufferDelegate {
    let id: String
    let name: String
    let session = AVCaptureSession()
    var deliver: ((CMSampleBuffer, Double) -> Void)?
    var failed: ((String) -> Void)?
    private var observers = [NSObjectProtocol]()

    init(id: String, media: AVMediaType) throws {
        let kind = media == .video ? "Camera" : "Microphone"
        guard AVCaptureDevice.authorizationStatus(for: media) == .authorized else {
            throw InputError("\(kind) access is unavailable. Check Privacy & Security in System Settings.")
        }
        guard let device = AVCaptureDevice(uniqueID: id), device.isConnected, device.hasMediaType(media) else {
            throw InputError("\(kind) disconnected. Please select a connected device.")
        }
        self.id = id
        self.name = device.localizedName
        super.init()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw InputError("Could not connect to \(name).") }
        session.addInput(input)
        let queue = DispatchQueue(label: "bubble.\(media.rawValue)", qos: .userInitiated)
        if media == .video {
            if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            guard session.canAddOutput(output) else { throw InputError("No video output on \(name).") }
            session.addOutput(output)
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
            // A USB camera may offer only 29.97, 25, or 15 fps. Keep its native rate then.
            if (try? device.lockForConfiguration()) != nil {
                defer { device.unlockForConfiguration() }
                if device.activeFormat.videoSupportedFrameRateRanges.contains(where: {
                    $0.minFrameRate <= 30 && $0.maxFrameRate >= 30
                }) {
                    let period = CMTime(value: 1, timescale: 30)
                    device.activeVideoMinFrameDuration = period
                    device.activeVideoMaxFrameDuration = period
                }
            }
            output.setSampleBufferDelegate(self, queue: queue)
        } else {
            let output = AVCaptureAudioDataOutput()
            // The hardware may be mono, stereo, 44.1 or 48 kHz. AudioMixer owns conversion.
            guard session.canAddOutput(output) else { throw InputError("No audio output on \(name).") }
            session.addOutput(output)
            output.setSampleBufferDelegate(self, queue: queue)
        }

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVCaptureDeviceWasDisconnected,
                                             object: device, queue: nil) { [weak self] _ in
            self?.failed?("\(kind) disconnected. Please select a connected device.")
        })
        observers.append(center.addObserver(forName: .AVCaptureSessionWasInterrupted,
                                             object: session, queue: nil) { [weak self] _ in
            self?.failed?("\(kind) capture was interrupted.")
        })
        observers.append(center.addObserver(forName: .AVCaptureSessionRuntimeError,
                                             object: session, queue: nil) { [weak self] notice in
            let detail = (notice.userInfo?[AVCaptureSessionErrorKey] as? Error)?.localizedDescription
            self?.failed?("\(kind) capture failed. \(detail ?? "")")
        })
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard sample.isValid, sample.dataReadiness == .ready,
              let time = hostTime(sample, clock: session.synchronizationClock) else { return }
        deliver?(sample, time)
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        session.stopRunning()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}
