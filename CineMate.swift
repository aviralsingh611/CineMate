import SwiftUI
import AppKit
import AVFoundation
import Speech

struct Exchange: Identifiable {
    let id = UUID()
    let question: String
    let timestamp: String
    let seconds: Double
    var answer = ""
    var spoiler = false
}

final class EngineBridge {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var pending = Data()
    var onEvent: (([String: Any]) -> Void)?

    init() throws {
        guard let script = Bundle.main.resourceURL?.appendingPathComponent("backend/worker.py") else {
            throw NSError(domain: "CineMate", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing companion engine."])
        }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-B", "-u", script.path]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + NSHomeDirectory() + "/.local/bin:" + (env["PATH"] ?? "")
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.consume(data) }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.onEvent?(["closed": true]) }
        }
        try process.run()
    }

    private func consume(_ bytes: Data) {
        pending.append(bytes)
        while let newline = pending.firstIndex(of: 10) {
            let line = pending.prefix(upTo: newline)
            pending.removeSubrange(...newline)
            if let data = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] {
                onEvent?(data)
            }
        }
    }

    func send(_ message: [String: Any]) {
        guard process.isRunning, var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(10)
        try? input.fileHandleForWriting.write(contentsOf: data)
    }

    deinit {
        onEvent = nil
        output.fileHandleForReading.readabilityHandler = nil
        if process.isRunning {
            send(["type": "quit"])
            try? input.fileHandleForWriting.close()
        }
    }
}

