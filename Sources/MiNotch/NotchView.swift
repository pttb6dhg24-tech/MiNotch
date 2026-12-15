import SwiftUI

/// Vista raíz. Ocupa un lienzo fijo (el del estado abierto) y dibuja la silueta arriba y
/// centrada; lo que queda fuera de la silueta es transparente y, con el notch cerrado, la
/// ventana además ignora el ratón.
struct NotchView: View {
    let model: NotchModel

    var body: some View {
        let expanded = model.isExpanded
        let size = model.shapeSize
        // Al arrastrar el notch cerrado, la silueta se estira hacia ese lado tanto como se mueve
        // el contenido: el borde de fuera acompaña y nada queda recortado.
        let stretch = expanded ? 0 : model.dragOffset
        let shape = NotchShape(
            topRadius: expanded ? NotchMetrics.openTopRadius : NotchMetrics.closedTopRadius,
            bottomRadius: expanded ? NotchMetrics.openBottomRadius
                : (model.isPeeking ? NotchMetrics.peekBottomRadius : NotchMetrics.closedBottomRadius)
        )

        ZStack(alignment: .top) {
            shape
                .fill(Color.black)
                // Al desplegarse, una sombra suave lo despega del contenido de debajo y un filo
                // claro muy fino dibuja el contorno sobre fondos oscuros. Ninguno de los dos
                // toca el borde superior, donde se funde con el bisel.
                .shadow(color: .black.opacity(expanded ? 0.45 : 0), radius: 14, y: 6)
                .overlay {
                    // Abierto, o con el cursor encima: así se distingue también sobre una barra
                    // de menús oscura, donde negro sobre negro no se vería.
                    if expanded || model.isPeeking {
                        NotchShape(topRadius: shape.topRadius, bottomRadius: shape.bottomRadius, closed: false)
                            .stroke(Color.white.opacity(expanded ? 0.14 : 0.18), lineWidth: 0.5)
                            .transition(.opacity)
                    }
                }
                .frame(width: size.width + abs(stretch), height: size.height)
                .offset(x: stretch / 2)

            // El contenido tiene SIEMPRE su tamaño final: lo único que cambia en cada fotograma
            // es la máscara. Así la animación no recalcula el layout de textos y botones, solo
            // recorta (operación de composición, sin trabajo en la CPU por fotograma).
            ZStack(alignment: .top) {
                if expanded {
                    ExpandedContent(model: model)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)),
                            removal: .opacity.animation(.easeIn(duration: 0.08))
                        ))
                } else {
                    ClosedContent(model: model)
                        .transition(.opacity.animation(.easeOut(duration: 0.12)))
                }
            }
            .frame(width: model.canvasSize.width, height: model.canvasSize.height, alignment: .top)
            .mask(alignment: .top) {
                Rectangle()
                    .frame(width: size.width + abs(stretch), height: size.height)
                    .offset(x: stretch / 2)
            }
        }
        // Aparece de golpe (si la opacidad siguiera al muelle, el negro se vería translúcido
        // mientras crece). Al quedarse sin nada, primero las alas se recogen dentro del notch y
        // solo entonces se desvanece: ya no se ve más que el propio notch.
        .animation(model.isIdle ? NotchMetrics.retractFade : nil) { $0.opacity(model.isIdle ? 0 : 1) }
        .frame(width: model.canvasSize.width, height: model.canvasSize.height, alignment: .top)
        .animation(NotchMetrics.spring, value: expanded)
        .animation(NotchMetrics.spring, value: model.compactLayout)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Cerrado

