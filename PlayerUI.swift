import SwiftUI
import AppKit
import Combine

private let cream = Color(red: 0.86, green: 0.83, blue: 0.76)
private let panelColor = Color(red: 0.105, green: 0.105, blue: 0.115)

struct PlayerButton: View {
    let symbol: String
    let label: String
    var active = false
    var size: CGFloat = 16
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(active ? cream : .white.opacity(hover ? 1 : 0.82))
                .frame(width: 36, height: 32)
                .background(hover ? .white.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct MediaArtwork: View {
    let movie: LibraryMovie
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Rectangle().fill(Color(white: 0.13))
            if let path = movie.thumbnail, let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "film").font(.system(size: 30, weight: .ultraLight))
                    .foregroundStyle(.white.opacity(0.26)).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if movie.progress > 0 {
                GeometryReader { proxy in
                    Rectangle().fill(cream).frame(width: proxy.size.width * movie.progress, height: 3)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct LibraryView: View {
    @ObservedObject var library: MovieLibrary
    let open: (URL, Bool) -> Void
    let choose: () -> Void
    @State private var query = ""

    private var filtered: [LibraryMovie] {
        library.movies.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                Text("Library").font(.system(size: 28, weight: .semibold))
                Spacer()
                if !library.movies.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search movies", text: $query).textFieldStyle(.plain).frame(width: 150)
                    }.padding(8).background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 7))
                }
                Button(action: choose) { Label("Open Movie", systemImage: "plus") }
                    .buttonStyle(.bordered).controlSize(.large)
            }.padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 20)
            if library.movies.isEmpty {
                Spacer()
                VStack(spacing: 14) {
                    Image(systemName: "film.stack").font(.system(size: 42, weight: .ultraLight)).foregroundStyle(.white.opacity(0.52))
                    Text("Your movie library is empty").font(.system(size: 21, weight: .semibold))
                    Text("Open a video or drop a file into CineMate.").font(.system(size: 13)).foregroundStyle(.secondary)
                    Button(action: choose) {
                        Text("Open Movie…").font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.black).padding(.horizontal, 18).padding(.vertical, 10)
                            .background(cream, in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain)
                }.frame(maxWidth: .infinity).padding(28)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Text(query.isEmpty ? "Recently Played" : "Search Results")
                            .font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 205, maximum: 325), spacing: 20, alignment: .top)], alignment: .leading, spacing: 24) {
                            ForEach(filtered) { movie in
                                Button {
                                    open(movie.url, false)
                                } label: {
                                    VStack(alignment: .leading, spacing: 8) {
                                        MediaArtwork(movie: movie)
                                        Text(movie.title).font(.system(size: 13, weight: .medium)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                                        HStack(spacing: 6) {
                                            if movie.canResume { Text("\(formatTime(movie.position)) elapsed") }
                                            else { Text(formatTime(movie.duration)) }
                                            if !movie.resolution.isEmpty {
                                                Text("·")
                                                Text(movie.resolution)
                                            }
                                        }.font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                    .contextMenu {
                                        Button("Play from Beginning") { open(movie.url, true) }
                                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([movie.url]) }
                                        Divider()
                                        Button("Remove from Library") { library.remove(movie) }
                                    }
                            }
                        }
                    }.padding(.horizontal, 28).padding(.bottom, 28)
                }
                if filtered.isEmpty { Spacer() }
            }
        }.background(Color(white: 0.085))
    }
}

private struct VoiceWave: View {
    let animated: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 18.0, paused: !animated)) { context in
            HStack(spacing: 3) {
                ForEach(0..<7) { index in
                    let time = context.date.timeIntervalSinceReferenceDate
                    Capsule().fill(cream).frame(width: 3, height: animated ? 7 + 16 * abs(sin(time * 4.7 + Double(index) * 0.8)) : 7 + Double(index % 3) * 4)
                }
            }.frame(width: 33, height: 28)
        }
    }
}

