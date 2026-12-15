import AVFoundation

enum AmbientSound: String, CaseIterable {
    case rain, brown
}

/// Sonido ambiental sintetizado en tiempo real: 0 KB de audio en el paquete.
///
/// Un único `AVAudioSourceNode` genera las dos capas (lluvia y ruido marrón) y las mezcla con
/// ganancias que se acercan a su objetivo muestra a muestra: así los fundidos (1,5 s de
/// entrada) y los cambios de volumen nunca chasquean. El motor solo corre mientras suena algo:
/// al callar todo se detiene `engine.stop()` y el proceso vuelve a 0 % de CPU.
@MainActor
final class AmbientSynth {
    static let fadeIn: Double = 1.5
    static let fadeOut: Double = 0.4

    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let state = SynthState()
    private var stopWork: DispatchWorkItem?
    private var configObserver: NSObjectProtocol?

    private(set) var active: Set<AmbientSound> = []

    /// Avisa cuando cambia la salida de audio con algo sonando. Quien lo recibe decide si
    /// se puede seguir sonando por la salida nueva y, si es así, llama a `resume()`.
    var onRouteChange: (() -> Void)?

    /// Volumen general 0…1, independiente del volumen del sistema.
    var volume: Double = 0.5 {
        didSet { state.master = Float(max(0, min(volume, 1))) }
    }

    init() {
        state.master = Float(volume)
        // Si cambia la salida (auriculares que se conectan, etc.) el motor se detiene solo:
        // se vuelve a arrancar si tenía que estar sonando.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.active.isEmpty else { return }
                if let onRouteChange = self.onRouteChange { onRouteChange() } else { self.resume() }
            }
        }
    }

    func isPlaying(_ sound: AmbientSound) -> Bool { active.contains(sound) }

    func setPlaying(_ sound: AmbientSound, _ on: Bool) {
        if on {
            active.insert(sound)
            stopWork?.cancel()
            stopWork = nil
            if !engine.isRunning { rebuildAndStart() }
            state.setTarget(sound, 1, seconds: Self.fadeIn)
        } else {
            active.remove(sound)
            state.setTarget(sound, 0, seconds: Self.fadeOut)
            if active.isEmpty { scheduleStop() }
        }
    }

    /// Vuelve a arrancar el motor tras un cambio de salida, si queda algo que deba sonar.
    func resume() {
        guard !active.isEmpty, !engine.isRunning else { return }
        rebuildAndStart()
    }

    func stopAll() {
        for sound in active { setPlaying(sound, false) }
    }

    // MARK: - Motor

    private func rebuildAndStart() {
        if source == nil {
            let output = engine.outputNode.outputFormat(forBus: 0)
            let rate = output.sampleRate > 0 ? output.sampleRate : 48_000
            guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return }
            state.prepare(sampleRate: Float(rate))
            let state = self.state
            let node = AVAudioSourceNode(format: format) { isSilence, _, frameCount, buffers in
                state.render(frames: Int(frameCount), buffers: buffers, isSilence: isSilence)
            }
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            source = node
        }
        engine.prepare()
        do { try engine.start() } catch { NSLog("MiNotch: no se pudo iniciar el audio: \(error)") }
    }

    /// Se espera a que termine el fundido de salida antes de detener el motor.
    private func scheduleStop() {
        stopWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.active.isEmpty else { return }
            self.engine.stop()
            self.state.silence()
        }
        stopWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeOut + 0.1, execute: work)
    }
}

// MARK: - Síntesis (hilo de audio)

/// Estado compartido con el hilo de audio. Toda la memoria se reserva una vez al crearlo: el
/// hilo de audio nunca reserva, libera ni toma cerrojos (solo lee y escribe floats alineados,
/// cuya lectura y escritura en arm64 son atómicas).
private final class SynthState: @unchecked Sendable {
    var master: Float = 0.5

    private var sampleRate: Float = 48_000
    private var masterSmoothed: Float = 0.5

    // Índices 0 = lluvia, 1 = marrón.
    private let gain = UnsafeMutablePointer<Float>.allocate(capacity: 2)
    private let target = UnsafeMutablePointer<Float>.allocate(capacity: 2)
    private let step = UnsafeMutablePointer<Float>.allocate(capacity: 2)

    // Por canal (estéreo descorrelado).
    private let rng = UnsafeMutablePointer<UInt32>.allocate(capacity: 2)
    private let brown = UnsafeMutablePointer<Float>.allocate(capacity: 2)
    private let pink = UnsafeMutablePointer<Float>.allocate(capacity: 14) // 7 por canal
    private let lowpass = UnsafeMutablePointer<Float>.allocate(capacity: 2)
    private let highpass = UnsafeMutablePointer<Float>.allocate(capacity: 2)
    private let lastIn = UnsafeMutablePointer<Float>.allocate(capacity: 2)
    private let dropEnv = UnsafeMutablePointer<Float>.allocate(capacity: 2)
    private let dropTone = UnsafeMutablePointer<Float>.allocate(capacity: 2)
    private var swellPhase: Float = 0