/// Reposo. Todo cabe en la altura del notch: nada cuelga sobre las ventanas.
/// - Música: carátula a la izquierda, indicador a la derecha.
/// - Pomodoro: anillo de progreso a la izquierda, tiempo restante a la derecha.
/// - Las dos: carátula a la izquierda y anillo con los minutos a la derecha.
private struct ClosedContent: View {
    let model: NotchModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = model.compactLayout
        let wing = model.wingWidth
        HStack(spacing: 0) {
            leading(layout)
                .frame(width: wing)
            Spacer(minLength: 0)
            trailing(layout)
                .frame(width: wing)
        }
        .id(layout)
        // Como la isla del iPhone: lo que sale se encoge hacia el centro y se desenfoca; lo
        // que entra, al revés, un instante después de que las alas empiecen a abrirse.
        // Con «Reducir movimiento», solo un fundido.
        .transition(reduceMotion ? AnyTransition.opacity.animation(.easeOut(duration: 0.15)) : .asymmetric(
            insertion: .modifier(active: Absorb(amount: 1), identity: Absorb(amount: 0))
                .animation(.easeOut(duration: 0.22).delay(0.06)),
            removal: .modifier(active: Absorb(amount: 1), identity: Absorb(amount: 0))
                .animation(.easeIn(duration: 0.16))
        ))
        // Fuera de la identidad: la vista que sale y la que entra se mueven juntas.
        // Sigue al arrastre con resistencia; la silueta se estira lo mismo (ver NotchView).
        .offset(x: model.dragOffset)
        // Centrado en lo que mida: al crecer, el contenido baja con la silueta.
        .frame(width: model.closedSize.width, height: model.closedSize.height)
        .overlay(alignment: .bottom) {
            // Agarre, como el de las hojas de iOS: se puede pulsar.
            if model.isPeeking {
                Capsule()
                    .fill(.white.opacity(0.35))
                    .frame(width: 28, height: 3)
                    .padding(.bottom, 3)
                    .transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private func leading(_ layout: CompactLayout) -> some View {
        switch layout {
        case .media, .both:
            ArtworkView(image: model.nowPlaying?.artwork, side: 18, radius: 4)
        case .timer:
            TimerRing(model: model, side: 16, showsMinutes: false)
        case .none:
            EmptyView()
        }
    }

    @ViewBuilder
    private func trailing(_ layout: CompactLayout) -> some View {
        switch layout {
        case .media:
            PlaybackIndicator(nowPlaying: model.nowPlaying)
        case .timer:
            CompactTime(model: model)
        case .both:
            TimerRing(model: model, side: 20, showsMinutes: true)
        case .none:
            EmptyView()
        }
    }
}

/// Encogido, desenfocado y transparente (`amount` 1) o normal (0): cómo entra y sale el
/// contenido del notch cerrado.
private struct Absorb: ViewModifier {
    let amount: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(1 - 0.25 * amount)
            .blur(radius: 3 * amount)
            .opacity(1 - amount)
    }
}

/// Barras que bailan mientras suena algo, del color de la carátula; en pausa, puntos quietos.
/// Las anima Core Animation: la app no trabaja por fotograma (ver LiveIndicators.swift).
private struct PlaybackIndicator: View {
    let nowPlaying: NowPlaying?

    var body: some View {
        EqualizerBars(
            isPlaying: nowPlaying?.isPlaying == true,
            color: ArtworkTint.color(for: nowPlaying?.artwork)
        )
    }
}

extension FocusPreset {
    /// Naranja para concentrarse, verde para el descanso: el mismo código que el reloj de Apple.
    var tint: Color { Color(nsColor: nsTint) }
    var nsTint: NSColor {
        isBreak ? NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1) : NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1)
    }
}

/// Minutos que quedan ("24m"); el último minuto, en segundos ("0:42").
private func compactTime(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds))
    return total >= 60 ? "\((total + 59) / 60)m" : String(format: "0:%02d", total)
}

/// Anillo de progreso del Pomodoro. Con `showsMinutes`, lleva dentro el número de minutos
/// (forma mínima, cuando comparte el notch con la música).
private struct TimerRing: View {
    let model: NotchModel
    let side: CGFloat
    let showsMinutes: Bool

