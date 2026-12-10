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
/// - Stereo micro-panning without extra room reverb so the dry GM-tube crack stays crisp.
private final class GeigerAudioEngine {
    private struct EngineState {
        var intensity: Double = 0.0
        var isEmitting: Bool = false
    }

    private struct ClickVoice {
        var active = false
        var sample = 0
        var length = 0
        var headLen = 0
        var amp = 0.0
        var polarity = 1.0
        var fLow1 = 388.0
        var fLow2 = 431.0
        var fHi1 = 2410.0
        var fHi2 = 2840.0
        var fHi3 = 3100.0
        var fHi4 = 3275.0
        var gainL = 0.707
        var gainR = 0.707
        var phaseR = 0.0
    }

    private let sampleRate: Double = 44_100
    private let stateLock = OSAllocatedUnfairLock<EngineState>(initialState: EngineState())
    private var engine: AVAudioEngine?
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
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            return
        }

        // Fixed 4-voice state in a tuple (zero heap allocations on audio thread).
        let lock = stateLock
        let sr = sampleRate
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
        func nextUnit() -> Double {
            rngState &+= 0x9E3779B97F4A7C15
            var z = rngState
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            let bits = (z ^ (z >> 31)) >> 11
            return (Double(bits) + 0.5) / Double(1 << 53)
        }

        @inline(__always)
        func makeVoice(masterGain: Double) -> ClickVoice {
            var v = ClickVoice()
            v.active = true
            v.sample = 0
            // 26..31 ms total click duration (4..6 ms head + ~22 ms hollow tail)
            let headSec = 0.0040 + 0.0018 * nextUnit()
            let totalSec = 0.026 + 0.005 * nextUnit()
            v.headLen = Int(sr * headSec)
            v.length = Int(sr * totalSec)
            v.amp = (0.82 + 0.18 * nextUnit()) * masterGain
            v.polarity = nextUnit() < 0.5 ? 1.0 : -1.0

            // Exact measured formant clusters: 345–470 Hz body + 2400–3400 Hz piezo crack
            let jitter = 0.96 + 0.08 * nextUnit()
            v.fLow1 = (365.0 + 35.0 * nextUnit()) * jitter
            v.fLow2 = (420.0 + 45.0 * nextUnit()) * jitter
            v.fHi1 = (2380.0 + 120.0 * nextUnit()) * jitter
            v.fHi2 = (2780.0 + 140.0 * nextUnit()) * jitter
            v.fHi3 = (3060.0 + 110.0 * nextUnit()) * jitter
            v.fHi4 = (3240.0 + 160.0 * nextUnit()) * jitter

            // Subtle stereo spread (±28%) + micro phase width for natural spatial presence
            let pan = (nextUnit() * 2.0 - 1.0) * 0.28
            let angle = (pan + 1.0) * (.pi / 4.0)
            v.gainL = cos(angle)
            v.gainR = sin(angle)
            v.phaseR = (nextUnit() * 2.0 - 1.0) * 0.45
            return v
        }

        @inline(__always)
        func renderVoice(_ v: inout ClickVoice, outL: inout Double, outR: inout Double) {
            guard v.active else { return }
            let t = Double(v.sample) / sr
            let headT = Double(v.headLen) / sr
            let totalT = Double(v.length) / sr

            // Two-stage envelope matching the reference recording:
            // - Head (0..headT): full-scale piezo crack (rapid 0.2 ms rise, hot plateau, sharp drop)
            // - Tail (headT..totalT): ~0.21-level hollow enclosure ring fading cleanly to 0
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
                // Steady ~0.21 body that tapers cleanly in the final 25% of the tail
                let taper = tailProgress > 0.72
                    ? max(0.0, 1.0 - (tailProgress - 0.72) / 0.28)
                    : (1.0 - 0.18 * tailProgress)
                tailEnv = 0.22 * taper
            }

            // Hollow low-mid casing resonance (388 / 431 Hz)
            let lowL = 0.55 * sin(2.0 * .pi * v.fLow1 * t) + 0.45 * sin(2.0 * .pi * v.fLow2 * t)
            let lowR = 0.55 * sin(2.0 * .pi * v.fLow1 * t + v.phaseR * 0.35)
                + 0.45 * sin(2.0 * .pi * v.fLow2 * t - v.phaseR * 0.25)

            // Dominant 2.4–3.4 kHz metallic piezo cluster
            let hiL = 0.22 * sin(2.0 * .pi * v.fHi1 * t)
                + 0.28 * sin(2.0 * .pi * v.fHi2 * t)
                + 0.26 * sin(2.0 * .pi * v.fHi3 * t)
                + 0.24 * sin(2.0 * .pi * v.fHi4 * t)
            let hiR = 0.22 * sin(2.0 * .pi * v.fHi1 * t + v.phaseR)
                + 0.28 * sin(2.0 * .pi * v.fHi2 * t - v.phaseR * 0.8)
                + 0.26 * sin(2.0 * .pi * v.fHi3 * t + v.phaseR * 0.6)
                + 0.24 * sin(2.0 * .pi * v.fHi4 * t - v.phaseR * 0.5)

            // Hard-driven head crack (high 3 kHz + 410 Hz punch, saturated to authentic piezo grit)
            let crackL = headEnv > 0 ? tanh((1.85 * hiL + 0.90 * lowL * v.polarity) * 2.2) * headEnv : 0.0
            let crackR = headEnv > 0 ? tanh((1.85 * hiR + 0.90 * lowR * v.polarity) * 2.2) * headEnv : 0.0

            // Hollow spatial tail (410 Hz body dominant + faint 3 kHz metallic shimmer)
            let bodyL = (0.72 * lowL + 0.38 * hiL) * tailEnv
            let bodyR = (0.72 * lowR + 0.38 * hiR) * tailEnv

            outL += (crackL + bodyL) * v.amp * v.gainL
            outR += (crackR + bodyR) * v.amp * v.gainR

            v.sample += 1
            if v.sample >= v.length {
                v.active = false
            }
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

                var sumL = 0.0
                var sumR = 0.0
                renderVoice(&v0, outL: &sumL, outR: &sumR)
                renderVoice(&v1, outL: &sumL, outR: &sumR)
                renderVoice(&v2, outL: &sumL, outR: &sumR)
                renderVoice(&v3, outL: &sumL, outR: &sumR)

                outL[i] = Float(tanh(sumL * 0.95))
                outR[i] = Float(tanh(sumR * 0.95))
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