struct PlayerView: View {
    @StateObject private var model = PlayerModel()
    @FocusState private var questionFocused: Bool
    @State private var controlsVisible = true
    @State private var pointerOverControls = false
    @State private var hideTask: DispatchWorkItem?
    @State private var dragOver = false
    @State private var fullScreen = false

    private var commandEvents: AnyPublisher<Notification, Never> {
        let names: [Notification.Name] = [.openMovie, .showLibrary, .toggleMovie, .seekForward, .seekBack, .askMovie, .showCompanion, .companionSettings]
        return Publishers.MergeMany(names.map { NotificationCenter.default.publisher(for: $0) }).eraseToAnyPublisher()
    }

    var body: some View {
        windowContent
            .onOpenURL { model.open($0) }
            .onChange(of: model.playing) { _, _ in revealControls() }
            .onChange(of: model.libraryOpen) { _, _ in revealControls() }
            .onChange(of: controlsVisible) { _, _ in updateSubtitlePosition() }
            .onChange(of: voiceActive) { _, _ in updateSubtitlePosition() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in fullScreen = true; revealControls() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in fullScreen = false; revealControls() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.savePlayback() }
            .onReceive(commandEvents, perform: handleCommand)
            .sheet(isPresented: $model.settingsOpen) { AISettingsView(configuration: model.ai, onSave: model.configureAI) }
            .alert("CineMate", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
                Button("OK", role: .cancel) { model.error = nil }
            } message: { Text(model.error ?? "") }
    }

    private func handleCommand(_ notification: Notification) {
        switch notification.name {
        case .openMovie: model.chooseFile()
        case .showLibrary: model.showLibrary()
        case .toggleMovie: if !questionFocused { model.togglePlayback(); revealControls() }
        case .seekForward: if !questionFocused { model.seek(model.currentTime + 10); revealControls() }
        case .seekBack: if !questionFocused { model.seek(model.currentTime - 10); revealControls() }
        case .askMovie: model.microphone(); revealControls()
        case .showCompanion: model.panelOpen = true; questionFocused = true; revealControls()
        case .companionSettings: if !model.busy && !model.speaking && !model.listening { model.settingsOpen = true }
        default: break
        }
    }

    private var windowContent: some View {
        HStack(spacing: 0) {
            stage
            if model.panelOpen {
                Divider()
                companionSidebar.frame(width: 325)
            }
        }
        .background(Color.black)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .frame(minWidth: 720, minHeight: 450)
    }

