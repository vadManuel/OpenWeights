import AVFoundation
import OpenWeightsKit
import SwiftUI
import UIKit

/// What guided mode sounds and feels like. Each switch is independent.
enum CueSettings {
    static let sounds = "guide.sounds"
    static let voice = "guide.voice"
    static let haptics = "guide.haptics"
    static let speaker = "guide.speaker"
    static let flash = "guide.flash"
    static let voiceId = "guide.voiceId"

    static func register() {
        UserDefaults.standard.register(defaults: [sounds: true, voice: false, haptics: true, speaker: true, flash: false])
    }
}

/// Six tones, one meaning each. Rising means go, falling means rest.
enum Tone: CaseIterable {
    case go, rest, tenLeft, pip, switchSides, done

    /// (frequency Hz, seconds, gap after, square wave?)
    var notes: [(Double, Double, Double, Bool)] {
        switch self {
        case .go: [(659, 0.10, 0.03, false), (988, 0.32, 0, false)]
        case .rest: [(784, 0.12, 0.03, false), (523, 0.30, 0, false)]
        case .tenLeft: [(1047, 0.05, 0.10, false), (1047, 0.05, 0, false)]
        case .pip: [(880, 0.09, 0, false)]
        case .switchSides: [(1568, 0.04, 0.06, true), (1568, 0.04, 0, true)]
        case .done: [(523, 0.11, 0.02, false), (659, 0.11, 0.02, false), (784, 0.11, 0.02, false), (1047, 0.55, 0, false)]
        }
    }

    var duration: Double { notes.reduce(0) { $0 + $1.1 + $1.2 } }
}

/// The celebration's sounds, made like the gym's: a tick for a best, a plate's clank for an
/// everyday award, a bar dropped for gold, a deeper drop with a rumble for platinum and obsidian,
/// a heavy plate going on for a new rank.
enum ThudSound: CaseIterable {
    case tick, clank, slam, bigSlam, rankUp

    var duration: Double {
        switch self { case .tick: 0.08; case .clank: 0.7; case .slam: 1.0; case .bigSlam: 1.8; case .rankUp: 1.3 }
    }

    /// Samples at `rate`, peak around 0.3 (the cues' level).
    func render(rate: Double) -> [Float] {
        let n = Int(duration * rate)
        var out = [Double](repeating: 0, count: n)
        var rng = SeededRandom(seed: 11)
        func noise() -> Double { rng.next() * 2 - 1 }
        /// Inharmonic partials of struck iron: (Hz, level, decay s).
        func metal(_ partials: [(Double, Double, Double)], gain: Double) {
            for i in 0..<n {
                let t = Double(i) / rate
                let attack = min(1, t / 0.002)
                var v = 0.0
                for (f, a, d) in partials { v += a * exp(-t / d) * sin(2 * .pi * f * t) }
                out[i] += gain * attack * v
            }
        }
        /// A low knock whose pitch falls, like a weight landing on rubber.
        func thump(from f0: Double, to f1: Double, decay: Double, gain: Double) {
            var phase = 0.0
            for i in 0..<n {
                let t = Double(i) / rate
                let f = f1 + (f0 - f1) * exp(-t / 0.05)
                phase += 2 * .pi * f / rate
                out[i] += gain * min(1, t / 0.003) * exp(-t / decay) * sin(phase)
            }
        }
        /// Filtered noise: the hit's crack, or a rumble's tail.
        func hiss(decay: Double, gain: Double, smooth: Double) {
            var y = 0.0
            for i in 0..<n {
                let t = Double(i) / rate
                y += smooth * (noise() - y)
                out[i] += gain * exp(-t / decay) * y
            }
        }
        switch self {
        case .tick:
            hiss(decay: 0.006, gain: 0.9, smooth: 0.6)
            metal([(1900, 1, 0.02), (3100, 0.5, 0.012)], gain: 0.4)
        case .clank:
            hiss(decay: 0.004, gain: 0.8, smooth: 0.7)
            metal([(410, 1, 0.22), (1090, 0.65, 0.16), (2370, 0.4, 0.1), (3720, 0.25, 0.06)], gain: 0.5)
        case .slam:
            thump(from: 120, to: 52, decay: 0.24, gain: 1)
            hiss(decay: 0.03, gain: 0.7, smooth: 0.25)
            metal([(310, 1, 0.3), (830, 0.5, 0.2), (1910, 0.3, 0.12)], gain: 0.3)
        case .bigSlam:
            thump(from: 100, to: 38, decay: 0.42, gain: 1.1)
            hiss(decay: 0.06, gain: 0.8, smooth: 0.2)
            hiss(decay: 0.7, gain: 0.35, smooth: 0.02) // the floor rumbling on
            metal([(250, 1, 0.45), (690, 0.5, 0.3), (1630, 0.3, 0.18)], gain: 0.3)
        case .rankUp:
            thump(from: 110, to: 48, decay: 0.3, gain: 0.9)
            hiss(decay: 0.02, gain: 0.7, smooth: 0.4)
            metal([(220, 1, 0.5), (590, 0.7, 0.4), (1450, 0.45, 0.26), (2900, 0.25, 0.14)], gain: 0.55)
        }
        let peak = out.map(abs).max() ?? 1
        return out.map { Float($0 / max(peak, 1e-6) * 0.32) }
    }
}