    // Coeficientes que dependen de la frecuencia de muestreo.
    private var lpCoef: Float = 0
    private var hpCoef: Float = 0
    private var dropDecay: Float = 0
    private var dropChance: Float = 0
    private var swellStep: Float = 0

    init() {
        for p in [gain, target, step, brown, lowpass, highpass, lastIn, dropEnv, dropTone] {
            p.initialize(repeating: 0, count: 2)
        }
        pink.initialize(repeating: 0, count: 14)
        rng[0] = 0x9E37_79B9
        rng[1] = 0x7F4A_7C15
    }

    func prepare(sampleRate rate: Float) {
        sampleRate = rate
        lpCoef = 1 - expf(-2 * .pi * 3_200 / rate)    // lluvia: corta lo más agudo
        hpCoef = expf(-2 * .pi * 380 / rate)           // y lo más grave (eso es el marrón)
        dropDecay = expf(-1 / (0.012 * rate))          // gotas de ~12 ms
        dropChance = 22 / rate                         // ~22 gotas por segundo y canal
        swellStep = 2 * .pi * 0.07 / rate              // vaivén lento de intensidad (14 s)
    }

    func setTarget(_ sound: AmbientSound, _ value: Float, seconds: Double) {
        let i = sound == .rain ? 0 : 1
        let samples = max(1, Float(seconds) * sampleRate)
        step[i] = abs(value - gain[i]) / samples
        target[i] = value
    }

    func silence() {
        gain[0] = 0; gain[1] = 0
        brown[0] = 0; brown[1] = 0
    }

    @inline(__always) private func white(_ c: Int) -> Float {
        var x = rng[c]
        x ^= x << 13; x ^= x >> 17; x ^= x << 5
        rng[c] = x
        return Float(Int32(bitPattern: x)) / Float(Int32.max)
    }

    func render(frames: Int, buffers: UnsafeMutablePointer<AudioBufferList>,
                isSilence: UnsafeMutablePointer<ObjCBool>) -> OSStatus {
        let list = UnsafeMutableAudioBufferListPointer(buffers)
        let channels = min(list.count, 2)
        if gain[0] == 0, gain[1] == 0, target[0] == 0, target[1] == 0 {
            for buffer in list { memset(buffer.mData, 0, Int(buffer.mDataByteSize)) }
            isSilence.pointee = true
            return noErr
        }

        let masterTarget = master
        for frame in 0..<frames {
            // Rampas de ganancia (fundidos) y suavizado del volumen.
            for i in 0..<2 where gain[i] != target[i] {
                gain[i] = gain[i] < target[i] ? min(gain[i] + step[i], target[i]) : max(gain[i] - step[i], target[i])
            }
            masterSmoothed += (masterTarget - masterSmoothed) * 0.0005
            swellPhase += swellStep
            if swellPhase > 2 * .pi { swellPhase -= 2 * .pi }
            let swell = 0.85 + 0.15 * sinf(swellPhase)
            // Curva perceptiva: el deslizador se siente lineal al oído.
            let level = masterSmoothed * masterSmoothed

            for c in 0..<channels {
                let w = white(c)

                // Ruido marrón: integración con fuga del ruido blanco.
                brown[c] = (brown[c] + 0.02 * w) / 1.02
                let brownOut = brown[c] * 3.2

                // Lluvia: ruido rosa (Kellet) filtrado en banda, con gotas sueltas.
                let p = pink + c * 7
                p[0] = 0.99886 * p[0] + w * 0.0555179
                p[1] = 0.99332 * p[1] + w * 0.0750759
                p[2] = 0.96900 * p[2] + w * 0.1538520
                p[3] = 0.86650 * p[3] + w * 0.3104856
                p[4] = 0.55000 * p[4] + w * 0.5329522
                p[5] = -0.7616 * p[5] - w * 0.0168980
                let pinkOut = (p[0] + p[1] + p[2] + p[3] + p[4] + p[5] + p[6] + w * 0.5362) * 0.11
                p[6] = w * 0.115926

                lowpass[c] += lpCoef * (pinkOut - lowpass[c])
                let hp = hpCoef * (highpass[c] + lowpass[c] - lastIn[c])
                lastIn[c] = lowpass[c]
                highpass[c] = hp

                if (white(c) + 1) * 0.5 < dropChance { dropEnv[c] = 0.6 + 0.4 * abs(white(c)) }
                dropEnv[c] *= dropDecay
                dropTone[c] += 0.35 * (w - dropTone[c])
                let rainOut = hp * 1.6 * swell + dropTone[c] * dropEnv[c] * 0.25

                let sample = (rainOut * gain[0] + brownOut * gain[1]) * level
                list[c].mData!.assumingMemoryBound(to: Float.self)[frame] = sample
            }
        }
        return noErr
    }
}
