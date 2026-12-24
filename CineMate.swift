import SwiftUI
import AppKit
import AVFoundation
import AVKit
import Speech

private let accent = Color(red: 0.66, green: 0.90, blue: 0.75)
private let appBackground = Color(red: 0.064, green: 0.075, blue: 0.082)

struct Exchange: Identifiable {
    let id = UUID()
    let question: String
    let timestamp: String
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

final class PlayerModel: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    let player = AVPlayer()
    private let synthesizer = AVSpeechSynthesizer()
    private var bridge: EngineBridge?
    private var timeObserver: Any?
    private var itemObservation: NSKeyValueObservation?
    private var playingObservation: NSKeyValueObservation?
    private var finishedObserver: NSObjectProtocol?
    private var sourceURL: URL?
    private var convertedURL: URL?
    private var conversion: Process?
    private var engineDuration: Double = 0
    private var generation = UUID()
    private var resumeAfterAnswer = false
    private var actionReceived = false
    private var heldTimestamp: Double?
    private var recognizer: SFSpeechRecognizer?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var audioEngine: AVAudioEngine?
    private var silenceTimer: Timer?
    private var lastTranscript = ""
    private var currentUtterance: AVSpeechUtterance?

    @Published var title = "Your next movie awaits"
    @Published var currentTime = 0.0
    @Published var duration = 0.0
    @Published var playing = false
    @Published var loaded = false
    @Published var preparing = false
    @Published var assistantReady = false
    @Published var providerConnected: Bool? = nil
    @Published private(set) var ai = AIConfiguration.current()
    @Published var settingsOpen = false
    @Published var busy = false
    @Published var listening = false
    @Published var speaking = false
    @Published var question = ""
    @Published var status = "Open a video to begin."
    @Published var error: String?
    @Published var exchanges: [Exchange] = []
    @Published var panelOpen = false
    @Published var autoResume = true
    @Published var speakAnswers = true
    @Published var volume = 0.85 { didSet { player.volume = Float(volume) } }
    @Published var subtitleLabel = "No video"
    @Published var isDragging = false
    @Published var hoverControls = true

