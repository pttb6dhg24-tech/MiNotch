import AppKit

/// Lo que suena en cualquier app que no sea Música: YouTube en el navegador, Spotify, pódcast…
///
/// macOS no tiene API pública para esto y el framework privado MediaRemote solo responde a
/// procesos firmados por Apple. Por eso la lectura pasa por `/usr/bin/osascript`, que sí lo
/// está: un único proceso auxiliar que vive mientras vive MiNotch, consulta cada 1 o 3 s y solo
/// escribe una línea cuando algo cambia. La miniatura llega por `/usr/bin/perl` (ver
/// `NowPlayingAdapter`). Si Apple cerrase esta vía, Música seguiría funcionando.
@MainActor
final class UniversalNowPlaying {
    /// Se llama en el hilo principal. `nil` = no suena nada fuera de Música.
    var onChange: ((MediaTrack?) -> Void)?

    /// Segundos entre consultas. Se comunica al proceso auxiliar a través de un archivo
    /// diminuto que lee en cada vuelta, sin reiniciarlo.
    var interval: Int = 3 {
        didSet {
            guard interval != oldValue else { return }
            try? "\(interval)".write(to: Self.intervalFile, atomically: true, encoding: .utf8)
        }
    }

    private var process: Process?
    private var buffer = Data()
    private var stopped = false

    nonisolated private static let osascript = URL(fileURLWithPath: "/usr/bin/osascript")
    private static let intervalFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("local.minotch.media-interval")

    nonisolated private static let preamble = """
        ObjC.import("Foundation");
        $.NSBundle.bundleWithPath("/System/Library/PrivateFrameworks/MediaRemote.framework").load;

        """

    private static var monitorScript: String {
        preamble + """
        ObjC.bindFunction("getppid", ["int", []]);
        const R = $.NSClassFromString("MRNowPlayingRequest");
        const out = $.NSFileHandle.fileHandleWithStandardOutput;
        const P = "kMRMediaRemoteNowPlayingInfo";
        const intervalPath = \(jsString(intervalFile.path));
        function emit(o) { out.writeData($(JSON.stringify(o) + "\\n").dataUsingEncoding($.NSUTF8StringEncoding)); }
        function str(i, k) { try { const v = i.valueForKey(P + k); return v.isNil() ? "" : String(ObjC.unwrap(v)); } catch (e) { return ""; } }
        function num(i, k) { try { const v = ObjC.unwrap(i.valueForKey(P + k)); return typeof v === "number" ? v : 0; } catch (e) { return 0; } }
        function wait() {
          let s = 3;
          try {
            const v = parseInt(ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(intervalPath, $.NSUTF8StringEncoding, null)), 10);
            if (v >= 1 && v <= 10) s = v;
          } catch (e) {}
          delay(s);
        }
        let lastKey = null;
        while (true) {
          if ($.getppid() === 1) break; // MiNotch ya no existe
          let o = { none: true };
          try {
            const client = R.localNowPlayingPlayerPath.client;
            let app = "";
            try { app = ObjC.unwrap(client.parentApplicationBundleIdentifier) || ""; } catch (e) {}
            if (!app) { try { app = ObjC.unwrap(client.bundleIdentifier) || ""; } catch (e) {} }
            const i = R.localNowPlayingItem.nowPlayingInfo;
            const title = str(i, "Title");
            if (app && app !== "com.apple.Music" && title) {
              o = { app: app, title: title, artist: str(i, "Artist"), rate: num(i, "PlaybackRate") };
            }
          } catch (e) {}
          const key = JSON.stringify(o);
          if (key !== lastKey) { lastKey = key; emit(o); }
          wait();
        }
        """
    }

    // MARK: - Ciclo de vida

    func start() {
        stopped = false
        try? "\(interval)".write(to: Self.intervalFile, atomically: true, encoding: .utf8)
        launch()
    }

    func stop() {
        stopped = true
        process?.terminationHandler = nil
        process?.terminate()
        process = nil
    }

