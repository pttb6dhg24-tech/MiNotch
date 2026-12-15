import AppKit
import ImageIO

/// Una pista tal como la ve un canal (Música u otra app).
struct MediaTrack: Equatable {
    enum Source: Equatable {
        case music
        case app(bundleID: String)
    }

    var source: Source
    /// Identifica la pista para saber cuándo hay que recargar la carátula.
    var id: String
    var title: String
    var artist: String
    var isPlaying: Bool
}

enum MediaCommand {
    case playPause, next, previous
}

/// Motor multimedia: junta los dos canales, decide qué se muestra y lo publica en el modelo.
///
/// - Música: canal nativo y sin sondeo. Música anuncia cada cambio con la notificación
///   distribuida `com.apple.Music.playerInfo` (que ya trae título, artista y estado); se espera
///   0,15 s porque llegan dos avisos seguidos y el primero aún lleva el estado anterior. Solo se
///   le pregunta por AppleScript (carátula, estado inicial) si ya está abierta: nunca se lanza.
/// - Resto (YouTube en el navegador, Spotify, pódcast…): canal universal de solo lectura,
///   `UniversalNowPlaying`, que consulta cada 3 s con el notch cerrado y cada 1 s abierto.
@MainActor
final class MediaController {
    private static let musicNote = Notification.Name("com.apple.Music.playerInfo")
    private static let debounce: TimeInterval = 0.15

    private let model: NotchModel
    private let universal = UniversalNowPlaying()

    private var musicTrack: MediaTrack?
    private var externalTrack: MediaTrack?
    private var shown: MediaTrack?
    private var artwork: NSImage?

    private var pendingMusicInfo: [AnyHashable: Any]?
    private var musicWork: DispatchWorkItem?
    private var lastCommand = Date.distantPast
    private var observers: [NSObjectProtocol] = []

    init(model: NotchModel) {
        self.model = model
        model.mediaCommand = { [weak self] command in self?.send(command) }

        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Self.musicNote, object: nil, queue: .main
        ) { [weak self] note in
            let info = note.userInfo
            MainActor.assumeIsolated { self?.musicNotified(info) }
        })

        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == AppleMusic.bundleID else { return }
            MainActor.assumeIsolated {
                self?.musicTrack = nil
                self?.publish()
            }
        })
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshMusic() }
        })

        universal.onChange = { [weak self] track in
            self?.externalTrack = track
            self?.publish()
        }
        universal.start()
        refreshMusic()
    }

    func shutdown() {
        universal.stop()
    }

    /// Con el notch abierto se consulta más a menudo; cerrado se ahorra batería.
    func setPanelOpen(_ open: Bool) {
        universal.interval = open ? 1 : 3
    }

    // MARK: - Música

    private func musicNotified(_ info: [AnyHashable: Any]?) {
        pendingMusicInfo = info
        musicWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let info = self.pendingMusicInfo
            self.pendingMusicInfo = nil
            self.applyMusic(info)
        }
        musicWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounce, execute: work)
    }

    private func applyMusic(_ info: [AnyHashable: Any]?) {
        let state = info?["Player State"] as? String
        // Al cerrar Música llega "Stopped": no se le pregunta nada o se volvería a abrir.
        if state == "Stopped" || state == nil {
            musicTrack = nil
            publish()
            return
        }
        guard let title = info?["Name"] as? String, !title.isEmpty else {
            refreshMusic() // emisoras y algunos casos raros no traen el nombre
            return
        }
        let id = (info?["PersistentID"]).map { "\($0)" } ?? title
        musicTrack = MediaTrack(
            source: .music, id: "music:\(id)", title: title,
            artist: info?["Artist"] as? String ?? "",
            isPlaying: state == "Playing"
        )
        publish()
    }

    private func refreshMusic() {
        AppleMusic.fetchTrack { [weak self] track in
            guard let self else { return }
            self.musicTrack = track
            self.publish()
        }
    }

    // MARK: - Qué se muestra

    /// Manda la otra app cuando el sistema la da como «lo que suena», salvo que esté en pausa
    /// y Música esté sonando.
    private func publish() {
        let next: MediaTrack?
        if let external = externalTrack, !(musicTrack?.isPlaying == true && !external.isPlaying) {
            next = external
        } else {
            next = musicTrack
        }

        let trackChanged = next?.id != shown?.id
        if trackChanged { artwork = nil }
        shown = next
        model.nowPlaying = next.map {
            NowPlaying(title: $0.title, artist: displayArtist(for: $0), artwork: artwork, isPlaying: $0.isPlaying)
        }
        if trackChanged, let next { loadArtwork(for: next, retries: 3) }
    }

    private func displayArtist(for track: MediaTrack) -> String {
        guard track.artist.isEmpty, case .app(let bundleID) = track.source else { return track.artist }
        return Self.appName(for: bundleID)
    }

    /// La carátula suele publicarse un poco después que el título: se reintenta unas veces.
    private func loadArtwork(for track: MediaTrack, retries: Int) {
        let completion: (NSImage?) -> Void = { [weak self] image in
            guard let self, self.shown?.id == track.id else { return }
            if let image {
                self.artwork = image
                self.model.nowPlaying?.artwork = image
            } else if retries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    self?.loadArtwork(for: track, retries: retries - 1)
                }
            }
        }
        switch track.source {
        case .music: AppleMusic.fetchArtwork(completion)
        case .app: UniversalNowPlaying.fetchArtwork(completion)
        }
    }

    // MARK: - Órdenes

    private func send(_ command: MediaCommand) {
        guard let track = shown else { return }
        // Dos órdenes seguidas por un doble clic accidental se anularían entre sí.
        let now = Date()
        guard now.timeIntervalSince(lastCommand) > 0.25 else { return }
        lastCommand = now

        if command == .playPause {
            // La interfaz responde al instante; el canal confirma después.
            model.nowPlaying?.isPlaying.toggle()
            shown?.isPlaying.toggle()
        }
        switch track.source {
        case .music: AppleMusic.send(command)
        case .app: UniversalNowPlaying.send(command)
        }
    }

    // MARK: - Utilidades

    static func appName(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return "" }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// Decodifica y reduce la imagen fuera del hilo principal: pintarla luego no cuesta nada.
    nonisolated static func thumbnail(from data: Data, maxPixels: Int = 132) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

