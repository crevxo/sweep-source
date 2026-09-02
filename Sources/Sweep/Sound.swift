import Foundation
import AVFoundation

/// Sweep's two sounds, generated rather than shipped as files so they can be tuned by ear.
///
/// Both are built from a low fundamental with a couple of quiet harmonics above it and a slow
/// attack, which is what keeps them feeling like a soft swell rather than an alert beep. The
/// engine is started lazily on first use and left running, since spinning it up per sound
/// clips the beginning of the envelope.
@MainActor
enum Sound {

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "sweep.sound") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sweep.sound") }
    }

    private static let engine = AVAudioEngine()
    private static let player = AVAudioPlayerNode()
    private static var started = false

    private static let sampleRate: Double = 44_100

    /// Amplitude shape across the sound, guaranteed to start and end at exactly zero.
    ///
    /// The previous version ended on an exponential tail that was still audible when the
    /// buffer ran out, so every sound stopped on a hard step. A step in the waveform is a
    /// click, which is what made them sound cut off and buzzy.
    private static func envelope(at progress: Double) -> Double {
        // Raised cosine in, so there is no click at the start either.
        let attackLength = 0.08
        let attack = progress < attackLength
            ? (1 - cos(.pi * progress / attackLength)) / 2
            : 1

        // Natural decay through the body of the sound.
        let decay = exp(-2.6 * progress)

        // Forced fade across the tail so the last sample really is silence.
        let releaseStart = 0.55
        let release: Double
        if progress > releaseStart {
            let t = (progress - releaseStart) / (1 - releaseStart)
            release = (1 + cos(.pi * t)) / 2
        } else {
            release = 1
        }

        return attack * decay * release
    }

    /// A soft bloom as a scan begins.
    static func scanStart() {
        play(
            partials: [(261.63, 1.0), (392.00, 0.5), (523.25, 0.16)],
            duration: 0.9,
            glide: 1.03
        )
    }

    /// The same voice resolving into a major triad as a scan finishes.
    static func scanComplete() {
        play(
            partials: [(261.63, 0.9), (329.63, 0.7), (392.00, 0.55), (523.25, 0.2)],
            duration: 1.6
        )
    }

    /// A short descending pair for anything being removed, so it reads as putting something
    /// away rather than announcing it.
    static func removed() {
        play(
            partials: [(392.00, 0.9), (261.63, 0.7), (196.00, 0.3)],
            duration: 0.75,
            glide: 0.94
        )
    }

    // MARK: - Synthesis

    /// - partials: frequency in hertz paired with its share of the mix.
    /// - glide: how far the pitch drifts across the sound; 1.0 holds steady.
    private static func play(
        partials: [(frequency: Double, amplitude: Double)],
        duration: Double,
        glide: Double = 1.0
    ) {
        guard enabled else { return }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }

        if !started {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.outputVolume = 0.3
            guard (try? engine.start()) != nil else { return }
            player.play()
            started = true
        }

        let frames = AVAudioFrameCount(duration * sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let left = buffer.floatChannelData?[0],
              let right = buffer.floatChannelData?[1] else { return }
        buffer.frameLength = frames

        let total = Double(frames)
        for frame in 0..<Int(frames) {
            let time = Double(frame) / sampleRate
            let progress = Double(frame) / total

            var sample = 0.0
            for partial in partials {
                let frequency = partial.frequency * (1 + (glide - 1) * progress)
                sample += sin(2 * .pi * frequency * time) * partial.amplitude
            }
            sample /= partials.reduce(0) { $0 + $1.amplitude }

            let value = Float(sample * envelope(at: progress))
            left[frame] = value
            right[frame] = value * 0.95
        }

        player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
    }
}