    override init() {
        super.init()
        player.volume = Float(volume)
        synthesizer.delegate = self
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            guard let self else { return }
            if !self.isDragging && time.seconds.isFinite { self.currentTime = max(0, time.seconds) }
            if let duration = self.player.currentItem?.duration.seconds, duration.isFinite, duration > 0 { self.duration = duration }
        }
        playingObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            DispatchQueue.main.async { self?.playing = player.timeControlStatus == .playing }
        }
        finishedObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] _ in
            self?.playing = false
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let finishedObserver { NotificationCenter.default.removeObserver(finishedObserver) }
        conversion?.terminate()
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a local movie or episode"
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL) {
        generation = UUID()
        let ticket = generation
        stopListening(submit: false, restore: false)
        stopSpeech(restore: false)
        bridge?.onEvent = nil
        bridge = nil
        if let conversion, conversion.isRunning { conversion.terminate() }
        conversion = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let convertedURL { try? FileManager.default.removeItem(at: convertedURL) }
        convertedURL = nil
        sourceURL = url
        title = url.deletingPathExtension().lastPathComponent
        loaded = false; preparing = true; assistantReady = false; providerConnected = nil; busy = false
        exchanges = []; currentTime = 0; duration = 0; engineDuration = 0
        error = nil; status = "Preparing your movie…"; subtitleLabel = "Checking subtitles"
        resumeAfterAnswer = false; heldTimestamp = nil
        startEngine(url, ticket: ticket)
        let native = ["mp4", "mov", "m4v", "mp3", "m4a", "wav", "aiff"].contains(url.pathExtension.lowercased())
        if native { attach(url, ticket: ticket, allowConversion: true) }
        else { convert(url, ticket: ticket) }
    }

    private func startEngine(_ url: URL, ticket: UUID) {
        do {
            let newBridge = try EngineBridge()
            bridge = newBridge
            newBridge.onEvent = { [weak self, weak newBridge] message in
                guard let self, self.generation == ticket, self.bridge === newBridge else { return }
                self.handle(message)
            }
            newBridge.send(["type": "load", "path": url.path, "config": ai.message])
        } catch {
            self.error = error.localizedDescription
            status = "Movie intelligence unavailable"
        }
    }

    func configureAI(_ configuration: AIConfiguration) {
        ai = configuration
        providerConnected = nil
        assistantReady = false
        if let sourceURL {
            bridge?.onEvent = nil
            bridge = nil
            // Old answers remain visible, but the new provider begins its own conversation.
            for index in exchanges.indices { exchanges[index].spoiler = false }
            status = "Preparing " + ai.provider.title + "…"
            startEngine(sourceURL, ticket: generation)
        }
    }

    private func attach(_ url: URL, ticket: UUID, allowConversion: Bool) {
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        itemObservation = item.observe(\.status, options: [.initial, .new]) { [weak self, weak item] _, _ in
            DispatchQueue.main.async {
                guard let self, let item, self.generation == ticket else { return }
                switch item.status {
                case .readyToPlay:
                    self.loaded = true
                    self.preparing = false
                    self.player.play()
                case .failed:
                    if allowConversion, let original = self.sourceURL { self.convert(original, ticket: ticket) }
                    else {
                        self.preparing = false
                        self.error = item.error?.localizedDescription ?? "The video could not be opened."
                    }
                default: break
                }
            }
        }
    }

    private func convert(_ url: URL, ticket: UUID) {
        guard let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            preparing = false
            error = "FFmpeg is needed to open this file format. Install it with Homebrew (brew install ffmpeg)."
            return
        }
        status = "Preparing compatible playback…"
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("cinemate-" + UUID().uuidString + ".mp4")
        convertedURL = destination
        func launch(transcode: Bool) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: ffmpeg)
            proc.arguments = ["-nostdin", "-y", "-v", "error", "-i", url.path, "-map", "0:v:0", "-map", "0:a:0?", "-sn"] +
                (transcode ? ["-c:v", "h264_videotoolbox", "-b:v", "5000k", "-c:a", "aac"] : ["-c:v", "copy", "-c:a", "aac"]) +
                ["-movflags", "+faststart", destination.path]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            conversion = proc
            proc.terminationHandler = { [weak self] process in
                DispatchQueue.main.async {
                    guard let self, self.generation == ticket else { return }
                    if process.terminationStatus == 0 {
                        self.attach(destination, ticket: ticket, allowConversion: false)
                    } else if !transcode {
                        launch(transcode: true)
                    } else {
                        self.preparing = false
                        self.error = "Unable to prepare this video. Try an MP4 or MOV file."
                    }
                }
            }
            do { try proc.run() } catch { self.preparing = false; self.error = error.localizedDescription }
        }
        launch(transcode: false)
    }

    func togglePlayback() {
        guard loaded else { return }
        if busy || speaking || listening { resumeAfterAnswer = false; stopSpeech(restore: false) }
        if player.rate > 0 { player.pause() } else { player.play() }
    }

    func seek(_ time: Double) {
        guard loaded else { return }
        let target = max(0, min(duration > 0 ? duration : time, time))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = target
    }

    func ask(_ value: String? = nil) {
        let query = (value ?? question).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, loaded, !busy else { return }
        if listening { stopListening(submit: false, restore: false) }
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
            error = "The companion is still preparing, or FFmpeg is unavailable."
            restorePlayback(); return
        }
        if providerConnected == false {
            if ai.provider == .claudeCLI {
                error = "Claude Code needs a sign-in. Run claude auth login in Terminal, or choose another AI provider in settings."
            } else {
                error = "Configure the selected AI provider and model in AI settings."
            }
            restorePlayback(); return
        }
        error = nil
        if heldTimestamp == nil {
            heldTimestamp = player.currentTime().seconds
            resumeAfterAnswer = player.rate > 0
        }
        let timestamp = heldTimestamp ?? currentTime
        heldTimestamp = nil
        player.pause()
        busy = true; actionReceived = false; status = "Looking at the scene…"
        exchanges.append(Exchange(question: query, timestamp: formatTime(timestamp)))
        let length = engineDuration > 0 ? engineDuration : duration
        let position = length > 0 && timestamp.isFinite ? min(1, max(0, timestamp / length)) : 0
        bridge.send(["type": "ask", "question": query, "position": position, "state": "paused"])
    }

    private func handle(_ event: [String: Any]) {
        if let info = event["loaded"] as? [String: Any] {
            engineDuration = info["duration"] as? Double ?? 0
            assistantReady = true
            subtitleLabel = info["subtitles"] as? Bool == true ? "Subtitles indexed" : ai.vision ? "Scene frames only" : "No readable subtitles"
            status = "Ready to ask"
        }
        if let connected = event["auth"] as? Bool {
            providerConnected = connected
            if !connected { status = "AI setup needed" }
        }
        if event["scene"] != nil { status = "Understanding the scene…" }
        if let newStatus = event["status"] as? String { status = newStatus }
        if let text = event["text"] as? String, !exchanges.isEmpty, busy {
            exchanges[exchanges.count - 1].answer += text
            status = "Answering…"
        }
        if event["spoiler"] != nil, !exchanges.isEmpty {
            exchanges[exchanges.count - 1].spoiler = true
            resumeAfterAnswer = false
        }
        if let action = event["action"] as? [String: Any], let kind = action["type"] as? String {
            actionReceived = true
            resumeAfterAnswer = false
            if kind == "pause" { player.pause() }
            if kind == "play" { player.play() }
            if kind == "seek", let seconds = action["seconds"] as? Double { seek(seconds) }
        }
        if let message = event["error"] as? String {
            error = message; status = "Companion needs attention"
        }
        if event["closed"] != nil { assistantReady = false; error = "The companion engine has stopped."; finishAnswer() }
        if event["done"] != nil { finishAnswer() }
    }

    private func finishAnswer() {
        guard busy else { return }
        busy = false
        if error == nil { status = "Ready to ask" }
        if !speakAnswers { panelOpen = true }
        if let last = exchanges.last, !last.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, speakAnswers {
            if actionReceived && player.rate > 0 { restorePlayback(); return }
            let clean = last.answer.replacingOccurrences(of: #"\[([^\]]+)\]\(https?://[^)]+\)"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: "[*#]", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                let utterance = AVSpeechUtterance(string: clean)
                utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.94
                utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
                currentUtterance = utterance
                speaking = true; status = "Speaking"
                synthesizer.speak(utterance)
                return
            }
        }
        restorePlayback()
    }

    func stopSpeech(restore: Bool = true) {
        let wasSpeaking = speaking
        currentUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        speaking = false
        if wasSpeaking { status = "Ready to ask" }
        if restore { restorePlayback() }
    }

    private func restorePlayback() {
        if resumeAfterAnswer && autoResume { player.play() }
        resumeAfterAnswer = false; heldTimestamp = nil
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async {
            guard self.currentUtterance === utterance else { return }
            self.currentUtterance = nil
            self.speaking = false; self.status = "Ready to ask"
            self.restorePlayback()
        }
    }

    func microphone() {
        if listening { stopListening(submit: true); return }
        guard loaded, !busy else { return }
        let ticket = generation
        SFSpeechRecognizer.requestAuthorization { [weak self] authorization in
            DispatchQueue.main.async {
                guard let self, self.generation == ticket else { return }
                guard authorization == .authorized else {
                    self.error = "Enable Speech Recognition for CineMate in System Settings."; return
                }
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    DispatchQueue.main.async {
                        guard self.generation == ticket else { return }
                        if granted { self.startListening() }
                        else { self.error = "Enable microphone access for CineMate in System Settings." }
                    }
                }
            }
        }
    }

    private func startListening() {
        if speaking { stopSpeech(restore: false) }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            error = "Speech recognition is unavailable. You can type your question."; return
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
            heldTimestamp = player.currentTime().seconds
            resumeAfterAnswer = resumeAfterAnswer || player.rate > 0
        }
        player.pause(); error = nil; lastTranscript = ""; question = ""
        self.recognizer = recognizer
        audioEngine = engine; recognitionRequest = request; listening = true; status = "Listening…"
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, failure in
            DispatchQueue.main.async {
                guard let self, self.listening else { return }
                if let result {
                    self.lastTranscript = result.bestTranscription.formattedString
                    self.question = self.lastTranscript
                    self.silenceTimer?.invalidate()
                    self.silenceTimer = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: false) { [weak self] _ in
                        self?.stopListening(submit: true)
                    }
                    if result.isFinal { self.stopListening(submit: true) }
                } else if failure != nil {
                    self.stopListening(submit: !self.lastTranscript.isEmpty)
                }
            }
        }
    }

    func stopListening(submit: Bool, restore: Bool = true) {
        let wasListening = listening
        listening = false
        silenceTimer?.invalidate(); silenceTimer = nil
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine = nil
        recognitionRequest?.endAudio(); recognitionRequest = nil
        recognitionTask?.cancel(); recognitionTask = nil; recognizer = nil
        if submit && !lastTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { ask(lastTranscript) }
        else if wasListening { status = "Ready to ask"; if restore { restorePlayback() } }
        lastTranscript = ""
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "0:00" }
    let s = max(0, Int(seconds))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        view.layer = layer
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView.layer as? AVPlayerLayer)?.player = player
    }
}

