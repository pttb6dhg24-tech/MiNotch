import AudioToolbox
import CoreAudio
import Foundation

/// Volumen del sistema, sincronizado en los dos sentidos y sin sondeo: CoreAudio avisa cuando
/// cambia el volumen, el silencio o la salida predeterminada (teclas de volumen, Centro de
/// control, auriculares que se conectan…), y el deslizador del notch escribe en el dispositivo.
@MainActor
final class SystemVolume {
    private let model: NotchModel
    private var device = AudioDeviceID(0)
    private var deviceListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var defaultListener: AudioObjectPropertyListenerBlock?
    /// Volumen antes de silenciar, para dispositivos sin propiedad de silencio propia.
    private var volumeBeforeMute: Float = 0.5
    /// Silencio simulado (volumen a 0) en salidas sin silencio propio.
    private var fallbackMuted = false

    private static let volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    private static let muteAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    private static let defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    init(model: NotchModel) {
        self.model = model
        model.volumeActions = VolumeActions(
            set: { [weak self] in self?.setVolume($0) },
            toggleMute: { [weak self] in self?.toggleMute() }
        )

        var address = Self.defaultOutputAddress
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.attachToDefaultOutput() }
        }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        defaultListener = block
        attachToDefaultOutput()
    }

    // MARK: - Dispositivo

    private func attachToDefaultOutput() {
        detach()
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = Self.defaultOutputAddress
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != 0 else {
            model.systemVolume = nil
            return
        }
        device = id
        fallbackMuted = false

        for template in [Self.volumeAddress, Self.muteAddress] {
            var address = template
            guard AudioObjectHasProperty(id, &address) else { continue }
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                MainActor.assumeIsolated { self?.read() }
            }
            if AudioObjectAddPropertyListenerBlock(id, &address, .main, block) == noErr {
                deviceListeners.append((template, block))
            }
        }
        read()
    }

    private func detach() {
        for (template, block) in deviceListeners {
            var address = template
            AudioObjectRemovePropertyListenerBlock(device, &address, .main, block)
        }
        deviceListeners.removeAll()
        device = 0
    }

    // MARK: - Lectura y escritura

    private func read() {
        // Salidas sin volumen propio (HDMI, algunos DAC USB): el deslizador desaparece.
        guard isSettable(Self.volumeAddress), let volume = getFloat(Self.volumeAddress) else {
            model.systemVolume = nil
            model.systemMuted = false
            return
        }
        model.systemVolume = Double(volume)
        if isSettable(Self.muteAddress) {
            model.systemMuted = getUInt32(Self.muteAddress).map { $0 != 0 } ?? false
        } else {
            if volume > 0 { fallbackMuted = false } // alguien subió el volumen por otra vía
            model.systemMuted = fallbackMuted
        }
    }

    private func setVolume(_ value: Double) {
        let volume = Float(max(0, min(value, 1)))
        setFloat(Self.volumeAddress, volume)
        // Subir el volumen quita el silencio, como con las teclas del teclado.
        if volume > 0, model.systemMuted, isSettable(Self.muteAddress) { setUInt32(Self.muteAddress, 0) }
        model.systemVolume = Double(volume)
        if volume > 0 {
            fallbackMuted = false
            model.systemMuted = false
        }
    }

    private func toggleMute() {
        if isSettable(Self.muteAddress) {
            let mute = !model.systemMuted
            setUInt32(Self.muteAddress, mute ? 1 : 0)
            model.systemMuted = mute
        } else if !fallbackMuted {
            let current = getFloat(Self.volumeAddress) ?? 0
            if current > 0 { volumeBeforeMute = current }
            fallbackMuted = true // antes de escribir: el aviso de cambio llega enseguida
            setFloat(Self.volumeAddress, 0)
            model.systemMuted = true
        } else {
            fallbackMuted = false
            setFloat(Self.volumeAddress, max(volumeBeforeMute, 0.05))
            model.systemMuted = false
        }
    }

    // MARK: - CoreAudio

    private func isSettable(_ template: AudioObjectPropertyAddress) -> Bool {
        var address = template
        var settable = DarwinBoolean(false)
        guard device != 0, AudioObjectHasProperty(device, &address),
              AudioObjectIsPropertySettable(device, &address, &settable) == noErr else { return false }
        return settable.boolValue
    }

    private func getFloat(_ template: AudioObjectPropertyAddress) -> Float? {
        var address = template
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard device != 0, AudioObjectHasProperty(device, &address),
              AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private func setFloat(_ template: AudioObjectPropertyAddress, _ value: Float) {
        var address = template
        var value = Float32(value)
        guard device != 0 else { return }
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    private func getUInt32(_ template: AudioObjectPropertyAddress) -> UInt32? {
        var address = template
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard device != 0, AudioObjectHasProperty(device, &address),
              AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private func setUInt32(_ template: AudioObjectPropertyAddress, _ value: UInt32) {
        var address = template
        var value = value
        guard device != 0 else { return }
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}