    var body: some View {
        let pulsing = model.isPulsing
        let tint = model.focusPreset.tint
        let paused = !model.focusRunning && !pulsing
        let progress = pulsing ? 1 : min(max(model.focusProgress ?? 0, 0), 1)
        let total = max(0, Int(model.focusRemaining))

        ZStack {
            // Avanza de forma continua mientras corre; en pausa, quieto y más apagado.
            FocusRing(
                progress: progress,
                endDate: pulsing ? nil : model.focusEndDate,
                total: model.focusPreset.seconds,
                color: model.focusPreset.nsTint.withAlphaComponent(paused ? 0.45 : 1),
                side: side
            )
            if pulsing && showsMinutes {
                Image(systemName: "checkmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(tint)
            } else if showsMinutes {
                // Siempre minutos (el último minuto se lee "1"): el anillo ya enseña lo que falta.
                Text("\((total + 59) / 60)")
                    .font(.system(size: 8.5, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(paused ? 0.5 : 0.95))
                    .minimumScaleFactor(0.7)
            }
        }
        .frame(width: side, height: side)
        .modifier(Pulse(active: pulsing))
        .accessibilityElement()
        .accessibilityLabel(pulsing ? "Pomodoro terminado" : "Pomodoro")
        .accessibilityValue(pulsing ? "" : spokenTime(total: total, paused: paused))
    }
}

private func spokenTime(total: Int, paused: Bool) -> String {
    let minutes = (total + 59) / 60
    let time = total >= 60
        ? "\(minutes) \(minutes == 1 ? "minuto" : "minutos")"
        : "\(total) \(total == 1 ? "segundo" : "segundos")"
    return paused ? "En pausa, quedan \(time)" : "Quedan \(time)"
}

/// Tiempo restante en el ala derecha.
private struct CompactTime: View {
    let model: NotchModel

    var body: some View {
        Group {
            if model.isPulsing {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(model.focusPreset.tint)
            } else {
                Text(compactTime(model.focusRemaining))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(model.focusRunning ? 0.92 : 0.5))
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.easeOut(duration: 0.25), value: model.focusRemaining)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .modifier(Pulse(active: model.isPulsing))
        .accessibilityHidden(true) // ya lo cuenta el anillo
    }
}

/// Fin del Pomodoro: se ilumina y se apaga mientras dura el aviso. Sin sonido.
private struct Pulse: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content.phaseAnimator([1.0, 0.2]) { view, phase in
                view.opacity(phase)
            } animation: { _ in .easeInOut(duration: 0.6) }
        } else {
            content
        }
    }
}

// MARK: - Abierto

private struct ExpandedContent: View {
    let model: NotchModel

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                MediaRow(model: model)
                VStack(alignment: .leading, spacing: 8) {
                    SystemVolumeRow(model: model)
                    AmbientControls(model: model)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(width: 0.5)
                .padding(.vertical, 2)

            FocusPanel(model: model)
                .frame(width: 188)
        }
        .padding(.horizontal, 20)
        .padding(.top, model.notchSize.height + 8)
        .padding(.bottom, 16)
        .frame(width: model.openSize.width, height: model.openSize.height, alignment: .top)
    }
}

private struct MediaRow: View {
    let model: NotchModel

    var body: some View {
        let nowPlaying = model.nowPlaying
        HStack(spacing: 12) {
            ArtworkView(image: nowPlaying?.artwork, side: 44, radius: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text(nowPlaying?.title ?? "Nada en reproducción")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(nowPlaying == nil ? 0.5 : 0.95))
                if let artist = nowPlaying?.artist, !artist.isEmpty {
                    Text(artist)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                Button { model.send(.previous) } label: { Image(systemName: "backward.fill") }
                    .buttonStyle(IconButtonStyle(size: 24, symbolSize: 11))
                    .accessibilityLabel("Anterior")
                Button { model.send(.playPause) } label: {
                    Image(systemName: nowPlaying?.isPlaying == true ? "pause.fill" : "play.fill")
                        .contentTransition(.symbolEffect(.replace))
                }
                    .buttonStyle(IconButtonStyle(size: 28, symbolSize: 14))
                    .accessibilityLabel(nowPlaying?.isPlaying == true ? "Pausar" : "Reproducir")
                Button { model.send(.next) } label: { Image(systemName: "forward.fill") }
                    .buttonStyle(IconButtonStyle(size: 24, symbolSize: 11))
                    .accessibilityLabel("Siguiente")
            }
            .disabled(nowPlaying == nil)
        }
        .frame(height: 44)
    }
}

/// Volumen del sistema, en tiempo real en los dos sentidos. El icono silencia.
private struct SystemVolumeRow: View {
    let model: NotchModel

