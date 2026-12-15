import AppKit
import CoreAudio

/// Duraciones del Pomodoro.
enum FocusPreset: Int, CaseIterable, Identifiable {
    case focus25 = 25, focus50 = 50, break5 = 5

    var id: Int { rawValue }
    var seconds: TimeInterval { TimeInterval(rawValue * 60) }
    var isBreak: Bool { self == .break5 }
    var label: String { "\(rawValue)m" }
}

/// Pomodoro y sonido ambiental, con la regla anti-biblioteca.
///
/// - El temporizador no late cada segundo salvo que el notch esté abierto (para ver los
///   segundos) o quede menos de un minuto. Cerrado enseña minutos, así que late una vez por
///   minuto. El final se programa aparte, con su fecha exacta.
/// - "Auto-ambiente" viene desactivado. Aunque se active, al empezar un bloque de enfoque solo
///   suena si la salida NO son los altavoces internos del Mac (en una biblioteca, nada debería
///   sonar por sorpresa). Al terminar el Pomodoro no suena nada: solo un pulso visual.
@MainActor
final class FocusEngine {
    private enum Keys {
        static let autoAmbient = "autoAmbient"
        static let lastSound = "lastAmbientSound"
        static let volume = "ambientVolume"
        static let preset = "focusPreset"
    }

    private let model: NotchModel
    private let synth = AmbientSynth()
    private let defaults = UserDefaults.standard

    private var endDate: Date?
    /// Segundos que quedaban al pausar.
    private var pausedRemaining: TimeInterval?
    private var tick: Timer?
    private var finish: Timer?
    private var panelOpen = false
    /// Lo encendió el auto-ambiente: se apaga solo al acabar el bloque.
    private var autoStarted: Set<AmbientSound> = []

    init(model: NotchModel) {
        self.model = model

        let preset = FocusPreset(rawValue: defaults.integer(forKey: Keys.preset)) ?? .focus25
        model.focusPreset = preset
        model.focusRemaining = preset.seconds
        model.autoAmbient = defaults.bool(forKey: Keys.autoAmbient) // falso si nunca se tocó
        let volume = defaults.object(forKey: Keys.volume) as? Double ?? 0.5
        model.ambientVolume = volume
        synth.volume = volume

        synth.onRouteChange = { [weak self] in self?.outputChanged() }

        // Los temporizadores no avanzan con el Mac dormido: al despertar se recoloca todo.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resyncAfterWake() }
        }

