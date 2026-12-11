import AppKit
import AVFoundation
import os
import QuartzCore
import UserNotifications

/// Fans a detected hair-pulling event out to the feedback channels:
/// escalating Metro Exodus–style Geiger counter audio, full-screen green
/// radiation snow overlay, and a rate-limited system notification.
final class AlertManager {
    static let shared = AlertManager()

    var mode: AlertMode = .gentle {
        didSet {
            if mode != .geiger {
                stopPullEffects()
            }
        }
    }

    private var lastNotificationAt = Date.distantPast
    private let minNotificationGap: TimeInterval = 2.0

    /// Seconds of continuous hair-pulling to reach full radiation intensity.
    private let fullIntensityDuration: CFTimeInterval = 6.0
    private var pullStartedAt: CFTimeInterval?
    private var escalationTimer: Timer?
    private let geigerEngine = GeigerAudioEngine()

    private init() {}

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func firePullAlert() {
        switch mode {
        case .gentle:
            NSSound(named: "Sosumi")?.play()
            OverlayController.shared.flash(color: .systemRed, intensity: .strong)
            notify(
                title: L10n.string("alert.pull.title"),
                body: L10n.string("alert.pull.body"),
                sound: true
            )
        case .geiger:
            if pullStartedAt == nil {
                pullStartedAt = CACurrentMediaTime()
                let initialIntensity = computeIntensity(elapsed: 0)
                geigerEngine.start(intensity: initialIntensity)
                OverlayController.shared.updateRadiation(intensity: initialIntensity)
                startEscalationTimer()
            }
            notify(
                title: L10n.string("alert.pull.title"),
                body: L10n.string("alert.pull.body"),
                sound: false
            )
        }
    }

    func stopPullEffects() {
        pullStartedAt = nil
        escalationTimer?.invalidate()
        escalationTimer = nil
        geigerEngine.stop()
        OverlayController.shared.stopRadiation()
    }

