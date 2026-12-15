import AppKit
import QuartzCore
import SwiftUI

// Indicadores vivos del notch cerrado: las barras que se mueven mientras suena música y el
// anillo del Pomodoro que avanza sin saltos.
//
// Los dos se animan con Core Animation: la app describe la animación una vez y la ejecuta el
// servidor de ventanas. El proceso no hace ningún trabajo por fotograma (una animación de
// SwiftUI, en cambio, recalcula la vista en cada refresco de pantalla, hasta 120 veces por
// segundo en un MacBook Pro).

/// `true` mientras se generan las capturas de depuración: `ImageRenderer` no dibuja vistas de
/// AppKit, así que entonces se usa una versión estática equivalente hecha en SwiftUI.
@MainActor var isRenderingSnapshot = false

// MARK: - Barras de música

/// Cuatro barras que suben y bajan mientras suena algo; en pausa se quedan como puntos.
/// Con «Reducir movimiento» activado, quietas a distintas alturas.
struct EqualizerBars: View {
    let isPlaying: Bool
    let color: NSColor

    static let size = CGSize(width: 14, height: 12)

    var body: some View {
        Group {
            if isRenderingSnapshot {
                StaticEqualizer(isPlaying: isPlaying, color: Color(nsColor: color))
            } else {
                EqualizerRepresentable(isPlaying: isPlaying, color: color)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityElement()
        .accessibilityLabel(isPlaying ? "Reproduciendo" : "En pausa")
    }
}

private struct EqualizerRepresentable: NSViewRepresentable {
    let isPlaying: Bool
    let color: NSColor

    func makeNSView(context: Context) -> EqualizerView { EqualizerView() }

    func updateNSView(_ view: EqualizerView, context: Context) {
        view.configure(playing: isPlaying, color: color)
    }
}

/// Alturas de cada barra, en fracción de la altura total.
private enum EqualizerShape {
    static let count = 4
    static let barWidth: CGFloat = 2
    static let gap: CGFloat = 2
    /// En reposo (Reducir movimiento): una silueta de onda reconocible.
    static let still: [CGFloat] = [0.45, 0.9, 0.65, 0.35]
    /// Recorrido de cada barra. Duraciones distintas y sin múltiplos comunes sencillos: las
    /// cuatro nunca se sincronizan y el movimiento no parece un bucle.
    static let keyframes: [[CGFloat]] = [
        [0.35, 0.85, 0.5, 1.0, 0.4, 0.7, 0.35],
        [0.7, 0.4, 1.0, 0.55, 0.9, 0.3, 0.7],
        [0.5, 1.0, 0.35, 0.8, 0.45, 0.95, 0.5],
        [0.3, 0.6, 0.9, 0.4, 0.75, 0.5, 0.3],
    ]
    static let durations: [CFTimeInterval] = [1.31, 1.07, 1.53, 1.19]
}

final class EqualizerView: NSView {
    private var bars: [CALayer] = []
    private var playing = false
    private var color = NSColor.white
    private var configured = false
    private var observers: [NSObjectProtocol] = []

    init() {
        super.init(frame: NSRect(origin: .zero, size: EqualizerBars.size))
        wantsLayer = true
        for _ in 0..<EqualizerShape.count {
            let bar = CALayer()
            bar.cornerRadius = EqualizerShape.barWidth / 2
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            layer?.addSublayer(bar)
            bars.append(bar)
        }
        // Un bucle infinito no tiene fase que corregir tras dormir: solo hace falta rehacerlo
        // si cambia «Reducir movimiento».
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart() }
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    }

    // Solo decora: los clics pasan al notch.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(playing: Bool, color: NSColor) {
        let changed = !configured || playing != self.playing || color != self.color
        configured = true
        self.playing = playing
        self.color = color
        if changed { apply(animatedChange: true) }
    }

    override func layout() {
        super.layout()
        let total = CGFloat(EqualizerShape.count) * EqualizerShape.barWidth
            + CGFloat(EqualizerShape.count - 1) * EqualizerShape.gap
        let originX = (bounds.width - total) / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            bar.position = CGPoint(
                x: originX + CGFloat(index) * (EqualizerShape.barWidth + EqualizerShape.gap) + EqualizerShape.barWidth / 2,
                y: bounds.midY
            )
        }
        CATransaction.commit()
        apply(animatedChange: false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // SwiftUI vuelve a colocar la vista al acabar una transición (escala o desenfoque): las
        // animaciones siguen puestas y no se tocan, o las barras darían un salto.
        if window != nil { apply(animatedChange: false) }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        bars.forEach { $0.contentsScale = scale }
    }