    private var stage: some View {
        ZStack {
            Color.black
            // The rendering surface remains mounted when the library or conversation is displayed.
            VideoSurface(player: model.player)
                .opacity(model.loaded && !model.libraryOpen ? 1 : 0.001)
                .accessibilityHidden(true)
            if model.libraryOpen {
                VStack(spacing: 0) {
                    libraryToolbar
                    LibraryView(library: model.library, open: { model.open($0, fromBeginning: $1) }, choose: model.chooseFile)
                }
            } else if model.preparing || !model.loaded {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large).tint(.white)
                    Text("Opening video…").font(.system(size: 13)).foregroundStyle(.secondary)
                }
            } else {
                playerStage
            }
            if dragOver {
                RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.65), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .padding(12).allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onContinuousHover { phase in if case .active = phase { revealControls() } }
        .onDrop(of: [.fileURL], isTargeted: $dragOver, perform: openDrop)
    }

    private func openDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            if let url { DispatchQueue.main.async { model.open(url) } }
        }
        return true
    }

    private var voiceActive: Bool {
        model.listening || model.busy || model.speaking || model.exchanges.last?.spoiler == true
    }

    private var playerStage: some View {
        ZStack {
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) { toggleFullScreen() }
                .onTapGesture { model.togglePlayback(); revealControls() }
            VStack(spacing: 0) {
                playerToolbar.onHover { hovering in pointerOverControls = hovering; revealControls() }
                Spacer(minLength: 0)
                if voiceActive { voiceOverlay.padding(.horizontal, 24).padding(.bottom, 14) }
                playerControls.onHover { hovering in pointerOverControls = hovering; revealControls() }
            }
            .opacity(controlsVisible || !model.playing || voiceActive ? 1 : 0)
            .allowsHitTesting(controlsVisible || !model.playing || voiceActive)
            .animation(.easeInOut(duration: 0.20), value: controlsVisible)
        }
    }

    private func revealControls() {
        controlsVisible = true
        hideTask?.cancel()
        updateSubtitlePosition()
        guard model.playing, !model.libraryOpen, !pointerOverControls else { return }
        let task = DispatchWorkItem {
            if model.playing && !model.isDragging && !pointerOverControls { controlsVisible = false }
        }
        hideTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.1, execute: task)
    }

    private func updateSubtitlePosition() {
        // Raise captions above the control bar and voice overlay while they're visible.
        let position = voiceActive ? "70" : controlsVisible || !model.playing ? "82" : "95"
        model.player.set("sub-pos", position)
    }

    private func toggleFullScreen() { NSApp.keyWindow?.toggleFullScreen(nil) }

    private var libraryToolbar: some View {
        HStack(spacing: 10) {
            Text("CineMate").font(.system(size: 15, weight: .semibold))
            Spacer()
            if model.loaded {
                Button("Now Playing") { model.backToPlayer() }.buttonStyle(.borderless)
            }
            PlayerButton(symbol: "sidebar.right", label: "Companion", active: model.panelOpen) { model.panelOpen.toggle() }
            PlayerButton(symbol: "gearshape", label: "Companion Settings") { model.settingsOpen = true }
        }.padding(.horizontal, 24).frame(height: 43).background(panelColor)
    }

    private var playerToolbar: some View {
        HStack(spacing: 14) {
            PlayerButton(symbol: "chevron.left", label: "Back to Library") { model.showLibrary() }
            VStack(alignment: .leading, spacing: 4) {
                Text(model.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if !model.resolution.isEmpty {
                    Text(model.resolution + "  ·  " + formatTime(model.duration))
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.62))
                }
            }
            Spacer()
            PlayerButton(symbol: "folder", label: "Open Movie") { model.chooseFile() }
            PlayerButton(symbol: "sidebar.right", label: "Conversation", active: model.panelOpen) { model.panelOpen.toggle() }
            PlayerButton(symbol: "gearshape", label: "Companion Settings") { model.settingsOpen = true }.disabled(model.busy || model.listening || model.speaking)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(LinearGradient(colors: [.black.opacity(0.80), .black.opacity(0.28), .clear], startPoint: .top, endPoint: .bottom))
    }

    private var voiceOverlay: some View {
        HStack(spacing: 13) {
            VoiceWave(animated: model.listening || model.speaking)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.listening ? "Listening" : model.speaking ? "Speaking" : model.busy ? model.status : "Spoiler").font(.system(size: 12, weight: .semibold))
                Text(model.listening ? (model.question.isEmpty ? "Ask about this scene" : model.question) : (model.exchanges.last?.answer.isEmpty == false ? model.exchanges.last!.answer : model.exchanges.last?.question ?? ""))
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.78)).lineLimit(2)
                if model.exchanges.last?.spoiler == true && !model.busy && !model.speaking {
                    Button("Reveal spoiler") { model.ask("Yes, tell me the spoiler") }.buttonStyle(.bordered)
                }
            }
            Spacer(minLength: 0)
            if model.listening {
                PlayerButton(symbol: "checkmark.circle", label: "Send question") { model.stopListening(submit: true) }
            } else if model.speaking || model.busy {
                PlayerButton(symbol: "mic.fill", label: "Interrupt and ask") { model.microphone() }
                PlayerButton(symbol: "stop.circle", label: "Stop speaking") { model.stopSpeech() }
            }
        }.frame(maxWidth: 570, alignment: .leading)
            .padding(.horizontal, 15).padding(.vertical, 12)
            .background(.black.opacity(0.83), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.15)))
    }

    private var playerControls: some View {
        VStack(spacing: 11) {
            HStack(spacing: 13) {
                Text(formatTime(model.currentTime)).frame(minWidth: 44, alignment: .leading)
                Slider(value: $model.currentTime, in: 0...max(1, model.duration), onEditingChanged: { editing in
                    model.isDragging = editing
                    if !editing { model.seek(model.currentTime); revealControls() }
                }).tint(cream)
                Text("-" + formatTime(max(0, model.duration - model.currentTime))).frame(minWidth: 48, alignment: .trailing)
            }.font(.system(size: 11, weight: .medium)).monospacedDigit()
             .foregroundStyle(.white.opacity(0.82))
            HStack(spacing: 8) {
                HStack(spacing: 3) {
                    PlayerButton(symbol: model.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", label: "Mute or unmute") { model.volume = model.volume > 0 ? 0 : 0.85 }
                    Slider(value: $model.volume, in: 0...1).tint(.white.opacity(0.80)).frame(width: 86)
                }.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 12) {
                    PlayerButton(symbol: "gobackward.10", label: "Back 10 seconds", size: 20) { model.seek(model.currentTime - 10) }
                    PlayerButton(symbol: model.playing ? "pause.fill" : "play.fill", label: model.playing ? "Pause" : "Play", size: 27) { model.togglePlayback() }
                    PlayerButton(symbol: "goforward.10", label: "Forward 10 seconds", size: 20) { model.seek(model.currentTime + 10) }
                }
                HStack(spacing: 2) {
                    Menu {
                        let audio = model.tracks.filter { $0.type == "audio" }
                        let subtitles = model.tracks.filter { $0.type == "sub" }
                        Section("Audio") {
                            if audio.isEmpty { Text("No audio tracks") }
                            ForEach(audio) { track in
                                Button { model.selectTrack(track) } label: { if track.selected { Label(track.title, systemImage: "checkmark") } else { Text(track.title) } }
                            }
                        }
                        Section("Subtitles") {
                            Button { model.disableSubtitles() } label: {
                                if !subtitles.contains(where: \.selected) { Label("Off", systemImage: "checkmark") } else { Text("Off") }
                            }
                            ForEach(subtitles) { track in
                                Button { model.selectTrack(track) } label: { if track.selected { Label(track.title, systemImage: "checkmark") } else { Text(track.title) } }
                            }
                            Divider()
                            Button("Open Subtitle File…") { model.openSubtitles() }
                        }
                    } label: { Image(systemName: "captions.bubble").font(.system(size: 17)).frame(width: 31, height: 30) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Audio and subtitles")
                    Menu {
                        ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { speed in
                            Button { model.speed = speed } label: {
                                if model.speed == speed { Label(String(format: "%g×", speed), systemImage: "checkmark") }
                                else { Text(String(format: "%g×", speed)) }
                            }
                        }
                    } label: { Text(String(format: "%g×", model.speed)).font(.system(size: 12, weight: .semibold)).frame(width: 32, height: 30) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Playback speed")
                    PlayerButton(symbol: model.listening ? "waveform" : "mic", label: "Ask by Voice (⇧⌘M)", active: model.listening || model.wakeEnabled) { model.microphone() }
                    PlayerButton(symbol: fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: "Full Screen") { toggleFullScreen() }
                }.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }.padding(.horizontal, 24).padding(.bottom, 18).padding(.top, 28)
         .background(LinearGradient(colors: [.clear, .black.opacity(0.72), .black.opacity(0.91)], startPoint: .top, endPoint: .bottom))
    }

    private var companionSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Companion").font(.system(size: 16, weight: .semibold))
                Spacer()
                Menu {
                    Toggle("Speak answers", isOn: $model.speakAnswers)
                    Toggle("Listening sound", isOn: $model.voiceCue)
                    Toggle("Resume after answers", isOn: $model.autoResume)
                    Toggle("Listen for “Hey CineMate”", isOn: $model.wakeEnabled)
                    Toggle("Remember earlier episodes", isOn: $model.episodeMemory).disabled(model.busy)
                    Divider()
                    Button("Model Settings…") { model.settingsOpen = true }.disabled(model.busy || model.speaking || model.listening)
                } label: { Image(systemName: "ellipsis.circle").font(.system(size: 17)) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Companion options")
                PlayerButton(symbol: "xmark", label: "Close Companion") { model.panelOpen = false }
            }.padding(.horizontal, 16).padding(.vertical, 12)
            HStack {
                Circle().fill(model.providerConnected == true ? Color.green.opacity(0.85) : .gray).frame(width: 6, height: 6)
                Text(model.ai.provider.title + " · " + model.ai.model).font(.system(size: 11)).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
            }.padding(.horizontal, 16).padding(.bottom, 13)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if model.exchanges.isEmpty {
                            Text(model.loaded ? "Ask a question about the current scene. Use the microphone or type below." : "Open a video to start a conversation.")
                                .font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 8)
                        }
                        ForEach(model.exchanges) { exchange in
                            VStack(alignment: .leading, spacing: 10) {
                                Button(exchange.timestamp) { model.seek(exchange.seconds) }
                                    .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(cream)
                                    .help("Return to this scene")
                                Text(exchange.question).font(.system(size: 14, weight: .semibold)).textSelection(.enabled)
                                Text(exchange.answer.isEmpty ? "Thinking…" : exchange.answer)
                                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.78)).textSelection(.enabled)
                                if exchange.spoiler && exchange.id == model.exchanges.last?.id {
                                    Button("Reveal spoiler") { model.ask("Yes, tell me the spoiler") }.buttonStyle(.bordered).disabled(model.busy)
                                }
                                Divider()
                            }.frame(maxWidth: .infinity, alignment: .leading).id(exchange.id)
                        }
                    }.padding(16)
                }.onChange(of: model.exchanges.last?.answer) { _, _ in
                    if let last = model.exchanges.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            Divider()
            HStack(spacing: 8) {
                TextField("Ask about this scene", text: $model.question)
                    .textFieldStyle(.plain).focused($questionFocused).onSubmit { model.ask() }.disabled(!model.loaded)
                PlayerButton(symbol: model.listening ? "waveform" : "mic", label: "Ask by Voice", active: model.listening) { model.microphone() }.disabled(!model.loaded)
                PlayerButton(symbol: "arrow.up.circle.fill", label: "Send", size: 20) { model.ask() }.disabled(!model.loaded || model.question.isEmpty)
            }.padding(10)
        }.background(panelColor)
    }
}

