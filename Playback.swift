import AppKit
import SwiftUI
import OpenGL.GL3

struct MediaTrack: Identifiable, Equatable {
    let id: Int
    let type: String
    let title: String
    let selected: Bool
}

final class NativePlayback {
    private(set) var handle: OpaquePointer?
    private var timer: Timer?
    private var pendingPath: String?
    private var renderReady = false
    var onLoaded: (() -> Void)?
    var onUpdate: (() -> Void)?
    var onError: ((String) -> Void)?
    var onEnd: (() -> Void)?
    var volume: Float = 0.85 {
        didSet { set("volume", String(Double(volume) * 100)) }
    }

    init() {
        handle = cm_player_create()
        timer = Timer(timeInterval: 0.20, repeats: true) { [weak self] _ in self?.poll() }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        set("volume", String(Double(volume) * 100))
    }

    deinit {
        timer?.invalidate()
        cm_player_destroy(handle)
    }

    var position: Double { cm_number(handle, "time-pos") }
    var duration: Double { cm_number(handle, "duration") }
    var rate: Float { cm_flag(handle, "pause") == 0 && cm_flag(handle, "eof-reached") == 0 ? 1 : 0 }
    var speed: Double { cm_number(handle, "speed") }
    var videoWidth: Int { Int(cm_number(handle, "width")) }
    var videoHeight: Int { Int(cm_number(handle, "height")) }
    var codec: String { string("video-codec") ?? "" }
    var eof: Bool { cm_flag(handle, "eof-reached") != 0 }

    func rendererAttached() {
        renderReady = true
        if let pendingPath {
            self.pendingPath = nil
            performLoad(pendingPath)
        }
    }

    func load(_ url: URL) {
        guard handle != nil else { onError?("The playback engine could not initialize."); return }
        if renderReady { performLoad(url.path) }
        else { pendingPath = url.path }
    }

    private func performLoad(_ path: String) {
        cm_pause(handle, 1)
        if cm_load(handle, path) < 0 { onError?("Could not open the selected video.") }
    }

    func play() {
        if eof { seek(0) }
        cm_pause(handle, 0)
    }
    func pause() { cm_pause(handle, 1) }
    func stop() { pendingPath = nil; cm_stop(handle) }
    func seek(_ seconds: Double) { cm_seek(handle, max(0, seconds)) }
    func set(_ key: String, _ value: String) { cm_set(handle, key, value) }
    func addSubtitle(_ url: URL) { cm_add_subtitle(handle, url.path) }

    func string(_ property: String) -> String? {
        guard let value = cm_string(handle, property) else { return nil }
        defer { cm_free_string(value) }
        return String(cString: value)
    }

    var tracks: [MediaTrack] {
        let count = Int(cm_number(handle, "track-list/count"))
        guard count > 0, count < 1000 else { return [] }
        return (0..<count).compactMap { index in
            let prefix = "track-list/\(index)/"
            guard let type = string(prefix + "type"), type == "audio" || type == "sub" else { return nil }
            let id = Int(cm_number(handle, prefix + "id"))
            let title = string(prefix + "title")
            let language = string(prefix + "lang").flatMap { Locale.current.localizedString(forLanguageCode: $0) ?? $0 }
            let codec = string(prefix + "codec")?.uppercased()
            let label = [title, language, codec].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return MediaTrack(id: id, type: type, title: label.isEmpty ? "Track \(id)" : label,
                              selected: cm_flag(handle, prefix + "selected") != 0)
        }
    }

    private func poll() {
        let events = cm_events(handle)
        if events & 1 != 0 { onLoaded?() }
        if events & 2 != 0, let message = cm_last_error(handle) { onError?(String(cString: message)) }
        if events & 4 != 0 { onEnd?() }
        onUpdate?()
    }
}

final class MovieGLView: NSOpenGLView {
    private let player: NativePlayback
    private var renderer: OpaquePointer?
    private var renderTimer: Timer?
    private var lastSize = NSSize.zero

    init?(player: NativePlayback) {
        self.player = player
        let attributes: [NSOpenGLPixelFormatAttribute] = [
            UInt32(NSOpenGLPFAOpenGLProfile), UInt32(NSOpenGLProfileVersion3_2Core),
            UInt32(NSOpenGLPFAAccelerated), UInt32(NSOpenGLPFADoubleBuffer),
            UInt32(NSOpenGLPFAColorSize), 24, UInt32(NSOpenGLPFAAlphaSize), 8, 0
        ]
        let format = NSOpenGLPixelFormat(attributes: attributes)
        super.init(frame: .zero, pixelFormat: format)
        wantsBestResolutionOpenGLSurface = true
    }

    required init?(coder: NSCoder) { nil }

    override func prepareOpenGL() {
        super.prepareOpenGL()
        openGLContext?.makeCurrentContext()
        var swapInterval: GLint = 1
        openGLContext?.setValues(&swapInterval, for: .swapInterval)
        renderer = cm_renderer_create(player.handle)
        guard renderer != nil else {
            player.onError?("Could not create the video rendering surface.")
            return
        }
        player.rendererAttached()
        renderTimer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.renderIfNeeded() }
        if let renderTimer { RunLoop.main.add(renderTimer, forMode: .common) }
    }

    override func draw(_ dirtyRect: NSRect) { render(force: true) }

    private func renderIfNeeded() { render(force: false) }

    private func render(force: Bool) {
        guard let renderer, let context = openGLContext, window != nil else { return }
        context.makeCurrentContext()
        let size = convertToBacking(bounds).size
        let changed = size != lastSize
        let updated = cm_renderer_needs_frame(renderer) != 0
        guard force || changed || updated else { return }
        lastSize = size
        cm_renderer_draw(renderer, Int32(size.width), Int32(size.height))
        context.flushBuffer()
        cm_renderer_swap(renderer)
    }

    deinit {
        renderTimer?.invalidate()
        openGLContext?.makeCurrentContext()
        cm_renderer_destroy(renderer)
    }
}

struct VideoSurface: NSViewRepresentable {
    let player: NativePlayback
    func makeNSView(context: Context) -> NSView {
        if let view = MovieGLView(player: player) { return view }
        DispatchQueue.main.async { player.onError?("Unable to initialize the OpenGL video surface.") }
        return NSView()
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