final class PlayerModel: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    let player = NativePlayback()
    let library = MovieLibrary()
    private let synthesizer = AVSpeechSynthesizer()
    private let wakeListener = WakeListener()
    private var bridge: EngineBridge?
    private var sourceURL: URL?
    private var generation = UUID()
    private var engineDuration = 0.0
    private var resumePosition = 0.0
    private var lastSaved = Date.distantPast
    private var resumeAfterAnswer = false
    private var pendingPlayback: Bool?
    private var heldTimestamp: Double?
    private var pendingQuestion: String?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognizer: SFSpeechRecognizer?
    private var audioEngine: AVAudioEngine?
    private var silenceTimer: Timer?
    private var recognitionToken = UUID()
    private var lastTranscript = ""
    private var speechBuffer = ""
    private var queuedUtterances = Set<ObjectIdentifier>()
    private var speechSuppressed = false
    private var currentExchangeFailed = false
    private var micPermissionPending = false

    @Published var title = "CineMate"
    @Published var currentTime = 0.0
    @Published var duration = 0.0
    @Published var playing = false
    @Published var loaded = false
    @Published var preparing = false
    @Published var assistantReady = false
    @Published var providerConnected: Bool?
    @Published private(set) var ai = AIConfiguration.current()
    @Published var settingsOpen = false
    @Published var busy = false
    @Published var listening = false
    @Published var speaking = false
    @Published var question = ""
    @Published var status = "Ready"
    @Published var error: String?
    @Published var exchanges: [Exchange] = []
    @Published var panelOpen = false
    @Published var libraryOpen = true
    @Published var autoResume = UserDefaults.standard.object(forKey: "playback.autoResume") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoResume, forKey: "playback.autoResume") }
    }
    @Published var speakAnswers = UserDefaults.standard.object(forKey: "voice.speak") as? Bool ?? true {
        didSet { UserDefaults.standard.set(speakAnswers, forKey: "voice.speak"); if !speakAnswers { stopSpeech() } }
    }
    @Published var wakeEnabled = UserDefaults.standard.bool(forKey: "voice.wake") {
        didSet {
            UserDefaults.standard.set(wakeEnabled, forKey: "voice.wake")
            if wakeEnabled {
                authorizeMicrophone { [weak self] in
                    guard let self else { return }
                    guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else {
                        self.wakeEnabled = false
                        self.error = "The wake phrase requires on-device speech recognition, which is unavailable for your current language."
                        return
                    }
                    self.refreshWake()
                }
            }
            else { wakeListener.stop() }
        }
    }
    @Published var voiceCue = UserDefaults.standard.bool(forKey: "voice.cue") {
        didSet { UserDefaults.standard.set(voiceCue, forKey: "voice.cue") }
    }
    @Published var episodeMemory = UserDefaults.standard.object(forKey: "ai.episodeMemory") as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(episodeMemory, forKey: "ai.episodeMemory")
            if let sourceURL, !busy { restartEngine(sourceURL) }
        }
    }
    @Published var volume = UserDefaults.standard.object(forKey: "playback.volume") as? Double ?? 0.85 {
        didSet { player.volume = Float(volume); UserDefaults.standard.set(volume, forKey: "playback.volume") }
    }
    @Published var speed = 1.0 { didSet { player.set("speed", String(speed)) } }
    @Published var tracks: [MediaTrack] = []
    @Published var resolution = ""
    @Published var isDragging = false

    override init() {
        super.init()
        player.volume = Float(volume)
        synthesizer.delegate = self
        player.onLoaded = { [weak self] in
            guard let self else { return }
            self.loaded = true
            self.preparing = false
            self.libraryOpen = false
            self.duration = self.player.duration
            if self.resumePosition > 0 && self.resumePosition < self.duration - 5 { self.player.seek(self.resumePosition) }
            self.player.play()
            self.refreshPlayer()
            self.savePlayback()
        }
        player.onUpdate = { [weak self] in self?.refreshPlayer() }
        player.onError = { [weak self] message in
            self?.preparing = false
            if self?.loaded == false { self?.libraryOpen = true }
            self?.error = message
        }
        player.onEnd = { [weak self] in self?.savePlayback() }
        wakeListener.onWake = { [weak self] remainder in
            guard let self, self.loaded, self.wakeEnabled else { return }
            if remainder.split(separator: " ").count >= 2 { self.ask(remainder) }
            else { self.startListening() }
        }
    }

    private func refreshPlayer() {
        guard loaded else { return }
        let newTime = player.position
        if !isDragging && newTime.isFinite && abs(currentTime - newTime) > 0.1 { currentTime = newTime }
        let newDuration = player.duration
        if newDuration.isFinite && newDuration > 0 && abs(duration - newDuration) > 0.1 { duration = newDuration }
        let newPlaying = player.rate > 0
        if playing != newPlaying { playing = newPlaying }
        let newTracks = player.tracks
        if tracks != newTracks { tracks = newTracks }
        let height = player.videoHeight
        let width = player.videoWidth
        let info = width > 0 && height > 0 ? "\(width) × \(height)" : ""
        if resolution != info { resolution = info }
        if !libraryOpen && Date().timeIntervalSince(lastSaved) > 5 { savePlayback() }
        refreshWake()
    }

    func savePlayback() {
        guard loaded, let sourceURL, duration > 0 else { return }
        lastSaved = Date()
        library.remember(sourceURL, duration: duration, position: currentTime, resolution: resolution)
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Open a video"
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL, fromBeginning: Bool = false) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            error = "This video file is no longer available."; return
        }
        savePlayback()
        generation = UUID()
        wakeListener.stop()
        stopListening(submit: false, restore: false)
        stopSpeech(restore: false)
        bridge?.onEvent = nil
        bridge = nil
        player.pause()
        sourceURL = url
        library.beginPlayback(url)
        resumePosition = fromBeginning ? 0 : (library.movie(url)?.canResume == true ? library.movie(url)?.position ?? 0 : 0)
        title = url.deletingPathExtension().lastPathComponent
        loaded = false; preparing = true; assistantReady = false; providerConnected = nil; busy = false
        exchanges = []; currentTime = 0; duration = 0; engineDuration = 0; tracks = []; resolution = ""; question = ""
        error = nil; status = "Preparing…"; libraryOpen = false
        pendingQuestion = nil; resumeAfterAnswer = false; pendingPlayback = nil; heldTimestamp = nil
        restartEngine(url)
        player.load(url)
    }

    func showLibrary() {
        savePlayback()
        player.pause()
        wakeListener.stop()
        stopListening(submit: false, restore: false)
        stopSpeech(restore: false)
        resumeAfterAnswer = false; pendingPlayback = nil
        libraryOpen = true
    }

    func backToPlayer() { libraryOpen = false }

    private func restartEngine(_ url: URL) {
        bridge?.onEvent = nil
        bridge = nil
        assistantReady = false
        providerConnected = nil
        let ticket = generation
        do {
            let newBridge = try EngineBridge()
            bridge = newBridge
            newBridge.onEvent = { [weak self, weak newBridge] message in
                guard let self, self.generation == ticket, self.bridge === newBridge else { return }
                self.handle(message)
            }
            let memory = episodeMemory ? library.memory(for: url) : ""
            newBridge.send(["type": "load", "path": url.path, "config": ai.message, "memory": memory])
        } catch {
            status = "Companion unavailable"
            self.error = error.localizedDescription
        }
    }

    func configureAI(_ configuration: AIConfiguration) {
        ai = configuration
        if let sourceURL {
            for index in exchanges.indices { exchanges[index].spoiler = false }
            status = "Preparing companion…"
            restartEngine(sourceURL)
        }
    }

    func togglePlayback() {
        guard loaded, !libraryOpen else { return }
        resumeAfterAnswer = false; pendingPlayback = nil
        if listening { stopListening(submit: false, restore: false) }
        if speaking || busy { stopSpeech(restore: false) }
        if player.rate > 0 { player.pause() } else { player.play() }
        refreshPlayer()
    }

    func seek(_ time: Double) {
        guard loaded else { return }
        let target = max(0, min(duration > 0 ? duration : time, time))
        player.seek(target)
        currentTime = target
    }

    func selectTrack(_ track: MediaTrack) {
        player.set(track.type == "audio" ? "aid" : "sid", String(track.id))
        tracks = player.tracks
    }

    func disableSubtitles() { player.set("sid", "no"); tracks = player.tracks }

    func openSubtitles() {
        let panel = NSOpenPanel()
        panel.message = "Open a subtitle file"
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { player.addSubtitle(url) }
    }

    func ask(_ value: String? = nil) {
        let query = (value ?? question).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, loaded else { return }
        wakeListener.stop()
        if listening { stopListening(submit: false, restore: false) }
        if busy {
            stopSpeech(restore: false)
            pendingQuestion = query
            question = ""
            return
        }
        if speaking { stopSpeech(restore: false) }
        question = ""
        let lower = query.lowercased().trimmingCharacters(in: .punctuationCharacters)
        if ["pause", "pause the movie", "stop"].contains(lower) {
            player.pause(); resumeAfterAnswer = false; heldTimestamp = nil; return
        }
        if ["play", "resume", "continue", "play the movie"].contains(lower) {
            player.play(); resumeAfterAnswer = false; heldTimestamp = nil; return
        }
        guard assistantReady, let bridge else {
            error = "The companion is still preparing. Try again in a moment."
            restorePlayback(); return
        }
        if providerConnected == false {
            error = ai.provider == .claudeCLI
                ? "Sign in using claude auth login, or select another model in Companion Settings."
                : "Configure the selected provider and model in Companion Settings."
            restorePlayback(); return
        }
        error = nil
        if heldTimestamp == nil {
            heldTimestamp = player.position
            resumeAfterAnswer = resumeAfterAnswer || player.rate > 0
        }
        let timestamp = heldTimestamp ?? currentTime
        heldTimestamp = nil
        player.pause()
        busy = true
        speechSuppressed = false
        speechBuffer = ""
        currentExchangeFailed = false
        pendingPlayback = nil
        status = "Thinking…"
        exchanges.append(Exchange(question: query, timestamp: formatTime(timestamp), seconds: timestamp))
        let length = engineDuration > 0 ? engineDuration : duration
        let position = length > 0 && timestamp.isFinite ? min(1, max(0, timestamp / length)) : 0
        bridge.send(["type": "ask", "question": query, "position": position, "state": "paused"])
    }

    private func handle(_ event: [String: Any]) {
        if let info = event["loaded"] as? [String: Any] {
            engineDuration = info["duration"] as? Double ?? 0
            assistantReady = true
            status = "Ready"
        }
        if let connected = event["auth"] as? Bool {
            providerConnected = connected
            if !connected { status = "Set up companion" }
        }
        if event["scene"] != nil { status = "Thinking…" }
        if let newStatus = event["status"] as? String { status = newStatus }
        if let text = event["text"] as? String, !exchanges.isEmpty, busy {
            exchanges[exchanges.count - 1].answer += text
            if !speaking && !listening { status = "Answering…" }
            if speakAnswers && !speechSuppressed && pendingQuestion == nil {
                speechBuffer += text
                speakBuffered(flush: false)
            }
        }
        if event["spoiler"] != nil, !exchanges.isEmpty {
            exchanges[exchanges.count - 1].spoiler = true
            resumeAfterAnswer = false
        }
        if let action = event["action"] as? [String: Any], let kind = action["type"] as? String {
            resumeAfterAnswer = false
            if kind == "pause" { pendingPlayback = false; player.pause() }
            if kind == "play" { pendingPlayback = true }
            if kind == "seek", let seconds = action["seconds"] as? Double { seek(seconds) }
        }
        if let message = event["error"] as? String {
            error = message; status = "Companion unavailable"; currentExchangeFailed = true
        }
        if event["closed"] != nil { assistantReady = false; error = "The companion has stopped."; currentExchangeFailed = true; finishAnswer() }
        if event["done"] != nil { finishAnswer() }
    }

    private func speakBuffered(flush: Bool) {
        guard speakAnswers, !speechSuppressed else { speechBuffer = ""; return }
        while !speechBuffer.isEmpty {
            let boundary = speechBuffer.range(of: #"[.!?](?:["”']?)(?:\s+|$)"#, options: .regularExpression)
            let end = boundary?.upperBound ?? (flush ? speechBuffer.endIndex : nil)
            guard let end else { break }
            let part = String(speechBuffer[..<end])
            speechBuffer.removeSubrange(..<end)
            let clean = part.replacingOccurrences(of: #"\[([^\]]+)\]\(https?://[^)]+\)"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "[*#]", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty { continue }
            let utterance = AVSpeechUtterance(string: clean)
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.94
            let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "en-US" }
            utterance.voice = voices.first { $0.quality == .premium } ?? voices.first { $0.quality == .enhanced } ?? AVSpeechSynthesisVoice(language: "en-US")
            queuedUtterances.insert(ObjectIdentifier(utterance))
            speaking = true
            status = "Speaking"
            synthesizer.speak(utterance)
        }
    }

    private func finishAnswer() {
        guard busy else { return }
        busy = false
        if episodeMemory, !currentExchangeFailed, let sourceURL, let last = exchanges.last,
           !last.spoiler, exchanges.dropLast().last?.spoiler != true,
           !last.question.lowercased().contains("spoiler"), !last.answer.isEmpty {
            library.record(SceneNote(time: last.seconds, question: last.question, answer: last.answer), for: sourceURL)
        }
        if let pendingQuestion {
            self.pendingQuestion = nil
            stopSpeech(restore: false)
            ask(pendingQuestion)
            return
        }
        if !speakAnswers { panelOpen = true }
        if !listening { speakBuffered(flush: true) }
        if !speaking && !listening { status = error == nil ? "Ready" : status; restorePlayback() }
    }

    func stopSpeech(restore: Bool = true) {
        if busy { speechSuppressed = true }
        speechBuffer = ""
        queuedUtterances.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
        speaking = false
        if restore && !busy && !listening { restorePlayback() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async {
            guard self.queuedUtterances.remove(ObjectIdentifier(utterance)) != nil else { return }
            if self.queuedUtterances.isEmpty {
                self.speaking = false
                if !self.busy && !self.listening {
                    self.status = "Ready"
                    self.restorePlayback()
                }
            }
        }
    }

    private func restorePlayback() {
        if !libraryOpen {
            if let pendingPlayback { if pendingPlayback { player.play() } else { player.pause() } }
            else if resumeAfterAnswer && autoResume { player.play() }
        }
        pendingPlayback = nil; resumeAfterAnswer = false; heldTimestamp = nil
        refreshWake()
    }

    private func authorizeMicrophone(_ completion: @escaping () -> Void) {
        guard !micPermissionPending else { return }
        micPermissionPending = true
        let ticket = generation
        SFSpeechRecognizer.requestAuthorization { [weak self] authorization in
            DispatchQueue.main.async {
                guard let self else { return }
                guard authorization == .authorized else {
                    self.micPermissionPending = false; self.wakeEnabled = false
                    self.error = "Allow Speech Recognition in System Settings."; return
                }
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    DispatchQueue.main.async {
                        self.micPermissionPending = false
                        guard self.generation == ticket else { return }
                        if granted { completion() }
                        else {
                            self.wakeEnabled = false
                            self.error = "Allow microphone access in System Settings."
                        }
                    }
                }
            }
        }
    }

    private func refreshWake() {
        if wakeEnabled && loaded && !libraryOpen && !busy && !speaking && !listening && !micPermissionPending {
            wakeListener.start()
        } else { if wakeListener.running { wakeListener.stop() } }
    }

    func microphone() {
        if listening { stopListening(submit: true); return }
        guard loaded else { return }
        wakeListener.stop()
        if busy || speaking { stopSpeech(restore: false) }
        authorizeMicrophone { [weak self] in self?.startListening() }
    }

    private func startListening() {
        wakeListener.stop()
        guard !listening, loaded else { return }
        if busy || speaking { stopSpeech(restore: false) }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            error = "Speech recognition is unavailable. You can type a question."; return
        }
        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { error = "No microphone input is available."; return }
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
        do { engine.prepare(); try engine.start() }
        catch { node.removeTap(onBus: 0); self.error = error.localizedDescription; return }
        if heldTimestamp == nil {
            heldTimestamp = player.position
            resumeAfterAnswer = resumeAfterAnswer || player.rate > 0
        }
        player.pause(); error = nil; lastTranscript = ""; question = ""
        if voiceCue { NSSound(named: NSSound.Name("Tink"))?.play() }
        self.recognizer = recognizer
        audioEngine = engine; recognitionRequest = request; listening = true; status = "Listening"
        recognitionToken = UUID()
        let token = recognitionToken
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, failure in
            DispatchQueue.main.async {
                guard let self, self.listening, self.recognitionToken == token else { return }
                if let result {
                    self.lastTranscript = result.bestTranscription.formattedString
                    self.question = self.lastTranscript
                    self.silenceTimer?.invalidate()
                    self.silenceTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in self?.stopListening(submit: true) }
                    if result.isFinal { self.stopListening(submit: true) }
                } else if failure != nil {
                    self.stopListening(submit: !self.lastTranscript.isEmpty)
                }
            }
        }
    }

    func stopListening(submit: Bool, restore: Bool = true) {
        let wasListening = listening
        let transcript = lastTranscript
        recognitionToken = UUID()
        listening = false
        silenceTimer?.invalidate(); silenceTimer = nil
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine = nil
        recognitionRequest?.endAudio(); recognitionRequest = nil
        recognitionTask?.cancel(); recognitionTask = nil; recognizer = nil
        lastTranscript = ""
        if submit && !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { ask(transcript) }
        else if wasListening { status = "Ready"; if restore && !busy { restorePlayback() } }
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "0:00" }
    let s = max(0, Int(seconds))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}
