import Accelerate
import Foundation

/// Operates on the 48 kHz microphone lane on the encoder queue. Linked gains
/// preserve the stereo image. No lookahead or sample-rate change is introduced.
final class VoiceEnhancer {
    private struct Channel {
        // Second-order Butterworth high pass at 75 Hz for rumble and handling noise.
        private var z1: Float = 0, z2: Float = 0
        private var low: Float = 0

        mutating func split(_ x: Float) -> (Float, Float) {
            let y = 0.993081 * x + z1
            z1 = -1.986162 * x + 1.986116 * y + z2
            z2 = 0.993081 * x - 0.986212 * y
            low += 0.38 * (y - low)
            return (low, y - low)
        }
    }

    private struct Band {
        var power: Float = 0
        var floor: Float
        var gain: Float = 1
        let ceiling: Float

        init(noise: Float) {
            floor = noise * noise
            ceiling = floor * 3
        }

        mutating func update(_ energy: Float) {
            // Follow each band's quiet envelope. Cap the estimate so sustained
            // speech is not slowly learned as room noise.
            power += 0.27 * (energy - power)
            let lower = max(ceiling * 0.04, min(ceiling, power))
            floor += (lower < floor ? 0.035 : 0.006) * (lower - floor)
            let clean = max(0.13, 1 - 1.6 * floor / max(1e-10, power))
            gain += (clean > gain ? 0.90 : 0.18) * (clean - gain)
        }
    }

    private var left = Channel(), right = Channel()
    private var body = Band(noise: 0.003)
    private var air = Band(noise: 0.0018)
    private var energy: Float = 0, hiss: Float = 0
    private var envelope: Float = 0, gain: Float = 1
    private var lowGain: Float = 1, highGain: Float = 1
    private var lowStep: Float = 0, highStep: Float = 0
    private var count = 0, silent = 0
    private let echo = PlaybackEcho()

    private func updateGains() {
        let frames: Float = 240
        body.update(energy / frames)
        air.update(hiss / frames)
        let rms = sqrtf(body.power + air.power)
        // A falling, quiet envelope is more likely to be reflected sound.
        // Duck its tail, leaving the initial consonants and sustained vowels.
        envelope = max(rms, envelope * 0.985)
        let tail = min(1, 0.30 + 3 * rms / max(0.001, envelope) + 23 * rms)
        let voiced = rms > 0.010 && rms > 2 * sqrtf(body.floor + air.floor)
        let target: Float = voiced ? min(3.5, max(0.18, 0.105 / max(0.001, envelope))) : min(1, gain)
        gain += (target < gain ? 0.27 : 0.017) * (target - gain)
        lowStep = (gain * body.gain * tail - lowGain) / frames
        highStep = (gain * air.gain * tail - highGain) / frames
        count = 0
        energy = 0
        hiss = 0
    }

    func process(left l: Float, right r: Float, reference: Float) -> (Float, Float) {
        let prediction = echo.consume(microphone: (l + r) * 0.5, reference: reference)
        let quiet = l == 0 && r == 0
        // Never inject inverse playback or a filter tail into a missing/muted mic.
        let a = left.split(quiet ? 0 : l - prediction)
        let b = right.split(quiet ? 0 : r - prediction)
        energy += max(a.0 * a.0, b.0 * b.0)
        hiss += max(a.1 * a.1, b.1 * b.1)
        lowGain += lowStep
        highGain += highStep
        count += 1
        if count == 240 { updateGains() }
        if quiet {
            silent += 1
            if silent == 1920 {
                left = Channel()
                right = Channel()
            }
            return (0, 0)
        }
        silent = 0
        return (a.0 * lowGain + a.1 * highGain, b.0 * lowGain + b.1 * highGain)
    }
}

/// Estimate the strongest delayed, correlated playback path over the last
/// 100 ms. No system audio is acquired here. When the user excludes it,
/// the reference is silent and the delay search is skipped.
private final class PlaybackEcho {
    private static let window = 4_800, history = 12_000, stride = 8
    private var mic = [Float](repeating: 0, count: window)
    private var ref = [Float](repeating: 0, count: window + history)
    private var shortMic = [Float](repeating: 0, count: window / stride)
    private var shortRef = [Float](repeating: 0, count: (window + history) / stride)
    private var position = 0
    private var activeUntil = 0

    private struct Path {
        var delay = 0
        var gain: Float = 0
    }
    private var previous = Path(), current = Path()
    private var fade: Float = 1
    private var observedPower: Float = 0, predictedPower: Float = 0

    func consume(microphone: Float, reference: Float) -> Float {
        let i = Self.history + position
        mic[position] = microphone
        ref[i] = reference
        if abs(reference) > 0.001 { activeUntil = i + 1 }
        var result = ref[i-current.delay] * current.gain
        if fade < 1 {
            let old = ref[i-previous.delay] * previous.gain
            result = old + fade * (result - old)
            fade = min(1, fade + 1.0 / 480)
        }
        // A playback route can change faster than the delay search. Limit stale
        // cancellation to the observed microphone level with a 2 ms envelope.
        observedPower += (microphone * microphone - observedPower) / 96
        predictedPower += (result * result - predictedPower) / 96
        if predictedPower > 4 * observedPower {
            result *= 4 * observedPower / predictedPower
        }
        position += 1
        if position == Self.window {
            previous = current
            current = activeUntil > 0 ? estimate() : Path()
            fade = 0
            position = 0
            if activeUntil > 0 {
                ref.withUnsafeMutableBufferPointer { p in
                    memmove(p.baseAddress!, p.baseAddress! + Self.window, Self.history * MemoryLayout<Float>.stride)
                    return
                }
                activeUntil = max(0, activeUntil - Self.window)
            }
        }
        return result
    }

    private func estimate() -> Path {
        func decimate(_ source: [Float], into output: inout [Float]) {
            for i in output.indices {
                var sum: Float = 0
                for j in 0..<Self.stride { sum += source[i * Self.stride + j] }
                output[i] = sum / Float(Self.stride)
            }
        }
        decimate(mic, into: &shortMic)
        decimate(ref, into: &shortRef)
        let coarse = search(shortMic, shortRef, 0...(Self.history / Self.stride))
        guard coarse.score > 0.20 else { return Path() }
        let center = coarse.path.delay * Self.stride
        let fine = search(mic, ref, max(0, center - 12)...min(Self.history, center + 12))
        guard fine.score > 0.30 else { return Path() }
        return fine.path
    }

    private func search(_ voice: [Float], _ reference: [Float],
                        _ delays: ClosedRange<Int>) -> (path: Path, score: Float) {
        var best = Path()
        var score: Float = 0
        let n = vDSP_Length(voice.count)
        let history = reference.count - voice.count
        var voiceEnergy: Float = 0
        vDSP_svesq(voice, 1, &voiceEnergy, n)
        guard voiceEnergy > 1e-7 else { return (best, score) }
        reference.withUnsafeBufferPointer { samples in
            voice.withUnsafeBufferPointer { input in
                for lag in delays {
                    let segment = samples.baseAddress! + (history - lag)
                    var refEnergy: Float = 0, product: Float = 0
                    vDSP_svesq(segment, 1, &refEnergy, n)
                    guard refEnergy > 1e-6 else { continue }
                    vDSP_dotpr(input.baseAddress!, 1, segment, 1, &product, n)
                    let correlation = abs(product) / sqrtf(refEnergy * voiceEnergy)
                    if correlation > score {
                        score = correlation
                        best = Path(delay: lag, gain: min(1.0, max(-1.0, product / refEnergy)))
                    }
                }
            }
        }
        return (best, score)
    }
}