    private var symbol: String {
        guard let volume = model.systemVolume, !model.systemMuted, volume > 0 else { return "speaker.slash.fill" }
        switch volume {
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    var body: some View {
        let actions = model.volumeActions
        let available = model.systemVolume != nil
        HStack(spacing: 8) {
            Button { actions.toggleMute() } label: {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 16, height: 14, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.systemMuted ? "Activar sonido" : "Silenciar")

            ThinSlider(value: Binding(
                get: { model.systemMuted ? 0 : (model.systemVolume ?? 0) },
                set: { actions.set($0) }
            ))
            .accessibilityLabel("Volumen del sistema")
        }
        .frame(height: 14)
        .disabled(!available)
        .help(available ? "Volumen del Mac" : "La salida de audio actual no permite cambiar el volumen")
    }
}

/// Lluvia y ruido marrón con su propio volumen, independiente del del sistema.
private struct AmbientControls: View {
    let model: NotchModel

    var body: some View {
        let actions = model.focusActions
        let anyOn = !model.ambientActive.isEmpty
        HStack(spacing: 8) {
            Button { actions.toggleSound(.rain) } label: { ChipLabel(symbol: "cloud.rain.fill", text: "Lluvia") }
                .buttonStyle(ChipButtonStyle(isOn: model.ambientActive.contains(.rain)))
            Button { actions.toggleSound(.brown) } label: { ChipLabel(symbol: "waveform", text: "Ruido marrón") }
                .buttonStyle(ChipButtonStyle(isOn: model.ambientActive.contains(.brown)))
            ThinSlider(value: Binding(get: { model.ambientVolume }, set: { actions.setVolume($0) }))
                .frame(height: 14)
                .opacity(anyOn ? 1 : 0.45)
                .padding(.leading, 4)
                .accessibilityLabel("Volumen del sonido ambiental")
                .help("Volumen del sonido ambiental")
        }
        .frame(height: 22)
    }
}

/// Pomodoro: tiempo restante, iniciar/pausar, reiniciar, duración y auto-ambiente.
private struct FocusPanel: View {
    let model: NotchModel

    var body: some View {
        let actions = model.focusActions
        let preset = model.focusPreset
        let started = model.focusProgress != nil
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(preset.isBreak ? "Descanso" : "Enfoque")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                    Group {
                        if model.isPulsing {
                            // Fin del bloque con el panel abierto: el reloj parpadea, sin sonido.
                            TimerText(seconds: model.focusRemaining, dimmed: false)
                                .phaseAnimator([1.0, 0.25]) { content, phase in content.opacity(phase) }
                                    animation: { _ in .easeInOut(duration: 0.6) }
                        } else {
                            TimerText(seconds: model.focusRemaining, dimmed: started && !model.focusRunning)
                        }
                    }
                }
                Spacer(minLength: 0)
                Button { actions.reset() } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(IconButtonStyle(size: 24, symbolSize: 11))
                    .disabled(!started)
                    .accessibilityLabel("Reiniciar")
                Button { actions.toggleRun() } label: {
                    Image(systemName: model.focusRunning ? "pause.fill" : "play.fill")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(IconButtonStyle(size: 28, symbolSize: 13, filled: true))
                .accessibilityLabel(model.focusRunning ? "Pausar" : "Iniciar")
            }
            .frame(height: 44)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(FocusPreset.allCases) { option in
                        Button { actions.select(option) } label: { Text(option.label).monospacedDigit() }
                            .buttonStyle(ChipButtonStyle(isOn: option == preset))
                            .disabled(model.focusRunning && option != preset)
                            .accessibilityLabel(option.isBreak ? "Descanso de 5 minutos" : "Enfoque de \(option.rawValue) minutos")
                    }
                }
                .frame(height: 22)

                HStack(spacing: 8) {
                    Text("Auto-ambiente")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .help("Al empezar un enfoque, pone el último sonido ambiental. Nunca por los altavoces del Mac: solo con auriculares o altavoces externos, y se apaga si la salida vuelve a los altavoces.")
                    Spacer(minLength: 0)
                    MiniSwitch(
                        isOn: Binding(get: { model.autoAmbient }, set: { actions.setAutoAmbient($0) }),
                        label: "Auto-ambiente"
                    )
                }
                .frame(height: 14)
            }
        }
    }
}

private struct TimerText: View {
    let seconds: TimeInterval
    let dimmed: Bool