// MARK: - Música (AppleScript)

/// Capa fina de AppleScript sobre Música. Todo corre en una cola serie en segundo plano y
/// nada se ejecuta si Música está cerrada, para no abrirla por accidente.
enum AppleMusic {
    static let bundleID = "com.apple.Music"
    private static let queue = DispatchQueue(label: "local.minotch.music", qos: .userInitiated)

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    static func fetchTrack(_ completion: @escaping @MainActor (MediaTrack?) -> Void) {
        guard isRunning else { Task { @MainActor in completion(nil) }; return }
        queue.async {
            // Prefijos en las variables: dentro de `tell Music` hay nombres reservados.
            let result = execute("""
                set pState to player state as text
                try
                    set t to current track
                    return {pState, name of t, artist of t, persistent ID of t}
                on error
                    return {pState}
                end try
                """)
            var track: MediaTrack?
            if let result, result.numberOfItems >= 4,
               let state = result.atIndex(1)?.stringValue, state != "stopped",
               let title = result.atIndex(2)?.stringValue, !title.isEmpty {
                track = MediaTrack(
                    source: .music,
                    id: "music:\(result.atIndex(4)?.stringValue ?? title)",
                    title: title,
                    artist: result.atIndex(3)?.stringValue ?? "",
                    isPlaying: state == "playing"
                )
            }
            Task { @MainActor in completion(track) }
        }
    }

    static func fetchArtwork(_ completion: @escaping @MainActor (NSImage?) -> Void) {
        guard isRunning else { Task { @MainActor in completion(nil) }; return }
        queue.async {
            var image: NSImage?
            if let data = execute("return raw data of artwork 1 of current track")?.data, !data.isEmpty {
                image = MediaController.thumbnail(from: data)
            }
            Task { @MainActor in completion(image) }
        }
    }

    static func send(_ command: MediaCommand) {
        guard isRunning else { return }
        let verb: String
        switch command {
        case .playPause: verb = "playpause"
        case .next: verb = "next track"
        case .previous: verb = "previous track"
        }
        queue.async { execute(verb) }
    }

    @discardableResult
    private static func execute(_ body: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        let script = NSAppleScript(source: "tell application id \"\(bundleID)\"\n\(body)\nend tell")
        let result = script?.executeAndReturnError(&error)
        return error == nil ? result : nil
    }
}
