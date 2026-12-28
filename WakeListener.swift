import AVFoundation
import Speech

/// Opt-in, on-device-only wake-phrase recognition. Never runs during a question or spoken answer.
final class WakeListener {
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var token = UUID()
    private var cooldownUntil = Date.distantPast
    var onWake: ((String) -> Void)?
    var running: Bool { engine != nil }

    func start() {
        guard !running, Date() >= cooldownUntil,
              SFSpeechRecognizer.authorizationStatus() == .authorized,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { return }
        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.contextualStrings = ["Hey CineMate", "CineMate"]
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return }
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
        do { engine.prepare(); try engine.start() }
        catch { node.removeTap(onBus: 0); cooldownUntil = Date().addingTimeInterval(3); return }
        self.engine = engine
        self.request = request
        self.recognizer = recognizer
        token = UUID()
        let ticket = token
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.token == ticket, self.running else { return }
                if let transcript = result?.bestTranscription.formattedString,
                   let range = transcript.range(of: #"(?i)\bhey[\s,]+cine[\s-]*mate\b"#, options: .regularExpression) {
                    // Start a new recognition session after the wake phrase so the movie
                    // pauses before capturing the viewer's actual question.
                    let remainder = String(transcript[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
                    self.stop()
                    self.onWake?(remainder)
                } else if error != nil || result?.isFinal == true {
                    self.stop()
                    self.cooldownUntil = Date().addingTimeInterval(1)
                }
            }
        }
    }

    func stop() {
        token = UUID()
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
        recognizer = nil
    }

    deinit { stop() }
}