    private func launch() {
        guard !stopped, FileManager.default.isExecutableFile(atPath: Self.osascript.path) else { return }
        let p = Process()
        p.executableURL = Self.osascript
        p.arguments = ["-l", "JavaScript", "-e", Self.monitorScript]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            Task { @MainActor in self?.consume(data) }
        }
        p.terminationHandler = { [weak self] _ in
            // Si se cae se reintenta con calma; si la vía ya no existe, no se insiste en bucle.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(30))
                guard let self, !self.stopped else { return }
                self.onChange?(nil)
                self.launch()
            }
        }
        do {
            try p.run()
            process = p
        } catch {
            process = nil
        }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            onChange?(Self.parse(json))
        }
    }

    private static func parse(_ json: [String: Any]) -> MediaTrack? {
        guard json["none"] == nil,
              let app = json["app"] as? String,
              let title = json["title"] as? String else { return nil }
        return MediaTrack(
            source: .app(bundleID: app),
            id: "app:\(app):\(title)",
            title: title,
            artist: json["artist"] as? String ?? "",
            isPlaying: (json["rate"] as? Double ?? 0) > 0
        )
    }

    // MARK: - Órdenes

    /// Códigos de `MRMediaRemoteSendCommand`.
    static func send(_ command: MediaCommand) {
        let code: Int
        switch command {
        case .play: code = 0
        case .pause: code = 1
        case .playPause: code = 2
        case .next: code = 4
        case .previous: code = 5
        }
        // La orden viaja de forma asíncrona: si el proceso sale enseguida se pierde. Por eso
        // el guion espera un segundo antes de terminar.
        let p = Process()
        p.executableURL = osascript
        p.arguments = ["-l", "JavaScript", "-e", preamble + """
            ObjC.bindFunction("MRMediaRemoteSendCommand", ["bool", ["int", "id"]]);
            $.MRMediaRemoteSendCommand(\(code), $());
            delay(1);
            """]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    // MARK: - Miniatura

    nonisolated private static let perl = URL(fileURLWithPath: "/usr/bin/perl")
    nonisolated private static let perlLoader = """
        use DynaLoader;
        my $lib = DynaLoader::dl_load_file($ARGV[0], 0) or exit 5;
        my $sym = DynaLoader::dl_find_symbol($lib, "mn_artwork") or exit 6;
        DynaLoader::dl_install_xsub("main::mn_artwork", $sym);
        &main::mn_artwork();
        """

    /// En la app empaquetada la biblioteca está en Contents/Frameworks; con `swift run`, junto
    /// al ejecutable.
    private static var adapterURL: URL? {
        let name = "libNowPlayingAdapter.dylib"
        let candidates = [
            Bundle.main.privateFrameworksURL?.appendingPathComponent(name),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(name),
        ]
        return candidates.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func fetchArtwork(_ completion: @escaping @MainActor (NSImage?) -> Void) {
        guard let adapter = adapterURL, FileManager.default.isExecutableFile(atPath: perl.path) else {
            Task { @MainActor in completion(nil) }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = perl
            p.arguments = ["-e", perlLoader, adapter.path]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            var image: NSImage?
            do {
                try p.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if p.terminationStatus == 0, !data.isEmpty { image = MediaController.thumbnail(from: data) }
            } catch {}
            Task { @MainActor in completion(image) }
        }
    }

    // MARK: - Carátula de Música en la red

    nonisolated private static let musicArtworkScript = preamble + """
        const R = $.NSClassFromString("MRNowPlayingRequest");
        const P = "kMRMediaRemoteNowPlayingInfo";
        function str(i, k) { try { const v = i.valueForKey(P + k); return v.isNil() ? "" : String(ObjC.unwrap(v)); } catch (e) { return ""; } }
        let o = {};
        try {
          const client = R.localNowPlayingPlayerPath.client;
          let app = "";
          try { app = ObjC.unwrap(client.parentApplicationBundleIdentifier) || ""; } catch (e) {}
          if (!app) { try { app = ObjC.unwrap(client.bundleIdentifier) || ""; } catch (e) {} }
          const i = R.localNowPlayingItem.nowPlayingInfo;
          o = { app: app, title: str(i, "Title"), artwork: str(i, "ArtworkIdentifier") };
        } catch (e) {}
        JSON.stringify(o);
        """

    nonisolated private static let artworkSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration)
    }()

    /// Carátula de las canciones de Música que no la llevan dentro (algunas de emisoras, o
    /// todavía no). Para esas, Música no la da como imagen ni por AppleScript ni al sistema:
    /// solo anuncia su dirección en los servidores de imágenes de Apple (`mzstatic.com`), que es
    /// de donde la descarga ella misma. Solo se usa si lo que suena según el sistema es Música
    /// con esa misma canción, y solo se descarga de ese dominio. Si otra app ocupa «lo que
    /// suena» (un vídeo en pausa), no se puede leer: se vuelve a pedir cuando lo deja.
    nonisolated static func fetchMusicRemoteArtwork(
        title: String, _ completion: @escaping @MainActor (NSImage?) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = osascript
            p.arguments = ["-l", "JavaScript", "-e", musicArtworkScript]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            var info: [String: Any]?
            do {
                try p.run()
                // MediaRemote responde enseguida; si no, no se espera más de 3 s.
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if p.isRunning { p.terminate() } }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                info = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            } catch {}
            guard let info, info["app"] as? String == AppleMusic.bundleID, info["title"] as? String == title,
                  let identifier = info["artwork"] as? String, let url = remoteArtworkURL(identifier) else {
                Task { @MainActor in completion(nil) }
                return
            }
            artworkSession.dataTask(with: url) { data, response, _ in
                var image: NSImage?
                if let data, (response as? HTTPURLResponse)?.statusCode == 200 {
                    image = MediaController.thumbnail(from: data)
                }
                Task { @MainActor in completion(image) }
            }.resume()
        }
    }

    /// Dirección descargable, siempre a `side` px, a partir de la que anuncia Música: una
    /// plantilla que termina en «/» y espera el tamaño detrás (`…/160x160bb.jpg`), una con
    /// `{w}x{h}` o una ya con tamaño (`…/800x800bb.jpg`), que se cambia por el pedido.
    nonisolated static func remoteArtworkURL(_ identifier: String, side: Int = 160) -> URL? {
        guard let base = URLComponents(string: identifier), base.scheme == "https",
              let host = base.host, host == "mzstatic.com" || host.hasSuffix(".mzstatic.com") else { return nil }
        var address = identifier
        if address.contains("{w}") {
            address = address
                .replacingOccurrences(of: "{w}", with: "\(side)")
                .replacingOccurrences(of: "{h}", with: "\(side)")
                .replacingOccurrences(of: "{c}", with: "bb")
                .replacingOccurrences(of: "{f}", with: "jpg")
        } else if address.hasSuffix("/") {
            address += "\(side)x\(side)bb.jpg"
        } else if let size = address.range(of: #"/\d+x\d+[a-z]*\.(jpg|jpeg|png|webp)$"#, options: .regularExpression) {
            address.replaceSubrange(size, with: "/\(side)x\(side)bb.jpg")
        }
        return URL(string: address)
    }

    /// Literal de JavaScript seguro para una ruta (comillas y barras escapadas).
    private static func jsString(_ value: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [value])
        let array = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(array.dropFirst().dropLast())
    }
}