        model.focusActions = FocusActions(
            toggleRun: { [weak self] in self?.toggleRun() },
            reset: { [weak self] in self?.reset() },
            select: { [weak self] in self?.select($0) },
            setAutoAmbient: { [weak self] in self?.setAutoAmbient($0) },
            toggleSound: { [weak self] in self?.toggleSound($0) },
            setVolume: { [weak self] in self?.setVolume($0) }
        )
    }

    func shutdown() {
        synth.stopAll()
    }

    func setPanelOpen(_ open: Bool) {
        panelOpen = open
        updateRemaining()
        scheduleTick()
    }

    // MARK: - Pomodoro

    private var isRunning: Bool { endDate != nil }

    private func toggleRun() {
        if let endDate {
            // Pausa
            pausedRemaining = max(0, endDate.timeIntervalSinceNow)
            self.endDate = nil
            finish?.invalidate()
            finish = nil
            model.focusRunning = false
            updateRemaining()
            scheduleTick()
            publishProgress()
        } else {
            start()
        }
    }

    private func start() {
        let preset = model.focusPreset
        let remaining = pausedRemaining ?? preset.seconds
        let isFreshStart = pausedRemaining == nil
        pausedRemaining = nil
        endDate = Date().addingTimeInterval(remaining)
        model.focusRunning = true

        scheduleFinish()

        if isFreshStart, !preset.isBreak, model.autoAmbient { autoStartAmbient() }
        updateRemaining()
        scheduleTick()
        publishProgress()
    }

    private func scheduleFinish() {
        finish?.invalidate()
        finish = nil
        guard let endDate else { return }
        let timer = Timer(fire: endDate, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.complete() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        finish = timer
    }

    /// Si el bloque terminó con el Mac dormido, se da por terminado ya; si no, se vuelven a
    /// programar el final y el latido con la hora real.
    private func resyncAfterWake() {
        guard let endDate else { return }
        if endDate <= Date() {
            complete()
            return
        }
        scheduleFinish()
        updateRemaining()
        publishProgress()
        scheduleTick()
    }

    private func reset() {
        endDate = nil
        pausedRemaining = nil
        finish?.invalidate()
        finish = nil
        model.focusRunning = false
        model.focusRemaining = model.focusPreset.seconds
        stopAutoStartedAmbient()
        scheduleTick()
        publishProgress()
    }

    private func select(_ preset: FocusPreset) {
        // Pulsar la duración ya elegida no hace nada (antes reiniciaba un bloque en pausa).
        guard preset != model.focusPreset, !isRunning else { return }
        model.focusPreset = preset
        defaults.set(preset.rawValue, forKey: Keys.preset)
        reset()
    }

    private func complete() {
        reset()
        // Final 100 % silencioso: un pulso en el borde del notch durante unos segundos.
        model.focusPulse += 1
        model.isPulsing = true
        let pulse = model.focusPulse
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            guard let self, self.model.focusPulse == pulse else { return }
            self.model.isPulsing = false
        }
    }

    // MARK: - Latido

    /// Un único temporizador que se reprograma a sí mismo, siempre justo después de que cambie
    /// la cifra visible:
    /// - panel abierto, o último minuto: cada segundo, a medio segundo del cambio (un pequeño
    ///   retraso nunca hace que un segundo se repita y el siguiente se salte);
    /// - cerrado: una vez por minuto, que es lo que enseña el notch ("24m").
    private func scheduleTick() {
        tick?.invalidate()
        tick = nil
        guard let endDate else { return }
        let remaining = endDate.timeIntervalSinceNow
        guard remaining > 0 else {
            complete() // el final llegó antes que su propio temporizador (p. ej. tras dormir)
            return
        }

        let everySecond = panelOpen || remaining <= 61
        let delay: TimeInterval
        if everySecond {
            let fraction = remaining.truncatingRemainder(dividingBy: 1)
            delay = fraction > 0.5 ? fraction - 0.5 : fraction + 0.5
        } else {
            delay = remaining.truncatingRemainder(dividingBy: 60) + 0.5
        }
        let timer = Timer(fire: Date().addingTimeInterval(delay), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateRemaining()
                self.publishProgress()
                self.scheduleTick()
            }
        }
        timer.tolerance = everySecond ? 0.05 : 0.3
        RunLoop.main.add(timer, forMode: .common)
        tick = timer
    }

    private func updateRemaining() {
        if let endDate {
            // Redondeo hacia arriba: 24:59.4 se lee 25:00 justo al empezar, como un reloj real.
            model.focusRemaining = max(0, endDate.timeIntervalSinceNow.rounded(.up))
        } else if let pausedRemaining {
            model.focusRemaining = pausedRemaining.rounded(.up)
        }
    }

    /// El anillo existe mientras hay un bloque empezado (corriendo o en pausa).
    private func publishProgress() {
        let total = model.focusPreset.seconds
        let remaining: TimeInterval?
        if let endDate { remaining = max(0, endDate.timeIntervalSinceNow) } else { remaining = pausedRemaining }
        model.focusProgress = remaining.map { 1 - $0 / total }
        if model.focusEndDate != endDate { model.focusEndDate = endDate }
    }

    // MARK: - Sonido ambiental

    private func toggleSound(_ sound: AmbientSound) {
        let on = !synth.isPlaying(sound)
        synth.setPlaying(sound, on)
        autoStarted.remove(sound) // el usuario manda a partir de ahora
        if on { defaults.set(sound.rawValue, forKey: Keys.lastSound) }
        model.ambientActive = synth.active
    }

    private func setVolume(_ volume: Double) {
        synth.volume = volume
        model.ambientVolume = volume
        defaults.set(volume, forKey: Keys.volume)
    }

    private func setAutoAmbient(_ on: Bool) {
        model.autoAmbient = on
        defaults.set(on, forKey: Keys.autoAmbient)
    }

    private func autoStartAmbient() {
        guard synth.active.isEmpty else { return } // ya suena algo elegido a mano
        guard !OutputDevice.isBuiltInSpeaker() else { return } // regla anti-biblioteca
        let sound = AmbientSound(rawValue: defaults.string(forKey: Keys.lastSound) ?? "") ?? .brown
        synth.setPlaying(sound, true)
        autoStarted.insert(sound)
        model.ambientActive = synth.active
    }

    /// La salida de audio ha cambiado con algo sonando (auriculares que se desconectan, etc.).
    /// Lo que puso el auto-ambiente nunca sigue por los altavoces del Mac.
    private func outputChanged() {
        if !autoStarted.isEmpty, OutputDevice.isBuiltInSpeaker() {
            for sound in autoStarted { synth.setPlaying(sound, false) }
            autoStarted.removeAll()
            model.ambientActive = synth.active
        }
        synth.resume()
    }

    private func stopAutoStartedAmbient() {
        for sound in autoStarted { synth.setPlaying(sound, false) }
        autoStarted.removeAll()
        model.ambientActive = synth.active
    }
}

