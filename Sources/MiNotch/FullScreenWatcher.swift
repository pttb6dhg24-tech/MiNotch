import AppKit

/// Sabe si la pantalla con notch está mostrando un espacio a pantalla completa (un vídeo, una
/// app con el botón verde). No consulta nada periódicamente: solo mira al cambiar de espacio.
///
/// macOS no tiene API pública para esto. Se pregunta al servidor de ventanas por el tipo del
/// espacio actual de cada pantalla (`CGSCopyManagedDisplaySpaces`, el mismo dato que usan los
/// gestores de ventanas como yabai): 0 es un escritorio normal y 4, pantalla completa. No pide
/// ningún permiso. Si la función dejara de existir, simplemente nunca se detecta.
@MainActor
final class FullScreenWatcher {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let api: (connection: MainConnection, copySpaces: CopySpaces)? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let connection = dlsym(handle, "CGSMainConnectionID"),
              let copySpaces = dlsym(handle, "CGSCopyManagedDisplaySpaces") else { return nil }
        return (unsafeBitCast(connection, to: MainConnection.self), unsafeBitCast(copySpaces, to: CopySpaces.self))
    }()

    private static let fullScreenSpaceType = 4

    var onChange: ((Bool) -> Void)?
    private(set) var isFullScreen = false
    private var displayID: CGDirectDisplayID?
    private var recheck: DispatchWorkItem?

    init() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(spaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil
        )
    }

    /// Pantalla que hay que vigilar (la del notch); `nil` si no hay ninguna.
    func watch(display: CGDirectDisplayID?) {
        displayID = display
        refresh()
    }

    @objc private func spaceChanged() {
        refresh()
        // El aviso puede llegar antes de que termine la transición: se confirma un instante después.
        recheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        recheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func refresh() {
        let value = displayID.map(Self.showsFullScreen) ?? false
        guard value != isFullScreen else { return }
        isFullScreen = value
        onChange?(value)
    }

    private static func showsFullScreen(_ display: CGDirectDisplayID) -> Bool {
        guard let api,
              let spaces = api.copySpaces(api.connection())?.takeRetainedValue() as? [[String: Any]],
              !spaces.isEmpty else { return false }
        let uuid = CGDisplayCreateUUIDFromDisplayID(display).map {
            CFUUIDCreateString(nil, $0.takeRetainedValue()) as String
        }
        // Con "Las pantallas tienen espacios independientes" desactivado hay una sola entrada,
        // "Main", común a todas.
        let entry = spaces.first { ($0["Display Identifier"] as? String) == uuid }
            ?? spaces.first { ($0["Display Identifier"] as? String) == "Main" }
            ?? (spaces.count == 1 ? spaces[0] : nil)
        guard let current = entry?["Current Space"] as? [String: Any],
              let type = current["type"] as? Int else { return false }
        return type == fullScreenSpaceType
    }
}