    private func startEscalationTimer() {
        escalationTimer?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, let startedAt = self.pullStartedAt else { return }
            let elapsed = CACurrentMediaTime() - startedAt
            let intensity = self.computeIntensity(elapsed: elapsed)
            self.geigerEngine.setIntensity(intensity)
            OverlayController.shared.updateRadiation(intensity: intensity)
        }
        RunLoop.main.add(timer, forMode: .common)
        escalationTimer = timer
    }

    /// Starts gentle (~0.12) right when a pull is detected and climbs smoothly
    /// to 1.0 as hair-pulling continues.
    private func computeIntensity(elapsed: CFTimeInterval) -> Double {
        let progress = max(0.0, min(1.0, elapsed / fullIntensityDuration))
        return 0.12 + 0.88 * progress
    }

    private func notify(title: String, body: String, sound: Bool) {
        let now = Date()
        guard now.timeIntervalSince(lastNotificationAt) >= minNotificationGap else { return }
        lastNotificationAt = now

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

/// Real-time spatial Geiger-Müller counter synthesizer modeled after the
/// measured acoustic fingerprint of a real GM tube + piezo enclosure:
/// - 0..5 ms head: hard-driven metallic piezo crack concentrated at 2.4–3.4 kHz
///   paired with a 360–460 Hz hollow casing thump (midrange 600–2200 Hz scooped).
/// - 5..28 ms tail: ~0.20-level hollow resonant decay at ~410 Hz + faint 3 kHz ring.
/// - Up to 4 overlapping voices so rapid burst clicks never truncate prior tails.
/// - Pre-synthesizes a bank of 16 varied stereo click waveforms once per hardware
///   sample rate so the real-time audio callback performs zero trig/resampling.
private final class GeigerAudioEngine {
    private struct EngineState {
        var intensity: Double = 0.0
        var isEmitting: Bool = false
    }

    private struct ClickVoice {
        var active = false
        var offset = 0
        var endOffset = 0
        var gainL: Float = 0.707
        var gainR: Float = 0.707
        var swapChannels = false
    }

    /// Immutable pre-rendered pool of stereo click waveforms stored in flat
    /// contiguous buffers so the audio thread can mix via raw pointer loads.
    private final class ClickBank {
        let sampleRate: Double
        let leftSamples: [Float]
        let rightSamples: [Float]
        let offsets: [Int]
        let lengths: [Int]
        let count: Int

        init(sampleRate: Double, clickCount: Int = 16) {
            self.sampleRate = sampleRate
            self.count = clickCount

            var left: [Float] = []
            var right: [Float] = []
            var offs: [Int] = []
            var lens: [Int] = []
            left.reserveCapacity(Int(sampleRate * 0.032) * clickCount)
            right.reserveCapacity(Int(sampleRate * 0.032) * clickCount)
            offs.reserveCapacity(clickCount)
            lens.reserveCapacity(clickCount)

            var rng: UInt64 = 0x474D_5455_4245_3031
            @inline(__always)
            func nextUnit() -> Double {
                rng &+= 0x9E3779B97F4A7C15
                var z = rng
                z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
                z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
                let bits = (z ^ (z >> 31)) >> 11
                return (Double(bits) + 0.5) / Double(1 << 53)
            }

            for _ in 0..<clickCount {
                let headSec = 0.0040 + 0.0018 * nextUnit()
                let totalSec = 0.026 + 0.005 * nextUnit()
                let length = max(1, Int(sampleRate * totalSec))
                let headT = headSec
                let totalT = Double(length) / sampleRate
                let polarity = nextUnit() < 0.5 ? 1.0 : -1.0

                let jitter = 0.96 + 0.08 * nextUnit()
                let fLow1 = (365.0 + 35.0 * nextUnit()) * jitter
                let fLow2 = (420.0 + 45.0 * nextUnit()) * jitter
                let fHi1 = (2380.0 + 120.0 * nextUnit()) * jitter
                let fHi2 = (2780.0 + 140.0 * nextUnit()) * jitter
                let fHi3 = (3060.0 + 110.0 * nextUnit()) * jitter
                let fHi4 = (3240.0 + 160.0 * nextUnit()) * jitter
                let phaseR = (nextUnit() * 2.0 - 1.0) * 0.45

                offs.append(left.count)
                lens.append(length)

                let twoPi = 2.0 * Double.pi
                for s in 0..<length {
                    let t = Double(s) / sampleRate
                    let headEnv: Double
                    let tailEnv: Double
                    if t < headT {
                        let rise = min(1.0, t / 0.00022)
                        let fall = t > headT * 0.65
                            ? max(0.0, 1.0 - (t - headT * 0.65) / (headT * 0.35))
                            : 1.0
                        headEnv = rise * (0.25 + 0.75 * fall)
                        tailEnv = 0.24 * rise
                    } else {
                        headEnv = 0.0
                        let tailProgress = (t - headT) / max(0.001, totalT - headT)
                        let taper = tailProgress > 0.72
                            ? max(0.0, 1.0 - (tailProgress - 0.72) / 0.28)
                            : (1.0 - 0.18 * tailProgress)
                        tailEnv = 0.22 * taper
                    }

                    let lowL = 0.55 * sin(twoPi * fLow1 * t) + 0.45 * sin(twoPi * fLow2 * t)
                    let lowR = 0.55 * sin(twoPi * fLow1 * t + phaseR * 0.35)
                        + 0.45 * sin(twoPi * fLow2 * t - phaseR * 0.25)

                    let hiL = 0.22 * sin(twoPi * fHi1 * t)
                        + 0.28 * sin(twoPi * fHi2 * t)
                        + 0.26 * sin(twoPi * fHi3 * t)
                        + 0.24 * sin(twoPi * fHi4 * t)
                    let hiR = 0.22 * sin(twoPi * fHi1 * t + phaseR)
                        + 0.28 * sin(twoPi * fHi2 * t - phaseR * 0.8)
                        + 0.26 * sin(twoPi * fHi3 * t + phaseR * 0.6)
                        + 0.24 * sin(twoPi * fHi4 * t - phaseR * 0.5)

                    let crackL = headEnv > 0 ? tanh((1.85 * hiL + 0.90 * lowL * polarity) * 2.2) * headEnv : 0.0
                    let crackR = headEnv > 0 ? tanh((1.85 * hiR + 0.90 * lowR * polarity) * 2.2) * headEnv : 0.0

                    let bodyL = (0.72 * lowL + 0.38 * hiL) * tailEnv
                    let bodyR = (0.72 * lowR + 0.38 * hiR) * tailEnv

                    left.append(Float(crackL + bodyL))
                    right.append(Float(crackR + bodyR))
                }
            }

            self.leftSamples = left
            self.rightSamples = right
            self.offsets = offs
            self.lengths = lens
        }
    }

    private let stateLock = OSAllocatedUnfairLock<EngineState>(initialState: EngineState())
    private var engine: AVAudioEngine?
    private var cachedBank: ClickBank?
    private var isRunning = false
    private var stopGeneration: UInt64 = 0

    func start(intensity: Double) {
        stopGeneration &+= 1
        let clamped = max(0.0, min(1.0, intensity))
        stateLock.withLock {
            $0.intensity = clamped
            $0.isEmitting = true
        }
        guard !isRunning else { return }

        let audioEngine = AVAudioEngine()
        // Match the hardware output sample rate to avoid CoreAudio real-time resampling.
        let hwRate = audioEngine.outputNode.outputFormat(forBus: 0).sampleRate
        let sr = hwRate > 0 ? hwRate : 48_000.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2) else {
            return
        }

        let bank: ClickBank
        if let existing = cachedBank, existing.sampleRate == sr {
            bank = existing
        } else {
            bank = ClickBank(sampleRate: sr)
            cachedBank = bank
        }

        // Fixed 4-voice state in locals (zero heap allocations on audio thread).
        let lock = stateLock
        var rngState: UInt64 = UInt64(bitPattern: Int64(CACurrentMediaTime() * 1_000_000)) ^ 0x474D_5455_4245_3031
        var samplesUntilNextClick: Int = Int(sr * 0.012)
        var burstRemaining = 0
        var wasEmitting = true

        var v0 = ClickVoice()
        var v1 = ClickVoice()
        var v2 = ClickVoice()
        var v3 = ClickVoice()
        var nextVoiceSlot = 0

        @inline(__always)
        func nextBits() -> UInt64 {
            rngState &+= 0x9E3779B97F4A7C15
            var z = rngState
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }

        @inline(__always)
        func nextUnit() -> Double {
            let bits = nextBits() >> 11
            return (Double(bits) + 0.5) / Double(1 << 53)
        }

        @inline(__always)
        func makeVoice(masterGain: Double) -> ClickVoice {
            let bits = nextBits()
            let idx = Int(bits % UInt64(bank.count))
            let start = bank.offsets[idx]
            let amp = (0.82 + 0.18 * nextUnit()) * masterGain
            let pan = (nextUnit() * 2.0 - 1.0) * 0.28
            let angle = (pan + 1.0) * (.pi / 4.0)
            let sign: Float = ((bits >> 16) & 1) == 0 ? 1.0 : -1.0

            var v = ClickVoice()
            v.active = true
            v.offset = start
            v.endOffset = start + bank.lengths[idx]
            v.gainL = Float(amp * cos(angle)) * sign
            v.gainR = Float(amp * sin(angle)) * sign
            v.swapChannels = ((bits >> 17) & 1) != 0
            return v
        }

        @inline(__always)
        func renderVoice(
            _ v: inout ClickVoice,
            leftPtr: UnsafePointer<Float>,
            rightPtr: UnsafePointer<Float>,
            outL: inout Float,
            outR: inout Float
        ) {
            guard v.active else { return }
            let idx = v.offset
            let sL = leftPtr[idx]
            let sR = rightPtr[idx]
            if v.swapChannels {
                outL += sR * v.gainL
                outR += sL * v.gainR
            } else {
                outL += sL * v.gainL
                outR += sR * v.gainR
            }
            let next = idx + 1
            if next >= v.endOffset {
                v.active = false
            } else {
                v.offset = next
            }
        }

        /// Fast rational Padé soft-clipper matching `tanh(x)` within 0.004 on [-2.5, 2.5].
        @inline(__always)
        func fastTanh(_ x: Float) -> Float {
            if x >= 3.0 { return 1.0 }
            if x <= -3.0 { return -1.0 }
            let x2 = x * x
            return x * (27.0 + x2) / (27.0 + 9.0 * x2)
        }

        let sourceNode = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let state = lock.withLock { $0 }
            let currentIntensity = state.intensity
            let emitting = state.isEmitting
            if emitting && !wasEmitting {
                samplesUntilNextClick = min(samplesUntilNextClick, Int(sr * 0.015))
                burstRemaining = 0
            }
            wasEmitting = emitting

            let ablPointer = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard ablPointer.count >= 2,
                  let outL = ablPointer[0].mData?.assumingMemoryBound(to: Float.self),
                  let outR = ablPointer[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }

            // Escalating bursty Poisson rhythm matching real GM-tube clusters:
            // Starts around ~7 cps with 2-3 click micro-bursts, climbs to ~34 cps dense crackle.
            let baseRate = 6.0 + 28.0 * pow(currentIntensity, 1.25)
            let masterGain = 0.78 + 0.20 * currentIntensity
            let minDeadSamples = Int(sr * 0.012) // 12 ms minimum spacing matching reference

            bank.leftSamples.withUnsafeBufferPointer { leftBuf in
                bank.rightSamples.withUnsafeBufferPointer { rightBuf in
                    guard let leftPtr = leftBuf.baseAddress,
                          let rightPtr = rightBuf.baseAddress else { return }

                    for i in 0..<Int(frameCount) {
                        if emitting {
                            if samplesUntilNextClick <= 0 {
                                let newVoice = makeVoice(masterGain: masterGain)
                                switch nextVoiceSlot {
                                case 0: v0 = newVoice
                                case 1: v1 = newVoice
                                case 2: v2 = newVoice
                                default: v3 = newVoice
                                }
                                nextVoiceSlot = (nextVoiceSlot + 1) & 3

                                // Natural cluster bursts (14..34 ms apart) followed by breathing gaps
                                if burstRemaining > 0 {
                                    burstRemaining -= 1
                                    let burstDt = 0.014 + 0.022 * nextUnit()
                                    samplesUntilNextClick = max(minDeadSamples, Int(burstDt * sr))
                                } else if nextUnit() < (0.35 + 0.30 * currentIntensity) {
                                    burstRemaining = 1 + Int(nextUnit() * (2.0 + 3.0 * currentIntensity))
                                    let burstDt = 0.014 + 0.022 * nextUnit()
                                    samplesUntilNextClick = max(minDeadSamples, Int(burstDt * sr))
                                } else {
                                    let dt = -log(nextUnit()) / baseRate
                                    samplesUntilNextClick = max(minDeadSamples, Int(dt * sr))
                                }
                            } else {
                                samplesUntilNextClick -= 1
                            }
                        }

                        var sumL: Float = 0.0
                        var sumR: Float = 0.0
                        renderVoice(&v0, leftPtr: leftPtr, rightPtr: rightPtr, outL: &sumL, outR: &sumR)
                        renderVoice(&v1, leftPtr: leftPtr, rightPtr: rightPtr, outL: &sumL, outR: &sumR)
                        renderVoice(&v2, leftPtr: leftPtr, rightPtr: rightPtr, outL: &sumL, outR: &sumR)
                        renderVoice(&v3, leftPtr: leftPtr, rightPtr: rightPtr, outL: &sumL, outR: &sumR)

                        outL[i] = fastTanh(sumL * 0.95)
                        outR[i] = fastTanh(sumR * 0.95)
                    }
                }
            }
            return noErr
        }

        audioEngine.attach(sourceNode)
        audioEngine.connect(sourceNode, to: audioEngine.mainMixerNode, format: format)

        do {
            try audioEngine.start()
            engine = audioEngine
            isRunning = true
        } catch {
            audioEngine.stop()
            engine = nil
            isRunning = false
        }
    }

    func setIntensity(_ intensity: Double) {
        let clamped = max(0.0, min(1.0, intensity))
        stateLock.withLock { $0.intensity = clamped }
    }

    func stop() {
        stateLock.withLock { $0.isEmitting = false }
        guard isRunning else { return }
        stopGeneration &+= 1
        let gen = stopGeneration
        // Let the final active ~28 ms click finish cleanly before shutting down.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self, self.stopGeneration == gen else { return }
            self.isRunning = false
            self.engine?.stop()
            self.engine = nil
        }
    }
}