    var body: some View {
        let total = max(0, Int(seconds))
        Text(String(format: "%02d:%02d", total / 60, total % 60))
            .font(.system(size: 26, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(dimmed ? 0.55 : 0.95))
            .contentTransition(.numericText(countsDown: true))
            .animation(.easeOut(duration: 0.2), value: total)
    }
}

// MARK: - Piezas

struct ArtworkView: View {
    let image: NSImage?
    let side: CGFloat
    let radius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                shape.fill(.white.opacity(0.08))
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: side * 0.4, weight: .medium))
                            .foregroundStyle(.white.opacity(0.3))
                    }
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}

private struct ChipLabel: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
            Text(text)
        }
    }
}

/// Botón redondo de icono: área de pulsación generosa y respuesta discreta al pasar y pulsar.
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat
    var symbolSize: CGFloat
    var filled = false

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, size: size, symbolSize: symbolSize, filled: filled)
    }

    private struct Styled: View {
        let configuration: Configuration
        let size: CGFloat
        let symbolSize: CGFloat
        let filled: Bool
        @Environment(\.isEnabled) private var isEnabled
        @StateObject private var hover = HoverState()

        var body: some View {
            configuration.label
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(filled ? Color.black : Color.white)
                .frame(width: size, height: size)
                .background {
                    Circle().fill(filled ? Color.white : Color.white.opacity(hover.isOn ? 0.10 : 0))
                }
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 0.95) : 0.3)
                .scaleEffect(configuration.isPressed ? 0.92 : 1)
                .contentShape(Circle())
                .onHover { hover.isOn = $0 && isEnabled }
                .animation(.easeOut(duration: 0.12), value: hover.isOn)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

/// Píldora compacta para los sonidos ambientales y las duraciones del Pomodoro.
struct ChipButtonStyle: ButtonStyle {
    var isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, isOn: isOn)
    }

    private struct Styled: View {
        let configuration: Configuration
        let isOn: Bool
        @Environment(\.isEnabled) private var isEnabled
        @StateObject private var hover = HoverState()

        var body: some View {
            configuration.label
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(isOn ? 0.95 : 0.7))
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background {
                    Capsule().fill(.white.opacity(isOn ? 0.16 : (hover.isOn ? 0.10 : 0.06)))
                }
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
                .contentShape(Capsule())
                .onHover { hover.isOn = $0 && isEnabled }
                .animation(.easeOut(duration: 0.12), value: hover.isOn)
                .animation(.easeOut(duration: 0.12), value: isOn)
        }
    }
}

/// Deslizador fino (pista de 3 pt) que encaja con el resto de la interfaz mejor que el de Aqua.
struct ThinSlider: View {
    @Binding var value: Double
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let x = CGFloat(min(max(value, 0), 1)) * width
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14)).frame(height: 3)
                Capsule().fill(.white.opacity(0.85)).frame(width: max(3, x), height: 3)
                Circle().fill(.white)
                    .frame(width: 10, height: 10)
                    .offset(x: min(max(0, x - 5), width - 10))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard width > 0 else { return }
                value = Double(min(max(drag.location.x / width, 0), 1))
            })
        }
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityElement()
        .accessibilityValue("\(Int((value * 100).rounded())) %")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + 0.1, 1)
            case .decrement: value = max(value - 0.1, 0)
            @unknown default: break
            }
        }
    }
}

/// Interruptor dibujado en SwiftUI. El `Toggle(.switch)` nativo es un NSSwitch de AppKit:
/// crearlo cada vez que se abre el notch cuesta un fotograma justo al empezar la animación.
struct MiniSwitch: View {
    @Binding var isOn: Bool
    let label: String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(.white.opacity(isOn ? 0.85 : 0.16))
                Circle()
                    .fill(isOn ? Color.black : Color.white)
                    .frame(width: 10, height: 10)
                    .padding(2)
            }
            .frame(width: 24, height: 14)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .animation(.easeOut(duration: 0.15), value: isOn)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "Activado" : "Desactivado")
        .accessibilityAddTraits(.isToggle)
    }
}

/// Estado de "ratón encima" de un botón. Va en un objeto observable y no en `@State`:
/// con las Command Line Tools (sin Xcode) las macros de SwiftUI no están disponibles.
final class HoverState: ObservableObject {
    @Published var isOn = false
}
