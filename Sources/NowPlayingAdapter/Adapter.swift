import Foundation

// Biblioteca mínima que se ejecuta DENTRO de /usr/bin/perl.
//
// La miniatura de «lo que suena» solo la entrega MediaRemote mediante una función con
// retrollamada y solo a procesos firmados por Apple. MiNotch no lo es y osascript no admite
// retrollamadas; perl sí está firmado por Apple y puede cargar esta biblioteca, de modo que
// este código corre dentro de él. Escribe la imagen en la salida estándar y termina.
//
// Códigos de salida: 0 imagen enviada · 2 MediaRemote no disponible · 3 sin imagen · 4 sin respuesta.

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
