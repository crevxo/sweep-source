import Foundation
import AVFoundation

/// Sweep's interface sounds use slow, rounded swells instead of struck notes.
@MainActor
enum Sound {

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "sweep.sound") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sweep.sound") }
    }

    /// Every role Sweep plays a sound for. Each can point at a bundled Kenney file or fall
    /// back to the synthesized voice below.
    enum Role: String, CaseIterable {
        case scanStart, scanComplete, cleanComplete, removed, failed, click

        var label: String {
            switch self {
            case .scanStart:    return "Scan Start"
            case .scanComplete: return "Scan Complete"
            case .cleanComplete: return "Clean Complete"
            case .removed:      return "Removed"
            case .failed:       return "Failed"
            case .click:        return "Click"
            }
        }
    }

    private static func defaultsKey(for role: Role) -> String { "sweep.sound.\(role.rawValue)" }

    /// The bundled file name currently assigned to a role, or nil to use the synthesized voice.
    static func assignment(for role: Role) -> String? {
        UserDefaults.standard.string(forKey: defaultsKey(for: role))
    }

    static func setAssignment(_ file: String?, for role: Role) {
        if let file {
            UserDefaults.standard.set(file, forKey: defaultsKey(for: role))
        } else {
            UserDefaults.standard.removeObject(forKey: defaultsKey(for: role))
        }
    }

    /// Every bundled Kenney file, base name only, sorted. Used by the tester panel.
    static let libraryFiles: [String] = [
        "back_001", "back_002", "back_003", "back_004",
        "bong_001",
        "click_001", "click_002", "click_003", "click_004", "click_005",
        "close_001", "close_002", "close_003", "close_004",
        "confirmation_001", "confirmation_002", "confirmation_003", "confirmation_004",
        "drop_001", "drop_002", "drop_003", "drop_004",
        "error_001", "error_002", "error_003", "error_004", "error_005", "error_006", "error_007", "error_008",
        "glass_001", "glass_002", "glass_003", "glass_004", "glass_005", "glass_006",
        "glitch_001", "glitch_002", "glitch_003", "glitch_004",
        "maximize_001", "maximize_002", "maximize_003", "maximize_004", "maximize_005", "maximize_006", "maximize_007", "maximize_008", "maximize_009",
        "minimize_001", "minimize_002", "minimize_003", "minimize_004", "minimize_005", "minimize_006", "minimize_007", "minimize_008", "minimize_009",
        "open_001", "open_002", "open_003", "open_004",
        "pluck_001", "pluck_002",
        "question_001", "question_002", "question_003", "question_004",
        "scratch_001", "scratch_002", "scratch_003", "scratch_004", "scratch_005",
        "scroll_001", "scroll_002", "scroll_003", "scroll_004", "scroll_005",
        "select_001", "select_002", "select_003", "select_004", "select_005", "select_006", "select_007", "select_008",
        "switch_001", "switch_002", "switch_003", "switch_004", "switch_005", "switch_006", "switch_007",
        "tick_001", "tick_002", "tick_004",
        "toggle_001", "toggle_002", "toggle_003", "toggle_004"
    ]

    /// A small pool of players so two overlapping sounds do not cut each other off.
    private static var filePlayers: [AVAudioPlayer] = []

    /// Plays a bundled file directly, regardless of any role assignment. Used by the tester
    /// panel so auditioning a sound never depends on it being assigned anywhere.
    static func preview(_ file: String) {
        guard let url = Bundle.main.url(forResource: file, withExtension: "ogg"),
              let player = try? AVAudioPlayer(contentsOf: url) else { return }
        player.volume = 0.09
        filePlayers.removeAll { !$0.isPlaying }
        filePlayers.append(player)
        player.play()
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
        if let file = assignment(for: .scanStart) { preview(file); return }
        play([Voice(fundamental: 293.66, duration: 0.72, level: 0.34, attack: 0.22, air: 0.58)])
    }

    /// A single brighter note when the scan is ready to review.
    static func scanComplete() {
        guard enabled else { return }
        if let file = assignment(for: .scanComplete) { preview(file); return }
        play([Voice(fundamental: 392.00, duration: 0.88, level: 0.40, attack: 0.25, air: 0.64)])
    }

    /// The clearest cue in the set, still one rounded note.
    static func cleanComplete() {
        guard enabled else { return }
        if let file = assignment(for: .cleanComplete) { preview(file); return }
        play([Voice(fundamental: 440.00, duration: 1.05, level: 0.46, attack: 0.28, air: 0.66)])
    }

    /// The quietest of the set, for anything removed.
    static func removed() {
        guard enabled else { return }
        if let file = assignment(for: .removed) { preview(file); return }
        play([Voice(fundamental: 261.63, duration: 0.62, level: 0.28, attack: 0.20, air: 0.52)])
    }

    /// Low and dark, so a failure never sounds like a success.
    static func failed() {
        guard enabled else { return }
        if let file = assignment(for: .failed) { preview(file); return }
        play([Voice(fundamental: 196.00, duration: 0.78, level: 0.36, attack: 0.14, air: 0.38)])
    }

    /// A soft tap rather than a click: still short, but with the edge taken off the attack
    /// and the pitch brought well down.
    static func clickDown() {
        guard enabled else { return }
        if let file = assignment(for: .click) { preview(file); return }
        play([Voice(fundamental: 349.23, duration: 0.28, level: 0.16, attack: 0.28, air: 0.68)])
    }

    static func clickUp() {
        guard enabled else { return }
        if let file = assignment(for: .click) { preview(file); return }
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

    private static let engine = AVAudioEngine()
    private static let player = AVAudioPlayerNode()
    private static var started = false

    private static func play(_ voices: [Voice]) {
        guard enabled else { return }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }

        if !started {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.outputVolume = 0.07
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
