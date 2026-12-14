// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AVFoundation

/// `chrome.tts` for a context with no speech synthesis of its own, a service worker: spoken natively
@MainActor
final class ExtensionSpeech: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = ExtensionSpeech()

    private let synthesizer = AVSpeechSynthesizer()
    private var waiting: [ObjectIdentifier: CheckedContinuation<String, Never>] = [:]

    var isSpeaking: Bool { synthesizer.isSpeaking }

    static var voices: [[String: Any]] {
        AVSpeechSynthesisVoice.speechVoices().map {
            ["voiceName": $0.name, "lang": $0.language, "remote": false, "eventTypes": ["start", "end", "interrupted"]]
        }
    }

    override private init() {
        super.init()
        synthesizer.delegate = self
    }

    /// answers "end" once spoken, "interrupted" if cut short; rate, pitch and volume are Chrome's scales
    func speak(_ message: [String: Any]) async -> String {
        let utterance = AVSpeechUtterance(string: message["text"] as? String ?? "")
        if let name = message["voiceName"] as? String,
            let voice = AVSpeechSynthesisVoice.speechVoices().first(where: { $0.name == name })
        {
            utterance.voice = voice
        } else if let lang = message["lang"] as? String {
            utterance.voice = AVSpeechSynthesisVoice(language: lang)
        }
        if let rate = message["rate"] as? Double {
            utterance.rate = min(
                max(AVSpeechUtteranceDefaultSpeechRate * Float(rate), AVSpeechUtteranceMinimumSpeechRate),
                AVSpeechUtteranceMaximumSpeechRate)
        }
        if let pitch = message["pitch"] as? Double { utterance.pitchMultiplier = Float(min(max(pitch, 0.5), 2)) }
        if let volume = message["volume"] as? Double { utterance.volume = Float(min(max(volume, 0), 1)) }
        #if ARTEMIS_LAB
            if ExtensionLab.isRequested || SelfTest.isRequested { utterance.volume = 0 }
        #endif
        if message["enqueue"] as? Bool != true { stop() }
        return await withCheckedContinuation { done in
            waiting[ObjectIdentifier(utterance)] = done
            synthesizer.speak(utterance)
        }
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        for done in waiting.values { done.resume(returning: "interrupted") }
        waiting = [:]
    }

    func pause() { synthesizer.pauseSpeaking(at: .immediate) }

    func resume() { synthesizer.continueSpeaking() }

    private func finish(_ utterance: ObjectIdentifier, _ event: String) {
        waiting.removeValue(forKey: utterance)?.resume(returning: event)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let spoken = ObjectIdentifier(utterance)
        Task { @MainActor in finish(spoken, "end") }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let cut = ObjectIdentifier(utterance)
        Task { @MainActor in finish(cut, "interrupted") }
    }
}
