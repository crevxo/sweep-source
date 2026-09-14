import Foundation
import AVFoundation

/// Sweep's interface sounds use slow, rounded swells instead of struck notes.
@MainActor
enum Sound {

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "sweep.sound") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sweep.sound") }
    }

    /// Sweep briefly shipped with a bundled sound pack and a picker for assigning files to
    /// each cue. Both are gone; this clears the preferences they left behind so nothing
    /// dead lingers in the user's defaults.
    static func discardRetiredPreferences() {
        for key in ["scanStart", "scanComplete", "cleanComplete", "removed", "failed", "click"] {
            UserDefaults.standard.removeObject(forKey: "sweep.sound.\(key)")
        }
    }

    /// One short tonal cue.
    struct Voice {
        var fundamental: Double
        var duration: Double
        var level: Double = 1
        /// Share of the sound spent rising to full volume.
        var attack: Double = 0.34
        /// Lifts the upper partials. Higher is airier.
        var air: Double = 1
    }

    struct Partial {
        var ratio: Double
        var level: Double
        var decay: Double
    }

    nonisolated static let sampleRate: Double = 44_100

    /// A fundamental with a faint octave. This remains one perceived note while avoiding the
    /// sterile sound of a mathematically pure sine wave.
    nonisolated private static let standardSpectrum: [Partial] = [
        Partial(ratio: 1.00, level: 1.00, decay: 0.82),
        Partial(ratio: 2.00, level: 0.045, decay: 1.9)
    ]

    /// A tiny detune keeps the note soft without creating a second audible pitch.
    nonisolated private static let detune = 1.0008

    // MARK: - The sounds

    /// Low and quiet so starting a scan does not demand attention.
    static func scanStart() {
        guard enabled else { return }
        play([Voice(fundamental: 293.66, duration: 0.72, level: 0.34, attack: 0.22, air: 0.58)])
    }

    /// A single brighter note when the scan is ready to review.
    static func scanComplete() {
        guard enabled else { return }
        play([Voice(fundamental: 392.00, duration: 0.88, level: 0.40, attack: 0.25, air: 0.64)])
    }

    /// The clearest cue in the set, still one rounded note.
    static func cleanComplete() {
        guard enabled else { return }
        play([Voice(fundamental: 440.00, duration: 1.05, level: 0.46, attack: 0.28, air: 0.66)])
    }

    /// The quietest of the set, for anything removed.
    static func removed() {
        guard enabled else { return }
        play([Voice(fundamental: 261.63, duration: 0.62, level: 0.28, attack: 0.20, air: 0.52)])
    }

    /// Low and dark, so a failure never sounds like a success.
    static func failed() {
        guard enabled else { return }
        play([Voice(fundamental: 196.00, duration: 0.78, level: 0.36, attack: 0.14, air: 0.38)])
    }

    /// A soft tap rather than a click: still short, but with the edge taken off the attack
    /// and the pitch brought well down.
    static func clickDown() {
        guard enabled else { return }
        play([Voice(fundamental: 349.23, duration: 0.28, level: 0.16, attack: 0.28, air: 0.68)])
    }

    static func clickUp() {
        guard enabled else { return }
        play([Voice(fundamental: 440.00, duration: 0.26, level: 0.13, attack: 0.26, air: 0.68)])
    }

    // MARK: - Synthesis

    /// Renders the voices to raw samples. Pure and separate from playback so the exact
    /// waveform that ships can also be written to a file and listened to.
    nonisolated static func render(_ voices: [Voice]) -> [Float] {
        let span = voices.map(\.duration).max() ?? 0
        let count = Int(span * sampleRate)
        guard count > 0 else { return [] }
        var output = [Float](repeating: 0, count: count)

        for voice in voices {
            let frames = Int(voice.duration * sampleRate)

            for frame in 0..<frames {
                let index = frame
                guard index < count else { break }
                let time = Double(frame) / sampleRate
                let progress = Double(frame) / Double(frames)

                var sample = 0.0
                var total = 0.0
                for partial in standardSpectrum {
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

        // Limit overlapping voices without turning every quiet cue back up to the same peak.
        let peak = output.map(abs).max() ?? 1
        if peak > 0.85 {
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

    /// Built when a sound is played and released once the last one has finished. Stopping the
    /// engine is not enough on its own: AVAudioEngine keeps its audio unit — and that unit's
    /// CoreAudio threads — alive for as long as the engine object exists, which for a static
    /// engine means forever. Sweep plays a note every few minutes at most, so it holds no
    /// audio graph at all in between.
    private static var engine: AVAudioEngine?
    private static var player: AVAudioPlayerNode?
    /// Sounds still queued. The graph is only worth releasing once every one has played.
    private static var inFlight = 0
    private static var teardown: DispatchWorkItem?

    private static var configurationObserver: NSObjectProtocol?
    /// Bumped every time the graph is discarded. Stopping a player fires the completion
    /// handlers of whatever it had queued, and those arrive after the counter was reset;
    /// without this they would drive it below zero against the next engine's sounds.
    private static var generation = 0

    /// A short grace period, so a burst of cues does not rebuild the graph between notes.
    private static func scheduleTeardown() {
        teardown?.cancel()
        let work = DispatchWorkItem {
            guard inFlight <= 0 else { return }
            discardGraph()
        }
        teardown = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    /// Releases the engine regardless of what is queued. Also used when macOS stops the
    /// engine itself: an output device change (AirPods connecting, headphones going in)
    /// stops and uninitializes it, and the buffers it was holding never report back. Waiting
    /// for them would leave the counter stuck above zero, the dead engine kept forever, and
    /// every later sound scheduled into it silently.
    private static func discardGraph() {
        teardown?.cancel()
        teardown = nil
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        configurationObserver = nil
        if let engine, let player {
            player.stop()
            engine.stop()
            engine.detach(player)
        }
        player = nil
        engine = nil
        inFlight = 0
        generation += 1
    }

    private static func play(_ voices: [Voice]) {
        guard enabled else { return }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }

        teardown?.cancel()

        // Not merely "does an engine exist": one macOS stopped behind our back is useless.
        if let engine, !engine.isRunning { discardGraph() }

        if engine == nil {
            let newEngine = AVAudioEngine()
            let newPlayer = AVAudioPlayerNode()
            newEngine.attach(newPlayer)
            newEngine.connect(newPlayer, to: newEngine.mainMixerNode, format: format)
            newEngine.mainMixerNode.outputVolume = 0.07
            guard (try? newEngine.start()) != nil else { return }
            newPlayer.play()
            engine = newEngine
            player = newPlayer
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: newEngine, queue: .main
            ) { _ in
                MainActor.assumeIsolated { discardGraph() }
            }
        }
        guard let player else { return }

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

        // The whole buffer is one short cue, so "consumed" is close enough to "finished"
        // that the grace period above covers the difference.
        inFlight += 1
        let owner = generation
        player.scheduleBuffer(buffer, at: nil, options: []) {
            Task { @MainActor in
                guard owner == generation else { return }
                inFlight -= 1
                if inFlight <= 0 { scheduleTeardown() }
            }
        }
    }
}