    /// Vuelve a poner las animaciones desde cero (al cambiar «Reducir movimiento»).
    private func restart() {
        bars.forEach { $0.removeAnimation(forKey: "wave") }
        apply(animatedChange: false)
    }

    private func apply(animatedChange: Bool) {
        guard bounds.height > 0 else { return }
        let height = bounds.height
        let width = EqualizerShape.barWidth
        let animate = playing && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        CATransaction.begin()
        CATransaction.setAnimationDuration(animatedChange ? 0.25 : 0)
        CATransaction.setDisableActions(!animatedChange)
        for (index, bar) in bars.enumerated() {
            bar.backgroundColor = color.withAlphaComponent(playing ? 0.95 : 0.5).cgColor
            if animate {
                // Ya en marcha: no se toca (solo el color, arriba).
                guard bar.animation(forKey: "wave") == nil else { continue }
                let values = EqualizerShape.keyframes[index].map { max(width, $0 * height) }
                // Valor de base: el primer fotograma de la onda. Al reanudar, la barra sube
                // hasta él desde donde estaba y entonces arranca la onda, sin saltos.
                var begin: CFTimeInterval = 0
                if animatedChange {
                    let current = bar.presentation()?.bounds.height ?? bar.bounds.height
                    CATransaction.setDisableActions(true)
                    bar.bounds = CGRect(x: 0, y: 0, width: width, height: current)
                    CATransaction.setDisableActions(false)
                    begin = bar.convertTime(CACurrentMediaTime(), from: nil) + 0.25
                }
                bar.bounds = CGRect(x: 0, y: 0, width: width, height: values[0])
                // Animación infinita que ejecuta el servidor de ventanas.
                let wave = CAKeyframeAnimation(keyPath: "bounds.size.height")
                wave.values = values
                wave.keyTimes = (0..<values.count).map { NSNumber(value: Double($0) / Double(values.count - 1)) }
                wave.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: values.count - 1)
                wave.duration = EqualizerShape.durations[index]
                wave.repeatCount = .infinity
                wave.isRemovedOnCompletion = false
                if begin > 0 { wave.beginTime = begin }
                // Barras de pocos píxeles: 30 fotogramas bastan y la pantalla puede bajar de 120 Hz.
                wave.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
                bar.add(wave, forKey: "wave")
            } else {
                // Quieta: donde estaba en pantalla, y desde ahí a su sitio con una transición corta.
                let current = bar.presentation()?.bounds.height ?? bar.bounds.height
                bar.removeAnimation(forKey: "wave")
                let target = playing ? height * EqualizerShape.still[index] : width
                if animatedChange {
                    CATransaction.setDisableActions(true)
                    bar.bounds = CGRect(x: 0, y: 0, width: width, height: current)
                    CATransaction.setDisableActions(false)
                }
                bar.bounds = CGRect(x: 0, y: 0, width: width, height: target)
            }
        }
        CATransaction.commit()
    }
}

/// Lo mismo, quieto y en SwiftUI, para las capturas.
private struct StaticEqualizer: View {
    let isPlaying: Bool
    let color: Color

    var body: some View {
        HStack(spacing: EqualizerShape.gap) {
            ForEach(0..<EqualizerShape.count, id: \.self) { index in
                Capsule()
                    .fill(color.opacity(isPlaying ? 0.95 : 0.5))
                    .frame(
                        width: EqualizerShape.barWidth,
                        height: isPlaying ? EqualizerBars.size.height * EqualizerShape.still[index] : EqualizerShape.barWidth
                    )
            }
        }
    }
}

// MARK: - Color de la carátula

/// Color de las barras sacado de la carátula, como hace el iPhone: el tono dominante, con
/// brillo suficiente para leerse sobre negro. Carátulas grises o sin carátula: blanco.
@MainActor
enum ArtworkTint {
    /// Guarda la imagen (no solo su dirección): otra carátula nueva podría ocupar la misma
    /// dirección de memoria y heredar el color de la anterior.
    private static var cache: (image: NSImage, color: NSColor)?

    static func color(for image: NSImage?) -> NSColor {
        let fallback = NSColor(white: 1, alpha: 0.85)
        guard let image else { return fallback }
        if let cache, cache.image === image { return cache.color }
        let color = compute(image) ?? fallback
        cache = (image, color)
        return color
    }

