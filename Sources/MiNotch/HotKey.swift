import Carbon.HIToolbox

/// Atajo de teclado global con la API de Carbon. A diferencia de un monitor de eventos de
/// teclado, no necesita el permiso de Accesibilidad y no ve ninguna otra pulsación.
final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: () -> Void

    /// `true` si el sistema aceptó el atajo (otra app puede tenerlo reservado).
    private(set) var isRegistered = false

    /// - Parameters:
    ///   - keyCode: código virtual de la tecla (`kVK_*`).
    ///   - modifiers: combinación de `cmdKey`, `optionKey`, `controlKey`, `shiftKey`.
    init(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        self.action = action

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { hotKey.action() }
            return noErr
        }, 1, &spec, context, &handlerRef)
        guard installed == noErr else { return }

        let id = EventHotKeyID(signature: OSType(0x4D4E_4F54), id: 1) // 'MNOT'
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id,
                                         GetApplicationEventTarget(), 0, &hotKeyRef)
        isRegistered = status == noErr
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}