// MARK: - Salida de audio (CoreAudio)

enum OutputDevice {
    /// `true` si la salida predeterminada son los altavoces internos del Mac. En caso de duda
    /// (no se puede leer el dispositivo) también devuelve `true`: mejor callar que sonar.
    static func isBuiltInSpeaker() -> Bool {
        guard let device = defaultOutput() else { return true }
        return mayUseBuiltInSpeaker(device)
    }

    private static func mayUseBuiltInSpeaker(_ device: AudioDeviceID) -> Bool {
        var transport: UInt32 = 0
        guard read(device, kAudioDevicePropertyTransportType, scope: kAudioObjectPropertyScopeGlobal, into: &transport)
        else { return true }

        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            return isSpeakerSide(device)
        case kAudioDeviceTransportTypeAggregate:
            // «Salida múltiple» y dispositivos agregados: cuentan como altavoz si alguno de sus
            // componentes lo es.
            let parts = subDevices(of: device)
            return parts.isEmpty || parts.contains(where: mayUseBuiltInSpeaker)
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeBluetooth,
             kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeHDMI,
             kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeAirPlay,
             kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeFireWire,
             kAudioDeviceTransportTypePCI:
            return false
        default:
            // Virtuales (enrutadores de audio) o desconocidos: pueden acabar en los altavoces.
            return true
        }
    }

    private static func isSpeakerSide(_ device: AudioDeviceID) -> Bool {

        // Dispositivo integrado: puede ser el altavoz o la toma de auriculares. La fuente de
        // datos lo distingue ('ispk' altavoz interno, 'hdpn' auriculares).
        var source: UInt32 = 0
        if read(device, kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput, into: &source) {
            return source != fourCC("hdpn")
        }
        // En Apple Silicon la toma de auriculares es un dispositivo aparte sin fuente de datos.
        // Su identificador no depende del idioma del sistema; el nombre sirve de respaldo.
        let uid = stringProperty(device, kAudioDevicePropertyDeviceUID)
        let name = stringProperty(device, kAudioObjectPropertyName)
        let headphones = [uid, name].contains { text in
            ["headphone", "auricular"].contains { text.localizedCaseInsensitiveContains($0) }
        }
        return !headphones
    }

    private static func subDevices(of device: AudioDeviceID) -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioAggregateDevicePropertyActiveSubDeviceList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectHasProperty(device, &address),
              AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { $0 != 0 }
    }

    private static func defaultOutput() -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        guard read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
                   scope: kAudioObjectPropertyScopeGlobal, into: &device), device != 0
        else { return nil }
        return device
    }

    private static func stringProperty(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr,
              let value = name?.takeRetainedValue() else { return "" }
        return value as String
    }

    private static func read(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             scope: AudioObjectPropertyScope, into value: inout UInt32) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(object, &address) else { return false }
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }

    private static func fourCC(_ code: String) -> UInt32 {
        code.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }
}