extension Notification.Name {
    static let openMovie = Notification.Name("CineMate.open")
    static let toggleMovie = Notification.Name("CineMate.toggle")
    static let askMovie = Notification.Name("CineMate.ask")
    static let showLibrary = Notification.Name("CineMate.library")
    static let seekForward = Notification.Name("CineMate.seekForward")
    static let seekBack = Notification.Name("CineMate.seekBack")
    static let showCompanion = Notification.Name("CineMate.companion")
    static let companionSettings = Notification.Name("CineMate.settings")
}

@main struct CineMateApp: App {
    private func notify(_ name: Notification.Name) { NotificationCenter.default.post(name: name, object: nil) }
    var body: some Scene {
        WindowGroup("CineMate") { PlayerView() }
            .defaultSize(width: 1160, height: 730)
            .windowStyle(.hiddenTitleBar)
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("Open Movie…") { notify(.openMovie) }.keyboardShortcut("o")
                    Button("Library") { notify(.showLibrary) }.keyboardShortcut("l")
                }
                CommandGroup(after: .appSettings) {
                    Button("Companion Settings…") { notify(.companionSettings) }.keyboardShortcut(",")
                }
                CommandMenu("Playback") {
                    Button("Play / Pause") { notify(.toggleMovie) }.keyboardShortcut(" ", modifiers: [])
                    Button("Back 10 Seconds") { notify(.seekBack) }.keyboardShortcut(.leftArrow, modifiers: [])
                    Button("Forward 10 Seconds") { notify(.seekForward) }.keyboardShortcut(.rightArrow, modifiers: [])
                }
                CommandMenu("Companion") {
                    Button("Ask by Voice") { notify(.askMovie) }.keyboardShortcut("m", modifiers: [.command, .shift])
                    Button("Show Conversation") { notify(.showCompanion) }.keyboardShortcut("k")
                }
            }
    }
}
