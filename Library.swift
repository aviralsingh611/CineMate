import AppKit
import Foundation

struct SceneNote: Codable, Equatable {
    let time: Double
    let question: String
    let answer: String
}

struct LibraryMovie: Codable, Identifiable, Equatable {
    var id: String { path }
    let path: String
    var title: String
    var duration: Double
    var position: Double
    var lastPlayed: Date
    var resolution: String
    var thumbnail: String?
    var notes: [SceneNote]

    var url: URL { URL(fileURLWithPath: path) }
    var progress: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }
    var canResume: Bool { position > 5 && position < duration - 5 }

    // An episode number is deliberately required before sharing conversation context.
    var episode: (series: String, season: Int, number: Int)? {
        let name = url.deletingPathExtension().lastPathComponent
        let pattern = #"(?i)^(.*?)[\s._-]+s(\d{1,3})[\s._-]*e(\d{1,4})(?:\D|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              let seriesRange = Range(match.range(at: 1), in: name),
              let seasonRange = Range(match.range(at: 2), in: name),
              let episodeRange = Range(match.range(at: 3), in: name),
              let season = Int(name[seasonRange]), let number = Int(name[episodeRange]) else { return nil }
        return (name[seriesRange].lowercased().replacingOccurrences(of: #"[\s._-]+"#, with: " ", options: .regularExpression), season, number)
    }
}

final class MovieLibrary: ObservableObject {
    @Published private(set) var movies: [LibraryMovie]
    private let storage = "cinemate.library.v2"
    private let artworkDirectory: URL
    private var removedPaths: Set<String> = []

    init() {
        if let data = UserDefaults.standard.data(forKey: storage),
           let saved = try? JSONDecoder().decode([LibraryMovie].self, from: data) {
            movies = saved
        } else { movies = [] }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        artworkDirectory = support.appendingPathComponent("CineMate/Artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
    }

    func beginPlayback(_ url: URL) { removedPaths.remove(url.path) }

    func movie(_ url: URL) -> LibraryMovie? { movies.first { $0.path == url.path } }

    func remember(_ url: URL, duration: Double, position: Double, resolution: String) {
        guard !removedPaths.contains(url.path) else { return }
        let old = movie(url)
        let entry = LibraryMovie(path: url.path, title: url.deletingPathExtension().lastPathComponent,
                                 duration: duration, position: position, lastPlayed: Date(), resolution: resolution,
                                 thumbnail: old?.thumbnail, notes: old?.notes ?? [])
        movies.removeAll { $0.path == url.path }
        movies.insert(entry, at: 0)
        if movies.count > 60 { movies = Array(movies.prefix(60)) }
        save()
        if entry.thumbnail == nil { makeArtwork(entry) }
    }

    func record(_ note: SceneNote, for url: URL) {
        guard let index = movies.firstIndex(where: { $0.path == url.path }) else { return }
        movies[index].notes.append(note)
        movies[index].notes = Array(movies[index].notes.suffix(10))
        save()
    }

    func memory(for url: URL) -> String {
        let candidate = LibraryMovie(path: url.path, title: "", duration: 0, position: 0, lastPlayed: Date(), resolution: "", thumbnail: nil, notes: [])
        guard let episode = candidate.episode else { return "" }
        return movies.filter { movie in
            guard let other = movie.episode, other.series == episode.series, movie.progress >= 0.90 else { return false }
            return other.season < episode.season || (other.season == episode.season && other.number < episode.number)
        }.prefix(4).flatMap { movie in
            movie.notes.suffix(4).map { "\(movie.title) at \(formatTime($0.time)) — Q: \($0.question)\nA: \($0.answer)" }
        }.joined(separator: "\n\n").prefix(8000).description
    }

    func remove(_ movie: LibraryMovie) {
        removedPaths.insert(movie.path)
        movies.removeAll { $0.id == movie.id }
        if let thumbnail = movie.thumbnail {
            let file = URL(fileURLWithPath: thumbnail).standardizedFileURL
            if file.deletingLastPathComponent() == artworkDirectory.standardizedFileURL {
                try? FileManager.default.removeItem(at: file)
            }
        }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(movies) { UserDefaults.standard.set(data, forKey: storage) }
    }

    private var generatingArtwork: Set<String> = []

    private func makeArtwork(_ movie: LibraryMovie) {
        guard !generatingArtwork.contains(movie.id),
              let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }
        generatingArtwork.insert(movie.id)
        let destination = artworkDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = ["-nostdin", "-y", "-v", "error", "-ss", String(min(max(movie.duration * 0.15, 0), 60)), "-i", movie.path,
                             "-frames:v", "1", "-vf", "scale=480:-2", "-q:v", "5", destination.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] task in
            DispatchQueue.main.async {
                guard let self else { return }
                self.generatingArtwork.remove(movie.id)
                guard task.terminationStatus == 0,
                      let index = self.movies.firstIndex(where: { $0.id == movie.id }),
                      FileManager.default.fileExists(atPath: destination.path) else { return }
                self.movies[index].thumbnail = destination.path
                self.save()
            }
        }
        do { try process.run() } catch { generatingArtwork.remove(movie.id) }
    }
}