struct IconButton: View {
    var symbol: String
    var label: String
    var active = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .foregroundStyle(active ? accent : .white.opacity(0.83))
                .frame(width: 36, height: 36)
                .background(active ? accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 11))
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

struct PlayerView: View {
    @StateObject private var model = PlayerModel()
    @State private var dragOver = false
    @FocusState private var questionFocused: Bool
    private var latest: Exchange? { model.exchanges.last }
    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                ZStack(alignment: .bottom) {
                    Color.black
                    if model.loaded { VideoSurface(player: model.player) }
                    else { emptyState }
                    if model.loaded {
                        VStack {
                            Spacer()
                            if model.busy || model.speaking || model.listening || (latest?.spoiler == true && !model.panelOpen) {
                                overlay
                                    .padding(.horizontal, 30).padding(.bottom, 28)
                            }
                        }
                        .animation(.easeInOut(duration: 0.2), value: model.busy)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .onDrop(of: [.fileURL], isTargeted: $dragOver) { providers in
                    guard let provider = providers.first else { return false }
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        if let url { DispatchQueue.main.async { model.open(url) } }
                    }
                    return true
                }
                controls
                composer
            }
            if model.panelOpen {
                Rectangle().fill(.white.opacity(0.09)).frame(width: 1)
                sidebar.frame(width: 320)
            }
        }
        .background(appBackground)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .frame(minWidth: 760, minHeight: 520)
        .onOpenURL { model.open($0) }
        .sheet(isPresented: $model.settingsOpen) {
            AISettingsView(configuration: model.ai, onSave: model.configureAI)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openMovie)) { _ in model.chooseFile() }
        .onReceive(NotificationCenter.default.publisher(for: .toggleMovie)) { _ in if !questionFocused { model.togglePlayback() } }
        .onReceive(NotificationCenter.default.publisher(for: .askMovie)) { _ in model.microphone() }
        .alert("CineMate", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK", role: .cancel) { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    private var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "sparkle").font(.system(size: 21, weight: .medium)).foregroundStyle(accent)
                Text("CineMate").font(.system(size: 18, weight: .semibold, design: .rounded))
            }
            Rectangle().fill(.white.opacity(0.12)).frame(width: 1, height: 23)
            Text(model.title).font(.system(size: 13, weight: .medium)).lineLimit(1).foregroundStyle(.secondary)
            Spacer()
            Button(action: { model.settingsOpen = true }) {
                HStack(spacing: 7) {
                    Circle().fill(model.assistantReady && model.providerConnected == true ? accent : Color.gray).frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.ai.provider.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                        Text(model.providerConnected == false ? "Setup needed" : model.ai.model.isEmpty ? "Choose model" : model.ai.model)
                            .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 132, alignment: .leading)
                    }
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
            }.buttonStyle(.plain).help("Choose AI provider and model").disabled(model.busy || model.speaking || model.listening)
            Button(action: model.chooseFile) {
                Label("Open file", systemImage: "folder").font(.system(size: 12, weight: .medium)).padding(.horizontal, 12).padding(.vertical, 9)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            }.buttonStyle(.plain)
            IconButton(symbol: "sidebar.right", label: "Conversation history", active: model.panelOpen) { withAnimation(.easeInOut(duration: 0.2)) { model.panelOpen.toggle() } }
        }.padding(.horizontal, 20).frame(height: 64)
    }

    private var emptyState: some View {
        ZStack {
            RadialGradient(colors: [Color(red: 0.14, green: 0.23, blue: 0.21), .black], center: .center, startRadius: 5, endRadius: 380)
            VStack(spacing: 15) {
                ZStack {
                    RoundedRectangle(cornerRadius: 30).stroke(accent.opacity(0.3), lineWidth: 1).frame(width: 98, height: 98).rotationEffect(.degrees(12))
                    RoundedRectangle(cornerRadius: 27).fill(accent.opacity(0.12)).frame(width: 84, height: 84)
                    Image(systemName: model.preparing ? "hourglass" : "play.rectangle.fill").font(.system(size: 36, weight: .light)).foregroundStyle(accent)
                }
                Text(model.preparing ? "Getting your movie ready" : "Movies, with more meaning.").font(.system(size: 33, weight: .medium, design: .rounded))
                    .multilineTextAlignment(.center)
                Text(model.preparing ? "Preparing playback and scene context." : "Watch, ask, and understand every moment.").font(.system(size: 15)).foregroundStyle(.white.opacity(0.55))
                if model.preparing { ProgressView().controlSize(.small).tint(accent) }
                else {
                    Button(action: model.chooseFile) {
                        Label("Choose a movie", systemImage: "folder").font(.system(size: 14, weight: .semibold)).foregroundStyle(.black)
                            .padding(.horizontal, 23).padding(.vertical, 13).background(accent, in: Capsule())
                    }.buttonStyle(.plain).padding(.top, 10)
                    Text("or drop a video here").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }.padding(30)
        }.overlay(dragOver ? accent.opacity(0.13) : .clear)
    }

    private var overlay: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(accent.opacity(0.14)).frame(width: 42, height: 42)
                if model.busy { ProgressView().controlSize(.small).tint(accent) }
                else { Image(systemName: model.listening ? "waveform" : "sparkle").font(.system(size: 21)).foregroundStyle(accent) }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(model.listening ? "Listening" : model.status).font(.system(size: 11, weight: .bold)).foregroundStyle(accent)
                Text(model.listening ? (model.question.isEmpty ? "Ask me about this scene…" : model.question) : (latest?.answer.isEmpty == false ? latest!.answer : latest?.question ?? "Looking at your movie…"))
                    .font(.system(size: 15, weight: .medium)).lineLimit(5).fixedSize(horizontal: false, vertical: true)
                if latest?.spoiler == true && !model.busy && !model.speaking {
                    Button("Reveal spoiler") { model.ask("Yes, tell me the spoiler") }.buttonStyle(.bordered)
                }
            }
            Spacer(minLength: 0)
            if model.speaking { IconButton(symbol: "stop.circle", label: "Stop speaking") { model.stopSpeech() } }
            if model.listening { IconButton(symbol: "checkmark.circle.fill", label: "Submit question") { model.stopListening(submit: true) } }
        }
        .padding(17).frame(maxWidth: 660)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(accent.opacity(0.21), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 20)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Text(formatTime(model.currentTime)).monospacedDigit().font(.system(size: 11)).foregroundStyle(.secondary)
                Slider(value: $model.currentTime, in: 0...max(model.duration, 1), onEditingChanged: { editing in
                    model.isDragging = editing
                    if !editing { model.seek(model.currentTime) }
                }).tint(accent).disabled(!model.loaded)
                Text(formatTime(model.duration)).monospacedDigit().font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack(spacing: 7) {
                IconButton(symbol: "gobackward.10", label: "Back 10 seconds") { model.seek(model.currentTime - 10) }
                Button(action: model.togglePlayback) {
                    Image(systemName: model.playing ? "pause.fill" : "play.fill").font(.system(size: 17, weight: .semibold))
                        .frame(width: 43, height: 43).foregroundStyle(.black).background(accent, in: Circle())
                }.buttonStyle(.plain).disabled(!model.loaded)
                IconButton(symbol: "goforward.10", label: "Forward 10 seconds") { model.seek(model.currentTime + 10) }
                Spacer()
                Text(model.subtitleLabel).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Image(systemName: model.volume == 0 ? "speaker.slash" : "speaker.wave.2").font(.system(size: 14)).foregroundStyle(.secondary)
                Slider(value: $model.volume, in: 0...1).tint(.white.opacity(0.65)).frame(width: 68)
                IconButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Full screen") { NSApp.keyWindow?.toggleFullScreen(nil) }
            }
        }.padding(.horizontal, 23).padding(.vertical, 12)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(accent).font(.system(size: 13))
                Text("Ask your movie").font(.system(size: 13, weight: .semibold))
                Spacer()
                Toggle("Speak answers", isOn: $model.speakAnswers).toggleStyle(.checkbox).font(.system(size: 11)).foregroundStyle(.secondary)
                Toggle("Auto-resume", isOn: $model.autoResume).toggleStyle(.checkbox).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                TextField("What just happened?", text: $model.question)
                    .textFieldStyle(.plain).font(.system(size: 14)).focused($questionFocused)
                    .onSubmit { model.ask() }.disabled(!model.loaded || model.busy)
                Spacer()
                if model.speaking { IconButton(symbol: "stop.fill", label: "Stop speaking") { model.stopSpeech() } }
                Button(action: { model.microphone() }) {
                    Image(systemName: model.listening ? "waveform" : "mic.fill").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(model.listening ? .black : accent).frame(width: 35, height: 35)
                        .background(model.listening ? accent : accent.opacity(0.1), in: Circle())
                }.buttonStyle(.plain).help("Ask aloud (⌘M)").disabled(!model.loaded || model.busy)
                Button(action: { model.ask() }) {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.black).frame(width: 35, height: 35).background(accent, in: Circle())
                }.buttonStyle(.plain).disabled(!model.loaded || model.busy || model.question.trimmingCharacters(in: .whitespaces).isEmpty).help("Send question")
            }.padding(9).padding(.leading, 8).background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.1)))
            HStack(spacing: 8) {
                ForEach(["What just happened?", "Who is this?", "Any hidden meaning?"], id: \.self) { prompt in
                    Button(prompt) { model.ask(prompt) }
                        .font(.system(size: 11, weight: .medium)).buttonStyle(.plain)
                        .padding(.vertical, 6).padding(.horizontal, 10)
                        .background(.white.opacity(0.055), in: Capsule()).foregroundStyle(.secondary)
                        .disabled(!model.assistantReady || model.busy)
                }
                Spacer()
                Text("Spoiler-safe").font(.system(size: 10, weight: .semibold)).foregroundStyle(accent)
            }
        }.padding(.horizontal, 23).padding(.vertical, 16)
            .background(Color.white.opacity(0.035))
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Conversation").font(.system(size: 19, weight: .semibold))
                    Text("Your scene-by-scene companion").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                IconButton(symbol: "xmark", label: "Close conversation") { model.panelOpen = false }
            }.padding(20)
            Divider().opacity(0.5)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if model.exchanges.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Image(systemName: "sparkle").font(.system(size: 28)).foregroundStyle(accent)
                                Text("Start with a question").font(.headline)
                                Text("Ask about characters, dialogue or the meaning behind a scene.").font(.system(size: 13)).foregroundStyle(.secondary)
                            }.padding(.top, 24)
                        }
                        ForEach(model.exchanges) { exchange in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(exchange.timestamp).font(.system(size: 10, weight: .semibold)).foregroundStyle(accent).monospacedDigit()
                                Text(exchange.question).font(.system(size: 14, weight: .semibold))
                                if !exchange.answer.isEmpty { Text(exchange.answer).font(.system(size: 13)).foregroundStyle(.white.opacity(0.76)).textSelection(.enabled) }
                                if exchange.spoiler && exchange.id == model.exchanges.last?.id {
                                    Button("Reveal spoiler") { model.ask("Yes, tell me the spoiler") }.buttonStyle(.bordered).disabled(model.busy || model.speaking)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                                .padding(13).background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 13))
                                .id(exchange.id)
                        }
                    }.padding(.horizontal, 16).padding(.bottom, 24)
                }.onChange(of: model.exchanges.count) { _, _ in
                    if let id = model.exchanges.last?.id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
                }
            }
            Spacer(minLength: 0)
            HStack { Image(systemName: "shield.lefthalf.filled").foregroundStyle(accent); Text("Answers respect your current scene.").font(.system(size: 11)).foregroundStyle(.secondary) }.padding(16)
        }.background(Color(red: 0.09, green: 0.10, blue: 0.11))
    }
}

extension Notification.Name {
    static let openMovie = Notification.Name("CineMate.open")
    static let toggleMovie = Notification.Name("CineMate.toggle")
    static let askMovie = Notification.Name("CineMate.ask")
}

@main struct CineMateApp: App {
    var body: some Scene {
        WindowGroup("CineMate") { PlayerView() }
            .defaultSize(width: 1180, height: 760)
            .windowStyle(.hiddenTitleBar)
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("Open Movie…") { NotificationCenter.default.post(name: .openMovie, object: nil) }.keyboardShortcut("o")
                }
                CommandMenu("Playback") {
                    Button("Play / Pause") { NotificationCenter.default.post(name: .toggleMovie, object: nil) }.keyboardShortcut(" ", modifiers: [])
                    Button("Ask by Voice") { NotificationCenter.default.post(name: .askMovie, object: nil) }.keyboardShortcut("m")
                }
            }
    }
}
