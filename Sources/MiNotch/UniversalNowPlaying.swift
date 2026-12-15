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

    private static let osascript = URL(fileURLWithPath: "/usr/bin/osascript")
    private static let intervalFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("local.minotch.media-interval")

    private static let preamble = """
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

    /// Literal de JavaScript seguro para una ruta (comillas y barras escapadas).
    private static func jsString(_ value: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [value])
        let array = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(array.dropFirst().dropLast())
    }
}
