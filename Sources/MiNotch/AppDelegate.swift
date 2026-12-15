import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = NotchModel()
    private var controller: NotchController!
    private var media: MediaController?
    private var focus: FocusEngine!
    private var volume: SystemVolume?
    private var loginItem: NSMenuItem!
    private var hotKey: GlobalHotKey?
    private var statusItem: NSStatusItem!
    private var toggleItem: NSMenuItem!
    private var fullScreenItem: NSMenuItem!
    private var hoverItem: NSMenuItem!
    private static let openOnHoverKey = "openOnHover"
    private static let hideInFullScreenKey = "hideInFullScreen"

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [Self.hideInFullScreenKey: true])
        model.hideInFullScreen = UserDefaults.standard.bool(forKey: Self.hideInFullScreenKey)
        model.openOnHover = UserDefaults.standard.bool(forKey: Self.openOnHoverKey) // falso si nunca se tocó
        controller = NotchController(model: model)
        // En la vista previa de depuración las fuentes reales no se arrancan: borrarían los
        // datos de ejemplo al instante.
        if !Self.isPreview { media = MediaController(model: model) }
        focus = FocusEngine(model: model)
        if !Self.isPreview { volume = SystemVolume(model: model) }
        controller.onExpandedChange = { [weak self] open in
            self?.media?.setPanelOpen(open)
            self?.focus.setPanelOpen(open)
        }
        let hotKey = GlobalHotKey(keyCode: kVK_Space, modifiers: optionKey) { [weak self] in
            self?.controller.toggleFromShortcut()
        }
        if hotKey.isRegistered {
            self.hotKey = hotKey
        } else {
            NSLog("MiNotch: no se pudo registrar ⌥Espacio (lo usa otra app o el sistema)")
        }
        buildStatusItem()
        #if DEBUG
        loadPreviewIfRequested()
        renderSnapshotsIfRequested()
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        media?.shutdown()
        focus?.shutdown()
    }

    private static var isPreview: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["MINOTCH_PREVIEW"] == "1"
        #else
        return false
        #endif
    }

    // MARK: - Barra de menús

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled",
                                           accessibilityDescription: "MiNotch")

        let menu = NSMenu()
        // El atajo solo se muestra si de verdad está registrado.
        toggleItem = NSMenuItem(title: "Abrir el notch", action: #selector(toggleNotch),
                                keyEquivalent: hotKey != nil ? " " : "")
        if hotKey != nil { toggleItem.keyEquivalentModifierMask = [.option] }
        toggleItem.target = self
        menu.addItem(toggleItem)

        menu.addItem(.separator())
        hoverItem = NSMenuItem(title: "Abrir al pasar el ratón", action: #selector(toggleOpenOnHover), keyEquivalent: "")
        hoverItem.target = self
        menu.addItem(hoverItem)
        fullScreenItem = NSMenuItem(title: "Ocultar en pantalla completa", action: #selector(toggleFullScreenHiding), keyEquivalent: "")
        fullScreenItem.target = self
        menu.addItem(fullScreenItem)
        loginItem = NSMenuItem(title: "Abrir al iniciar sesión", action: #selector(toggleLoginItem), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Salir de MiNotch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        statusItem.menu = menu
    }

    @objc private func toggleLoginItem() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "No se pudo cambiar el inicio automático"
            alert.informativeText = "Comprueba que MiNotch está en la carpeta Aplicaciones. "
                + "También puedes gestionarlo en Ajustes del Sistema → General → Ítems de inicio.\n\n"
                + error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func toggleOpenOnHover() {
        model.openOnHover.toggle()
        UserDefaults.standard.set(model.openOnHover, forKey: Self.openOnHoverKey)
    }

    @objc private func toggleFullScreenHiding() {
        let value = !model.hideInFullScreen
        UserDefaults.standard.set(value, forKey: Self.hideInFullScreenKey)
        withAnimation(NotchMetrics.spring) { model.hideInFullScreen = value }
    }

    @objc private func toggleNotch() {
        // Se espera a que se cierre el menú: si no, su clic cuenta como "fuera" y lo cierra.
        DispatchQueue.main.async { [weak self] in self?.controller.toggleFromShortcut() }
    }

    // MARK: - Vista previa (solo en compilaciones de depuración)

    #if DEBUG
    /// `MINOTCH_PREVIEW=1 swift run` muestra datos de ejemplo para revisar el estado cerrado.
    private func loadPreviewIfRequested() {
        guard ProcessInfo.processInfo.environment["MINOTCH_PREVIEW"] == "1" else { return }
        model.nowPlaying = NowPlaying(title: "Título de la canción", artist: "Artista",
                                      artwork: Self.sampleArtwork(), isPlaying: true)
        model.focusProgress = 0.42
        model.focusRunning = true
        model.focusRemaining = 14 * 60 + 32
        model.ambientActive = [.rain]
        model.ambientVolume = 0.6
        model.systemVolume = 0.45
    }

    /// Carátula de ejemplo dibujada aquí mismo (sin imágenes de terceros).
    private static func sampleArtwork() -> NSImage {
        NSImage(size: NSSize(width: 132, height: 132), flipped: false) { rect in
            NSColor(calibratedRed: 0.20, green: 0.27, blue: 0.33, alpha: 1).setFill()
            rect.fill()
            NSColor(calibratedWhite: 1, alpha: 0.85).setFill()
            NSBezierPath(ovalIn: NSRect(x: 30, y: 30, width: 72, height: 72)).fill()
            NSColor(calibratedRed: 0.20, green: 0.27, blue: 0.33, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: 58, y: 58, width: 16, height: 16)).fill()
            return true
        }
    }

    /// `MINOTCH_SNAPSHOT=/carpeta swift run` guarda PNG de cada estado y termina. Sirve para
    /// revisar el diseño sin permiso de grabación de pantalla.
    private func renderSnapshotsIfRequested() {
        guard let folder = ProcessInfo.processInfo.environment["MINOTCH_SNAPSHOT"] else { return }
        model.inFullScreen = false // que las capturas no dependan del espacio desde el que se lanza
        isRenderingSnapshot = true
        // Cada estado cerrado: música, Pomodoro, ambos, fin del Pomodoro; y el panel abierto.
        let playing = model.nowPlaying
        let states: [(String, Bool, Bool, Bool, Bool)] = [
            ("cerrado-musica", false, true, false, false),
            ("cerrado-pomodoro", false, false, true, false),
            ("cerrado-ambos", false, true, true, false),
            ("cerrado-fin", false, false, false, true),
            ("abierto", true, true, true, false),
            ("raton-reposo", false, false, false, false),
            ("raton-musica", false, true, false, false),
            ("raton-arrastre", false, true, true, false),
        ]
        for (name, expanded, music, timer, pulse) in states {
            model.isPeeking = name.hasPrefix("raton")
            model.dragOffset = name == "raton-arrastre" ? 12 : 0
            model.isExpanded = expanded
            model.nowPlaying = nil // sin la espera tras pausar: cada captura, su estado exacto
            model.nowPlaying = playing.map { NowPlaying(title: $0.title, artist: $0.artist, artwork: $0.artwork, isPlaying: music) }
            model.focusProgress = timer ? 0.42 : nil
            model.isPulsing = pulse
            let renderer = ImageRenderer(content: NotchView(model: model).background(Color(white: 0.17)))
            renderer.scale = 2
            if let image = renderer.cgImage {
                let rep = NSBitmapImageRep(cgImage: image)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
            }
        }
        NSApp.terminate(nil)
    }
    #endif
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        toggleItem.title = model.isExpanded ? "Cerrar el notch" : "Abrir el notch"
        fullScreenItem.state = model.hideInFullScreen ? .on : .off
        hoverItem.state = model.openOnHover ? .on : .off
        // Se puede cambiar también desde Ajustes del Sistema: se relee al abrir el menú.
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}