/// Plays cues: tones over the user's music (which dips, never stops), speech, haptics.
@MainActor
final class CuePlayer: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = CuePlayer()

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    /// Plays silence while the app is in the background so iOS keeps it running and the
    /// real cues can play on time. Only while guided mode runs with sound or voice on.
    private let silence = AVAudioPlayerNode()
    private(set) var keepingAlive = false
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var buffers: [Tone: AVAudioPCMBuffer] = [:]
    private var thuds: [ThudSound: AVAudioPCMBuffer] = [:]
    /// A celebration is on screen: the session stays on (ambient) until it ends, so no slam
    /// waits for audio to switch on, which stalls the main thread right at the landing.
    private var celebrating = false
    private let synth = AVSpeechSynthesizer()
    private var releaseTask: Task<Void, Never>?
    private(set) var speaking = false
    /// The audio session is on (ducking the music): switching it on or off takes a moment
    /// and dips or restores the music, so it stays on through a run of cues.
    private var sessionOn = false
    private var engineReady = false

    /// The player if guided mode has made one: scene changes outside a workout don't create it.
    private(set) static var existing: CuePlayer?

    private var defaults: UserDefaults { .standard }
    var soundsOn: Bool { defaults.bool(forKey: CueSettings.sounds) }
    var voiceOn: Bool { defaults.bool(forKey: CueSettings.voice) }
    var hapticsOn: Bool { defaults.bool(forKey: CueSettings.haptics) }

    override init() {
        super.init()
        CueSettings.register()
        // Mixable before anything touches audio output: iOS's default category stops the
        // user's music the moment an engine is wired up (opening the app paused it).
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
        synth.delegate = self
        Self.existing = self
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
            // A route change stops the engine; start it again if the background needs it.
            Task { @MainActor in
                let p = CuePlayer.shared
                p.sessionOn = false // iOS reset audio: switch on again before the next cue
                guard p.keepingAlive else { return }
                p.keepingAlive = false
                p.keepAlive(true)
            }
        }
        for tone in Tone.allCases { buffers[tone] = render(tone) }
        setUpNotifications()
    }

    /// Wires up the engine the first time a cue needs it.
    private func prepareEngine() {
        guard !engineReady else { return }
        engineReady = true
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.attach(silence)
        engine.connect(silence, to: engine.mainMixerNode, format: format)
    }

    /// A countdown is about to start: switch the session on now (it takes a moment and dips
    /// the music), so "3, 2, 1" play on the beat. Seconds before "3", where a short wait
    /// doesn't show.
    func warmUp() {
        guard soundsOn, canPlayAudio, !keepingAlive, !sessionOn else { return }
        activate()
        if !engine.isRunning { try? engine.start() }
        release(after: 6) // nothing came: let the music back up
    }

    private func setUpNotifications() {
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in CuePlayer.shared.sessionOn = false }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
            // Headphones pulled out mid-sentence: stop talking rather than switch to the speaker.
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            Task { @MainActor in CuePlayer.shared.synth.stopSpeaking(at: .immediate) }
        }
    }

    /// Headphones of any kind, or the user allows the speaker.
    var canPlayAudio: Bool {
        let headphones: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .airPlay, .carAudio, .usbAudio]
        let onHeadphones = AVAudioSession.sharedInstance().currentRoute.outputs.contains { headphones.contains($0.portType) }
        return onHeadphones || defaults.bool(forKey: CueSettings.speaker)
    }

    func play(_ tone: Tone, say text: String? = nil) {
        // Countdown clicks never talk over the voice.
        if speaking && (tone == .pip || tone == .tenLeft) { haptic(tone); return }
        haptic(tone)
        let audio = canPlayAudio
        if soundsOn && audio, let buffer = buffers[tone] {
            activate()
            if !engine.isRunning { try? engine.start() }
            player.scheduleBuffer(buffer, at: nil, options: .interrupts)
            player.play()
            // Through a countdown the next pip is a second away: stay on until it's over.
            release(after: tone.duration + (tone == .pip || tone == .tenLeft ? 1.6 : 0.4))
        }
        if let text, voiceOn {
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: text)
            } else if audio {
                let delay = soundsOn ? tone.duration + 0.1 : 0
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(delay))
                    self.say(text)
                }
            }
        }
    }

    /// Makes the celebration's sounds off the main thread, so the first slam doesn't wait for one.
    func prepareThuds() async {
        guard thuds.count < ThudSound.allCases.count else { return }
        let rate = format.sampleRate
        let made = await Task.detached(priority: .utility) { ThudSound.allCases.map { ($0, $0.render(rate: rate)) } }.value
        for (sound, samples) in made where thuds[sound] == nil {
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), let data = buf.floatChannelData?[0] else { continue }
            buf.frameLength = AVAudioFrameCount(samples.count)
            for (i, v) in samples.enumerated() { data[i] = v }
            thuds[sound] = buf
        }
    }

    /// The celebration opened: switch audio on now, off the main thread, and keep it on.
    func beginCelebration() async {
        guard soundsOn, !keepingAlive, !celebrating else { return }
        celebrating = true
        releaseTask?.cancel()
        prepareEngine()
        nonisolated(unsafe) let engine = self.engine
        await Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try? session.setActive(true)
            if !engine.isRunning { try? engine.start() }
        }.value
        sessionOn = true
    }

    /// The celebration closed: audio off again, off the main thread.
    func endCelebration() {
        guard celebrating else { return }
        celebrating = false
        guard !keepingAlive else { return }
        sessionOn = false
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// A celebration sound: over the music, and silent when the ring switch is (unlike the
    /// workout's cues, which have to be heard). Follows the Sound setting.
    func play(_ sound: ThudSound) {
        guard soundsOn, !keepingAlive else { return }
        if thuds[sound] == nil {
            let samples = sound.render(rate: format.sampleRate)
            if let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), let data = buf.floatChannelData?[0] {
                buf.frameLength = AVAudioFrameCount(samples.count)
                for (i, v) in samples.enumerated() { data[i] = v }
                thuds[sound] = buf
            }
        }
        guard let buffer = thuds[sound] else { return }
        if celebrating {
            // Already on: just play.
            player.scheduleBuffer(buffer, at: nil, options: .interrupts)
            player.play()
            return
        }
        releaseTask?.cancel()
        prepareEngine()
        if !sessionOn {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try? session.setActive(true)
            sessionOn = true
        }
        if !engine.isRunning { try? engine.start() }
        player.scheduleBuffer(buffer, at: nil, options: .interrupts)
        player.play()
        release(after: sound.duration + 0.3)
    }

    func keepAlive(_ on: Bool) {
        guard on != keepingAlive else { return }
        keepingAlive = on
        if on {
            prepareEngine()
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? session.setActive(true)
            sessionOn = true
            if !engine.isRunning { try? engine.start() }
            if let quiet = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100) {
                quiet.frameLength = 44_100 // zeros
                silence.scheduleBuffer(quiet, at: nil, options: .loops)
                silence.play()
            }
        } else {
            silence.stop()
            release(after: 0.2)
        }
    }

    func say(_ text: String) {
        activate()
        synth.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        u.voice = Self.voice()
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        speaking = true
        synth.speak(u)
    }

    func preview() { say("Next: Romanian deadlift. 185 pounds, 8 reps.") }

    // MARK: Voices

    /// The chosen voice, else the best installed one for the user's language.
    static func voice() -> AVSpeechSynthesisVoice? {
        if let id = UserDefaults.standard.string(forKey: CueSettings.voiceId), let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        return voices().first ?? AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
    }

    /// Voices for the user's language, best quality first.
    static func voices() -> [AVSpeechSynthesisVoice] {
        let lang = String(AVSpeechSynthesisVoice.currentLanguageCode().prefix(2))
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(lang) && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { ($0.quality.rawValue, $0.name) > ($1.quality.rawValue, $1.name) }
    }

    static var hasNaturalVoice: Bool { voices().contains { $0.quality != .default } }

    // MARK: Plumbing

    private func haptic(_ tone: Tone) {
        guard hapticsOn else { return }
        switch tone {
        case .go: UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        case .rest: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .pip: UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        case .tenLeft, .switchSides:
            let g = UIImpactFeedbackGenerator(style: tone == .tenLeft ? .light : .medium)
            g.impactOccurred()
            Task { @MainActor in try? await Task.sleep(for: .milliseconds(140)); g.impactOccurred() }
        case .done: UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    /// Music keeps playing and dips under the cue. In the background, where the session
    /// stays open, it plays over the music instead (dipping needs the session to close).
    private func activate() {
        releaseTask?.cancel()
        prepareEngine()
        if keepingAlive || sessionOn {
            if !engine.isRunning { try? engine.start() }
            return
        }
        // Not warmed up (a cue with no countdown before it): switch on here, once.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers, .duckOthers])
        try? session.setActive(true)
        sessionOn = true
    }

    /// Lets the music come back up once nothing is playing.
    private func release(after seconds: Double) {
        releaseTask?.cancel()
        releaseTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, !self.speaking, !self.keepingAlive, !self.celebrating else { return }
            self.sessionOn = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func render(_ tone: Tone) -> AVAudioPCMBuffer? {
        let rate = format.sampleRate
        let frames = AVAudioFrameCount(tone.duration * rate + 1)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames), let data = buf.floatChannelData?[0] else { return nil }
        buf.frameLength = frames
        for i in 0..<Int(frames) { data[i] = 0 }
        var start = 0
        for (freq, length, gap, square) in tone.notes {
            let n = Int(length * rate)
            for i in 0..<n where start + i < Int(frames) {
                let t = Double(i) / rate
                let attack = min(1, t / 0.012)
                let env = attack * pow(0.0004, t / length) // quick rise, exponential fall
                let phase = sin(2 * .pi * freq * t)
                data[start + i] = Float((square ? (phase >= 0 ? 0.5 : -0.5) : phase) * env * 0.35)
            }
            start += Int((length + gap) * rate)
        }
        return buf
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.speaking = false; self.release(after: 0.3) }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.speaking = false; self.release(after: 0.3) }
    }
}
