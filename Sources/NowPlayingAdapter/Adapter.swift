import Foundation

// Biblioteca mínima que se ejecuta DENTRO de /usr/bin/perl.
//
// MediaRemote solo responde a procesos firmados por Apple, y entrega la miniatura y sus avisos
// mediante retrollamadas. MiNotch no está firmado por Apple y osascript no admite
// retrollamadas; perl sí lo está y puede cargar esta biblioteca, de modo que este código corre
// dentro de él. Tiene dos funciones:
//
// - `mn_artwork`: escribe la miniatura de lo que suena en la salida estándar y termina.
//   Códigos de salida: 0 imagen enviada · 2 MediaRemote no disponible · 3 sin imagen · 4 sin respuesta.
// - `mn_stream`: se queda escuchando los avisos de MediaRemote y escribe una línea JSON cada vez
//   que cambia lo que suena fuera de Música. Termina al cerrarse su entrada estándar (MiNotch
//   ya no existe). Código de salida 2: MediaRemote no disponible (falta la función de avisos o
//   `MRNowPlayingRequest`).

private typealias GetNowPlayingInfo =
    @convention(c) (DispatchQueue, @escaping ([String: Any]?) -> Void) -> Void

@_cdecl("mn_artwork")
public func mnArtwork() {
    let path = "/System/Library/PrivateFrameworks/MediaRemote.framework"
    guard let bundle = CFBundleCreate(kCFAllocatorDefault, NSURL(fileURLWithPath: path)),
          let pointer = CFBundleGetFunctionPointerForName(bundle, "MRMediaRemoteGetNowPlayingInfo" as CFString)
    else { exit(2) }

    let getInfo = unsafeBitCast(pointer, to: GetNowPlayingInfo.self)
    getInfo(DispatchQueue.main) { info in
        if let data = info?["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data, !data.isEmpty {
            FileHandle.standardOutput.write(data)
            exit(0)
        }
        exit(3)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(4) }
    CFRunLoopRun()
}

// MARK: - Lo que suena, por avisos

private typealias RegisterForNowPlayingNotifications = @convention(c) (DispatchQueue) -> Void

/// Escucha los avisos de MediaRemote en lugar de preguntar cada pocos segundos: al pausar en el
/// navegador, MiNotch se entera en unas décimas de segundo, y mientras nada cambia el proceso
/// no hace nada (MediaRemote no avisa mientras suena, solo al cambiar algo).
@_cdecl("mn_stream")
public func mnStream() {
    let path = "/System/Library/PrivateFrameworks/MediaRemote.framework"
    guard let bundle = CFBundleCreate(kCFAllocatorDefault, NSURL(fileURLWithPath: path)),
          let pointer = CFBundleGetFunctionPointerForName(
              bundle, "MRMediaRemoteRegisterForNowPlayingNotifications" as CFString),
          NSClassFromString("MRNowPlayingRequest") != nil
    else { exit(2) }
    unsafeBitCast(pointer, to: RegisterForNowPlayingNotifications.self)(DispatchQueue.main)

    let stream = NowPlayingStream()
    NotificationCenter.default.addObserver(forName: nil, object: nil, queue: .main) { note in
        // Los avisos de MediaRemote: cambio de estado, de canción, de app, app que se cierra…
        let name = note.name.rawValue
        guard name.hasPrefix("kMR") || name.hasPrefix("_kMR") || name.hasPrefix("_MR") else { return }
        stream.schedule()
    }
    // Una línea en la entrada pide releer (al abrir el notch, al despertar). Si se cierra,
    // MiNotch ya no existe: se termina.
    FileHandle.standardInput.readabilityHandler = { handle in
        if handle.availableData.isEmpty { exit(0) }
        DispatchQueue.main.async { stream.schedule() }
    }
    stream.emitIfChanged()
    CFRunLoopRun()
}

private final class NowPlayingStream {
    private var last: String?
    private var work: DispatchWorkItem?

    /// Cada cambio llega como una ráfaga de avisos, y los primeros llegan antes de que el estado
    /// esté al día (medido: unos 10 ms antes). Se lee una vez, 0,1 s después del último.
    func schedule() {
        work?.cancel()
        let next = DispatchWorkItem { [weak self] in self?.emitIfChanged() }
        work = next
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: next)
    }

    func emitIfChanged() {
        let line = Self.currentLine()
        guard line != last else { return }
        last = line
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    /// Igual que el sondeo de `UniversalNowPlaying` (mismo formato): la app que el sistema da
    /// como «lo que suena», salvo Música, que tiene su propio canal.
    private static func currentLine() -> String {
        var object: [String: Any] = ["none": true]
        if let request = NSClassFromString("MRNowPlayingRequest") as AnyObject? {
            let client = value(value(request, "localNowPlayingPlayerPath"), "client")
            var app = value(client, "parentApplicationBundleIdentifier") as? String ?? ""
            if app.isEmpty { app = value(client, "bundleIdentifier") as? String ?? "" }
            let info = value(value(request, "localNowPlayingItem"), "nowPlayingInfo") as? [String: Any] ?? [:]
            let title = info["kMRMediaRemoteNowPlayingInfoTitle"] as? String ?? ""
            let rate = (info["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber)?.doubleValue ?? 0
            if !app.isEmpty, app != "com.apple.Music", !title.isEmpty {
                object = [
                    "app": app,
                    "title": title,
                    "artist": info["kMRMediaRemoteNowPlayingInfoArtist"] as? String ?? "",
                    "rate": rate.isFinite ? rate : 0, // JSON no admite NaN ni infinito (y lanzaría)
                ]
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else { return #"{"none":true}"# }
        return line
    }

    /// Propiedad Objective-C por nombre, solo si existe: pedir una que no existe lanzaría una
    /// excepción que Swift no puede capturar.
    private static func value(_ base: AnyObject?, _ key: String) -> AnyObject? {
        guard let base, base.responds(to: NSSelectorFromString(key)) else { return nil }
        return base.value(forKey: key) as AnyObject?
    }
}