    private static func compute(_ image: NSImage) -> NSColor? {
        let side = 12
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            var rect = CGRect(x: 0, y: 0, width: side, height: side)
            guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: rect)
            return true
        }
        guard drawn else { return nil }

        // Media ponderada por saturación: un fondo gris grande no apaga el color principal.
        var red = 0.0, green = 0.0, blue = 0.0, weight = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3]) / 255
            guard alpha > 0.5 else { continue }
            let r = Double(pixels[index]) / 255 / alpha
            let g = Double(pixels[index + 1]) / 255 / alpha
            let b = Double(pixels[index + 2]) / 255 / alpha
            let maxC = max(r, g, b), minC = min(r, g, b)
            let saturation = maxC > 0 ? (maxC - minC) / maxC : 0
            let w = 0.05 + saturation * saturation * maxC
            red += r * w; green += g * w; blue += b * w; weight += w
        }
        guard weight > 0 else { return nil }
        let average = NSColor(srgbRed: red / weight, green: green / weight, blue: blue / weight, alpha: 1)

        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        average.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        guard saturation > 0.18 else { return nil }
        return NSColor(hue: hue, saturation: min(max(saturation, 0.45), 0.8), brightness: max(brightness, 0.9), alpha: 1)
    }
}

// MARK: - Anillo del Pomodoro

/// Anillo de progreso que avanza de forma continua mientras el Pomodoro corre: la animación
/// va de lo hecho ahora hasta el final del bloque, en tiempo real y lineal.
struct FocusRing: View {
    /// Fracción completada (0…1).
    let progress: Double
    /// Final del bloque si está corriendo; `nil` en pausa o terminado.
    let endDate: Date?
    /// Duración total del bloque, para saber a qué ritmo avanza.
    let total: TimeInterval
    let color: NSColor
    let side: CGFloat

    static let lineWidth: CGFloat = 2

    var body: some View {
        Group {
            if isRenderingSnapshot {
                ZStack {
                    Circle().stroke(.white.opacity(0.16), lineWidth: Self.lineWidth)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(Color(nsColor: color), style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            } else {
                FocusRingRepresentable(progress: progress, endDate: endDate, total: total, color: color)
            }
        }
        .frame(width: side, height: side)
    }
}

private struct FocusRingRepresentable: NSViewRepresentable {
    let progress: Double
    let endDate: Date?
    let total: TimeInterval
    let color: NSColor

    func makeNSView(context: Context) -> FocusRingView { FocusRingView() }

    func updateNSView(_ view: FocusRingView, context: Context) {
        view.configure(progress: progress, endDate: endDate, total: total, color: color)
    }
}

final class FocusRingView: NSView {
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()
    private var progress = 0.0
    private var endDate: Date?
    private var total: TimeInterval = 1
    private var observers: [NSObjectProtocol] = []

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for shape in [track, arc] {
            shape.fillColor = nil
            shape.lineWidth = FocusRing.lineWidth
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
        track.strokeColor = NSColor(white: 1, alpha: 0.16).cgColor
        // El reloj de Core Animation se detiene con el Mac dormido: al despertar se recoloca.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart() }
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(progress: Double, endDate: Date?, total: TimeInterval, color: NSColor) {
        // Solo si cambia (pausa y reanudación): cada asignación es una animación implícita.
        let cgColor = color.cgColor
        if arc.strokeColor != cgColor { arc.strokeColor = cgColor }
        let timingChanged = endDate != self.endDate || total != self.total
        self.progress = progress
        self.endDate = endDate
        self.total = max(total, 1)
        // Mientras corre, el anillo ya sabe adónde va: los latidos del reloj no lo tocan.
        if timingChanged || endDate == nil { apply() }
    }

    override func layout() {
        super.layout()
        let path = CGMutablePath()
        // Desde las 12 en el sentido del reloj (la capa tiene el eje y hacia arriba).
        path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: min(bounds.width, bounds.height) / 2,
                    startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [track, arc] {
            shape.frame = bounds
            shape.path = path
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { restart() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        track.contentsScale = scale
        arc.contentsScale = scale
    }

    private func restart() {
        arc.removeAnimation(forKey: "progress")
        apply()
    }

    private func apply() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.removeAnimation(forKey: "progress")
        if let endDate, endDate.timeIntervalSinceNow > 0 {
            let remaining = endDate.timeIntervalSinceNow
            let now = min(max(1 - remaining / total, 0), 1)
            arc.strokeEnd = 1 // al terminar se queda completo, hasta que el bloque se cierra
            let advance = CABasicAnimation(keyPath: "strokeEnd")
            advance.fromValue = now
            advance.toValue = 1
            advance.duration = remaining
            advance.timingFunction = CAMediaTimingFunction(name: .linear)
            // Avanza una fracción de píxel por segundo: con unos pocos fotogramas por segundo
            // basta, y la pantalla no se queda a 120 Hz durante todo el bloque.
            advance.preferredFrameRateRange = CAFrameRateRange(minimum: 1, maximum: 4, preferred: 2)
            arc.add(advance, forKey: "progress")
        } else {
            arc.strokeEnd = CGFloat(min(max(progress, 0), 1))
        }
        CATransaction.commit()
    }
}
