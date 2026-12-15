import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = NotchModel()
    private var controller: NotchController!
    private var media: MediaController!
    private var focus: FocusEngine!
    private var volume: SystemVolume!
    private var loginItem: NSMenuItem!
    private var hotKey: GlobalHotKey?
    private var statusItem: NSStatusItem!
    private var toggleItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = NotchController(model: model)
        media = MediaController(model: model)
        focus = FocusEngine(model: model)
        volume = SystemVolume(model: model)
        controller.onExpandedChange = { [weak self] open in
            self?.media.setPanelOpen(open)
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

    @objc private func toggleNotch() {
        // Se espera a que se cierre el menú: si no, su clic cuenta como "fuera" y lo cierra.
        DispatchQueue.main.async { [weak self] in self?.controller.toggleFromShortcut() }
    }

    // MARK: - Vista previa (solo en compilaciones de depuración)

    #if DEBUG
    /// `MINOTCH_PREVIEW=1 swift run` muestra datos de ejemplo para revisar el estado cerrado.
    private func loadPreviewIfRequested() {
        guard ProcessInfo.processInfo.environment["MINOTCH_PREVIEW"] == "1" else { return }
        model.nowPlaying = NowPlaying(title: "Canción de ejemplo", artist: "Artista", artwork: nil, isPlaying: true)
        model.focusProgress = 0.4
    }

    /// `MINOTCH_SNAPSHOT=/carpeta swift run` guarda PNG de cada estado y termina. Sirve para
    /// revisar el diseño sin permiso de grabación de pantalla.
    private func renderSnapshotsIfRequested() {
        guard let folder = ProcessInfo.processInfo.environment["MINOTCH_SNAPSHOT"] else { return }
        let states: [(String, Bool)] = [("cerrado", false), ("abierto", true)]
        for (name, expanded) in states {
            model.isExpanded = expanded
            let renderer = ImageRenderer(content: NotchView(model: model).background(Color(white: 0.85)))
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
        // Se puede cambiar también desde Ajustes del Sistema: se relee al abrir el menú.
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}
