import Foundation
import AVFoundation

/// Sweep's interface sounds: slow swells rather than struck notes.
///
/// Measuring CleanMyMac's own sounds settled the shape. Theirs take 250-530 ms to reach full
/// volume, run for around two seconds, and sit on consonant partials with a spectral centre
/// near 420 Hz. Nothing is struck; the sound fades in, blooms, and falls away. Sweep uses the
/// same envelope with a little more air on top, so it reads brighter without turning shrill.
@MainActor
enum Sound {

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "sweep.sound") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sweep.sound") }
    }

    /// One struck note.
    struct Voice {
        var fundamental: Double
        var duration: Double
        /// Delay before this note sounds, for building two-note figures.
        var offset: Double = 0
        var level: Double = 1
        /// Share of the sound spent rising to full volume. Swells sit near a third; the
        /// clicks are near zero, which is what makes them read as taps rather than notes.
        var attack: Double = 0.34
        /// Lifts the upper partials. Higher is airier.
        var air: Double = 1
    }

    nonisolated static let sampleRate: Double = 44_100

    /// Almost a pure tone. A stack of loud harmonics sustaining together is what a reed
    /// instrument is, which is why the previous set sounded like a harmonica — it had a fifth
    /// and a twelfth at nearly half the strength of the fundamental. The reference sounds
    /// carry three partials at most, with everything above the octave barely present.
    nonisolated private static let partials: [(ratio: Double, level: Double, decay: Double)] = [
        (1.00, 1.00, 0.9),
        (2.00, 0.13, 1.6),
        (3.00, 0.035, 2.4)
    ]

    /// Two copies a hair apart in pitch beat slowly against each other. That slow shimmer is
    /// where warmth comes from in a soft pad, rather than from piling on harmonics.
    nonisolated private static let detune = 1.0022

    // MARK: - The sounds

    /// A light swell as a scan begins.
    static func scanStart() {
        play([Voice(fundamental: 440.00, duration: 2.0, air: 1.15)])
    }

    /// Two swells a fifth apart, the second arriving as the first peaks.
    static func scanComplete() {
        play([
            Voice(fundamental: 440.00, duration: 2.4, air: 1.2),
            Voice(fundamental: 659.25, duration: 2.6, offset: 0.32, level: 0.9, air: 1.2)
        ])
    }

    /// Warmer and rounder than the scan, for a clean finishing.
    static func cleanComplete() {
        play([
            Voice(fundamental: 329.63, duration: 2.2, attack: 0.42),
            Voice(fundamental: 493.88, duration: 2.4, offset: 0.26, level: 0.85, attack: 0.38)
        ])
    }

    /// Softer and lower still, for anything removed.
    static func removed() {
        play([Voice(fundamental: 329.63, duration: 1.8, level: 0.85)])
    }

    /// Low and dark, so a failure never sounds like a success.
    static func failed() {
        play([
            Voice(fundamental: 174.61, duration: 1.7, attack: 0.28, air: 0.55),
            Voice(fundamental: 138.59, duration: 1.9, offset: 0.18, level: 0.8, attack: 0.3, air: 0.5)
        ])
    }

    /// The press and release of a primary button. Almost no attack and very short, which is
    /// what separates a tick from a note.
    static func clickDown() {
        play([Voice(fundamental: 880.00, duration: 0.14, level: 0.5, attack: 0.03, air: 1.9)])
    }

    static func clickUp() {
        play([Voice(fundamental: 1174.66, duration: 0.13, level: 0.42, attack: 0.02, air: 2.1)])
    }

    // MARK: - Synthesis

    /// Renders the voices to raw samples. Pure and separate from playback so the exact
    /// waveform that ships can also be written to a file and listened to.
    nonisolated static func render(_ voices: [Voice]) -> [Float] {
        let span = voices.map { $0.offset + $0.duration }.max() ?? 0
        let count = Int(span * sampleRate)
        guard count > 0 else { return [] }
        var output = [Float](repeating: 0, count: count)

        for voice in voices {
            let startFrame = Int(voice.offset * sampleRate)
            let frames = Int(voice.duration * sampleRate)

            for frame in 0..<frames {
                let index = startFrame + frame
                guard index < count else { break }
                let time = Double(frame) / sampleRate
                let progress = Double(frame) / Double(frames)

                var sample = 0.0
                var total = 0.0
                for partial in partials {
                    let fade = exp(-partial.decay * time * 0.55)
                    let lift = partial.ratio > 1 ? pow(voice.air, log2(partial.ratio)) : 1
                    let level = partial.level * lift
                    let frequency = voice.fundamental * partial.ratio

                    // Paired detuned copies rather than extra harmonics.
                    sample += sin(2 * .pi * frequency * time) * level * fade * 0.5
                    sample += sin(2 * .pi * frequency * detune * time) * level * fade * 0.5
                    total += level
                }
                sample /= max(total, 0.0001)

                output[index] += Float(sample * voice.level * swell(progress, attack: voice.attack))
            }
        }

        // Keep the peak predictable regardless of how many voices overlap.
        let peak = output.map(abs).max() ?? 1
        if peak > 0 {
            for index in output.indices { output[index] *= Float(0.85 / Double(peak)) }
        }
        return output
    }

    /// The swell: a slow raised-cosine rise to a peak around a third of the way in, then a
    /// long fall to exactly zero. Both ends reach true silence, so the buffer never stops
    /// mid-wave — that step is what made the earlier version click.
    nonisolated private static func swell(_ progress: Double, attack: Double) -> Double {
        let peak = max(0.01, min(0.9, attack))
        if progress < peak {
            return (1 - cos(.pi * progress / peak)) / 2
        }
        let t = (progress - peak) / (1 - peak)
        // Cosine fall shaped a little steeper at the end so the tail does not linger.
        return pow((1 + cos(.pi * t)) / 2, 1.35)
    }

    // MARK: - Playback

    private static let engine = AVAudioEngine()
    private static let player = AVAudioPlayerNode()
    private static var started = false

    private static func play(_ voices: [Voice]) {
        guard enabled else { return }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }

        if !started {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.outputVolume = 0.28
            guard (try? engine.start()) != nil else { return }
            player.play()
            started = true
        }

        let samples = render(voices)
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let left = buffer.floatChannelData?[0],
              let right = buffer.floatChannelData?[1] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)

        for index in samples.indices {
            left[index] = samples[index]
            right[index] = samples[index] * 0.96
        }
        player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
    }
}
