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

    /// A low swell that lifts slightly, for the moment a scan begins.
    static func scanStart() {
        play(
            partials: [(110, 1.0), (165, 0.42), (220, 0.2)],
            duration: 0.85,
            attack: 0.05,
            glide: 1.06
        )
    }

    /// The same voice resolving upward into a major triad, for a scan finishing.
    static func scanComplete() {
        play(
            partials: [(130.81, 0.9), (164.81, 0.6), (196.00, 0.45), (261.63, 0.22)],
            duration: 1.5,
            attack: 0.03,
            glide: 1.0
        )
    }

    // MARK: - Synthesis

    /// - partials: frequency in hertz paired with its share of the mix.
    /// - glide: how far the pitch drifts upward across the sound; 1.0 holds steady.
    private static func play(
        partials: [(frequency: Double, amplitude: Double)],
        duration: Double,
        attack: Double,
        glide: Double
    ) {
        guard enabled else { return }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }

        if !started {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.outputVolume = 0.34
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

            // Slow rise, long exponential tail. The tail is what makes it read as a swell.
            let rise = min(1, time / attack)
            let fall = exp(-3.2 * progress)
            let envelope = rise * fall

            var sample = 0.0
            for partial in partials {
                let frequency = partial.frequency * (1 + (glide - 1) * progress)
                sample += sin(2 * .pi * frequency * time) * partial.amplitude
            }
            sample /= Double(partials.count)

            // A touch of stereo width, so it sits around the listener rather than dead centre.
            let value = Float(sample * envelope)
            left[frame] = value
            right[frame] = value * 0.94
        }

        player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
    }
}
