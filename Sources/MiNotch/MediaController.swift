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
    /// La del botón. A Música se le manda traducida a `play` o `pause` (ver `send`).
    case playPause
    case play, pause, next, previous
}

/// Motor multimedia: junta los dos canales, decide qué se muestra y lo publica en el modelo.
///
/// - Música: canal nativo y sin sondeo. Música anuncia cada cambio con la notificación
///   distribuida `com.apple.Music.playerInfo` (que ya trae título, artista y estado). Al pausar o
///   reanudar llegan dos avisos seguidos y el primero aún lleva el estado anterior; se espera
///   0,15 s para quedarse con el segundo, pero al pausar el segundo puede tardar más (medido:
///   entre 90 y 230 ms), así que esa espera no basta por sí sola (ver `PendingPlayback`). Solo
///   se le pregunta por AppleScript (carátula, estado inicial) si ya está abierta: nunca se lanza.
/// - Resto (YouTube en el navegador, Spotify, pódcast…): canal universal de solo lectura,
///   `UniversalNowPlaying`, que escucha los avisos de MediaRemote (si no puede, pregunta cada
///   3 s con el notch cerrado y cada 1 s abierto).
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

    /// Reproducir/pausar pedido desde el notch que la fuente aún no ha confirmado.
    ///
    /// La interfaz cambia al instante, pero la fuente tarda en enterarse: hasta entonces sigue
    /// informando del estado anterior (el primer aviso de Música tras la orden, una lectura del
    /// canal universal hecha antes de que la app reaccione). Sin esto, cada uno de esos datos
    /// viejos volvía a poner el estado anterior y, al pausar, se veía parar, arrancar y parar.
    private struct PendingPlayback {
        let trackID: String
        let isPlaying: Bool
        /// La fuente ya decía lo pedido al enviar la orden (segunda pulsación antes de que se
        /// confirmara la primera): ese dato es de antes y no confirma nada. Hay que ver primero
        /// que la fuente pasa al otro estado (el efecto de la primera orden) y luego que vuelve.
        var awaitingChange: Bool
        /// Distingue cada orden: un reintento solo vale para la suya.
        let serial: Int
        /// Cuándo ejecutó Música la orden (solo Música; ver `echoWindow`).
        var executedAt: Date?
    }
    /// Último aviso o lectura de Música aplicado.
    private var musicReportedAt = Date.distantPast
    /// El eco de una orden (los dos avisos de Música, con la espera de 0,15 s) llega como
    /// mucho ~0,4 s después de que Música la ejecute. Un estado distinto de lo pedido que llega
    /// más tarde no es el eco: es un cambio hecho fuera del notch (teclado, auriculares, la
    /// propia Música), y manda ese; si no, el reintento lo desharía.
    private static let echoWindow: TimeInterval = 0.6
    private var commandSerial = 0
    /// Música ignora «reproducir» si llega antes de ~0,3 s tras una pausa (mientras funde el
    /// sonido): con dos pulsaciones rápidas la segunda se perdía. Pasado este tiempo se mira lo
    /// último que dijo Música, que ya no puede ser un aviso viejo (llegan en menos de 0,4 s):
    /// si ya está como se pidió, confirmada; si no, se le vuelve a pedir una vez (repetir una
    /// orden explícita no tiene efecto si ya la había atendido).
    private static let musicRetryDelay: TimeInterval = 1
    private var pendingPlayback: PendingPlayback?
    private var pendingTimeout: DispatchWorkItem?
    /// Margen para la confirmación. Música y el canal universal confirman en menos de medio
    /// segundo; la vía de respaldo del canal universal pregunta cada 3 s con el notch cerrado,
    /// así que se deja margen. Si no llega, se muestra lo último que dijo la fuente.
    private static let confirmTimeout: TimeInterval = 5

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
            MainActor.assumeIsolated {
                self?.refreshMusic()
                self?.universal.refresh()
            }
        })

        universal.onChange = { [weak self] track in
            guard let self else { return }
            let hadExternal = self.externalTrack != nil
            self.externalTrack = track
            self.publish()
            // Mientras otra app ocupaba «lo que suena» del sistema (un vídeo en pausa), la
            // carátula de Música por la red no se podía leer. Al quedar libre, se vuelve a pedir.
            if hadExternal, track == nil, let shown = self.shown, shown.source == .music, self.artwork == nil {
                self.loadArtwork(for: shown, retries: 3)
            }
        }
        universal.start()
        refreshMusic()
    }

    func shutdown() {
        universal.stop()
    }

    /// Al abrir el notch se relee lo que suena; la vía de respaldo, además, pregunta más a
    /// menudo con el notch abierto y menos cerrado, para ahorrar batería.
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
        musicReportedAt = Date()
        if state == "Stopped" || state == nil {
            musicTrack = nil
            publish()
            return
        }
        guard let title = info?["Name"] as? String, !title.isEmpty else {
            refreshMusic() // emisoras y algunos casos raros no traen el nombre
            return
        }
        let artist = info?["Artist"] as? String ?? ""
        musicTrack = MediaTrack(
            source: .music,
            id: AppleMusic.trackID(title: title, artist: artist, album: info?["Album"] as? String ?? ""),
            title: title,
            artist: artist,
            isPlaying: state == "Playing"
        )
        publish()
    }

    private func refreshMusic() {
        AppleMusic.fetchTrack { [weak self] track in
            guard let self else { return }
            self.musicReportedAt = Date()
            self.musicTrack = track
            self.publish()
        }
    }

    // MARK: - Qué se muestra

    /// Manda la otra app cuando el sistema la da como «lo que suena», salvo que esté en pausa
    /// y Música esté sonando.
    private func publish() {
        settlePendingPlayback()
        let music = applyingPending(to: musicTrack)
        let external = applyingPending(to: externalTrack)
        let next: MediaTrack?
        if let external, !(music?.isPlaying == true && !external.isPlaying) {
            next = external
        } else {
            next = music
        }

        let trackChanged = next?.id != shown?.id
        if trackChanged { artwork = nil }
        shown = next
        model.nowPlaying = next.map {
            NowPlaying(title: $0.title, artist: displayArtist(for: $0), artwork: artwork, isPlaying: $0.isPlaying)
        }
        if trackChanged, let next { loadArtwork(for: next, retries: 3) }
    }

    // MARK: - Orden pendiente

    /// Mira si la fuente ya confirmó la orden pendiente o si ya no tiene sentido esperarla.
    private func settlePendingPlayback() {
        guard let pending = pendingPlayback else { return }
        // Sin objeto (cambió la pista o la app se cerró): a partir de aquí manda la fuente.
        guard let source = sourceTrack(id: pending.trackID) else {
            clearPendingPlayback()
            return
        }
        if source.source == .music, let executed = pending.executedAt,
           source.isPlaying != pending.isPlaying,
           musicReportedAt.timeIntervalSince(executed) > Self.echoWindow {
            clearPendingPlayback() // cambiado fuera del notch (ver `echoWindow`)
            return
        }
        if pending.awaitingChange {
            // Aún con el dato de antes de la orden: espera a ver que la fuente se mueve.
            if source.isPlaying != pending.isPlaying { pendingPlayback?.awaitingChange = false }
        } else if source.isPlaying == pending.isPlaying {
            clearPendingPlayback() // confirmada
        }
    }

    /// La pista tal como la informa su fuente, sin la orden pendiente aplicada.
    private func sourceTrack(id: String) -> MediaTrack? {
        [musicTrack, externalTrack].compactMap { $0 }.first { $0.id == id }
    }

    /// La pista tal como debe verse: con el estado pedido si hay una orden pendiente para ella.
    private func applyingPending(to track: MediaTrack?) -> MediaTrack? {
        guard var track, let pending = pendingPlayback, track.id == pending.trackID else { return track }
        track.isPlaying = pending.isPlaying
        return track
    }

    private func clearPendingPlayback() {
        pendingPlayback = nil
        pendingTimeout?.cancel()
        pendingTimeout = nil
    }

    /// Si la confirmación no llega (la orden se perdió o la app no respondió), se deja de
    /// suponer y se muestra lo último que dijo la fuente. No se vuelve a preguntar a Música: ya
    /// avisa ella de cada cambio, y si AppleScript fallara (permiso denegado) la respuesta
    /// vacía quitaría del notch una canción que sigue sonando.
    private func schedulePendingTimeout() {
        pendingTimeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.clearPendingPlayback()
            self.publish()
        }
        pendingTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.confirmTimeout, execute: work)
    }

    /// Comprobación de la orden a Música pasado `musicRetryDelay`: confirmada si Música ya
    /// está como se pidió (aunque el estado intermedio se perdiera al juntar avisos), y si no,
    /// segunda petición. Solo con órdenes explícitas: repetir «alternar» desharía la primera.
    private func scheduleMusicRetry(_ command: MediaCommand, serial: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.musicRetryDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let pending = self.pendingPlayback, pending.serial == serial else { return }
                if self.sourceTrack(id: pending.trackID)?.isPlaying == pending.isPlaying {
                    self.clearPendingPlayback()
                    self.publish()
                } else {
                    self.sendToMusic(command, serial: serial)
                }
            }
        }
    }

    /// Manda la orden a Música y anota cuándo la ejecuta de verdad (la cola de AppleScript
    /// puede estar ocupada con una carátula): desde ahí se cuenta `echoWindow`.
    private func sendToMusic(_ command: MediaCommand, serial: Int) {
        if pendingPlayback?.serial == serial { pendingPlayback?.executedAt = nil }
        AppleMusic.send(command) { [weak self] in
            guard let self, self.pendingPlayback?.serial == serial else { return }
            self.pendingPlayback?.executedAt = Date()
        }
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
        case .music: AppleMusic.fetchArtwork(title: track.title, completion)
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

        var outgoing = command
        let wanted: Bool? = switch command {
        case .playPause: !track.isPlaying
        case .play: true
        case .pause: false
        case .next, .previous: nil
        }
        if let wanted {
            // La interfaz responde al instante; lo pedido se mantiene hasta que la fuente lo
            // confirme (ver `PendingPlayback`).
            commandSerial += 1
            pendingPlayback = PendingPlayback(
                trackID: track.id, isPlaying: wanted,
                awaitingChange: sourceTrack(id: track.id)?.isPlaying == wanted,
                serial: commandSerial
            )
            schedulePendingTimeout()
            publish()
            // A Música se le pide el estado, no «alternar»: a veces ignora una segunda
            // pulsación rápida, y alternando el notch quedaba al revés de lo que sonaba y la
            // siguiente pulsación hacía lo contrario de lo que se veía. Así el resultado es
            // siempre lo último que se pidió. A las demás apps se les sigue mandando «alternar»:
            // no todas atienden «reproducir» y «pausar» por separado.
            if track.source == .music {
                outgoing = wanted ? .play : .pause
                scheduleMusicRetry(outgoing, serial: commandSerial)
            }
        }
        switch track.source {
        case .music:
            // Solo reproducir/pausar llevan orden pendiente; siguiente y anterior van directas.
            if wanted != nil { sendToMusic(outgoing, serial: commandSerial) } else { AppleMusic.send(outgoing) }
        case .app: UniversalNowPlaying.send(outgoing)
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

    /// Identidad de una pista de Música, igual venga del aviso o de AppleScript. No se usa el
    /// identificador persistente: el aviso no lo trae para las canciones del catálogo que no
    /// están en la biblioteca, y cuando lo trae es un número, mientras que AppleScript lo da en
    /// hexadecimal. Con identidades distintas para la misma canción, cada cambio de vía parecía
    /// otra pista: se borraba y recargaba la carátula y se perdía la orden pendiente.
    static func trackID(title: String, artist: String, album: String) -> String {
        "music:\(title)\u{1F}\(artist)\u{1F}\(album)"
    }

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
                    return {pState, name of t, artist of t, album of t}
                on error
                    return {pState}
                end try
                """)
            var track: MediaTrack?
            if let result, result.numberOfItems >= 4,
               let state = result.atIndex(1)?.stringValue, state != "stopped",
               let title = result.atIndex(2)?.stringValue, !title.isEmpty {
                let artist = result.atIndex(3)?.stringValue ?? ""
                track = MediaTrack(
                    source: .music,
                    id: trackID(title: title, artist: artist, album: result.atIndex(4)?.stringValue ?? ""),
                    title: title,
                    artist: artist,
                    isPlaying: state == "playing"
                )
            }
            Task { @MainActor in completion(track) }
        }
    }

    /// Carátula de la canción `title`. Primero la que lleva la pista dentro; algunas de
    /// emisoras (pistas de tipo URL) no traen ninguna, o la reciben más tarde, y entonces se usa
    /// la que Música anuncia al sistema, que está en los servidores de imágenes de Apple (ver
    /// `UniversalNowPlaying.fetchMusicRemoteArtwork`). `nil` si aún no está: quien llama
    /// reintenta. Se comprueba el nombre para no poner la carátula de la canción anterior si
    /// Música aún no ha cambiado de pista.
    static func fetchArtwork(title: String, _ completion: @escaping @MainActor (NSImage?) -> Void) {
        guard isRunning else { Task { @MainActor in completion(nil) }; return }
        queue.async {
            let result = execute("""
                set t to current track
                set n to name of t
                try
                    return {n, raw data of artwork 1 of t}
                on error
                    return {n}
                end try
                """)
            guard result?.atIndex(1)?.stringValue == title else {
                Task { @MainActor in completion(nil) }
                return
            }
            if let data = result?.atIndex(2)?.data, !data.isEmpty,
               let image = MediaController.thumbnail(from: data) {
                Task { @MainActor in completion(image) }
                return
            }
            UniversalNowPlaying.fetchMusicRemoteArtwork(title: title, completion)
        }
    }

    /// `executed` se llama en el hilo principal en cuanto Música ha recibido la orden.
    static func send(_ command: MediaCommand, executed: (@MainActor () -> Void)? = nil) {
        guard isRunning else { return }
        let verb: String
        switch command {
        case .playPause: verb = "playpause"
        case .play: verb = "play"
        case .pause: verb = "pause"
        case .next: verb = "next track"
        case .previous: verb = "previous track"
        }
        queue.async {
            execute(verb)
            if let executed { Task { @MainActor in executed() } }
        }
    }

    @discardableResult
    private static func execute(_ body: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        let script = NSAppleScript(source: "tell application id \"\(bundleID)\"\n\(body)\nend tell")
        let result = script?.executeAndReturnError(&error)
        return error == nil ? result : nil
    }
}
