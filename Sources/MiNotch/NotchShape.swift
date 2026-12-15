import SwiftUI

/// Silueta del notch: cuerpo con esquinas inferiores continuas y dos curvas cóncavas arriba
/// que lo funden con el bisel. Las curvas superiores quedan FUERA del rectángulo de la vista
/// (a izquierda y derecha), así el rectángulo coincide con el cuerpo y el notch físico.
///
/// La esquina continua se aproxima con una cúbica que empieza 1,528 × radio antes del vértice,
/// igual que el `RoundedRectangle(style: .continuous)` de Apple, pero aquí hace falta el
/// contorno abierto para poder trazar el borde sin dibujar el lado superior.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    /// `false` deja el contorno abierto por arriba (para el borde).
    var closed = true

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let t = max(0, min(topRadius, rect.height / 2))
        // Tramo que ocupa la curva continua en cada lado, limitado por el tamaño disponible.
        let span = max(0, min(bottomRadius * 1.528, rect.width / 2, rect.height - t))
        // Puntos de control a un 18 % del tramo: el vértice queda donde lo pondría un arco
        // circular del mismo radio, pero la curvatura entra y sale de forma gradual.
        let k = span * 0.18

        var p = Path()
        p.move(to: CGPoint(x: rect.minX - t, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY + t),
                       control: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - span))
        p.addCurve(to: CGPoint(x: rect.minX + span, y: rect.maxY),
                   control1: CGPoint(x: rect.minX, y: rect.maxY - k),
                   control2: CGPoint(x: rect.minX + k, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - span, y: rect.maxY))
        p.addCurve(to: CGPoint(x: rect.maxX, y: rect.maxY - span),
                   control1: CGPoint(x: rect.maxX - k, y: rect.maxY),
                   control2: CGPoint(x: rect.maxX, y: rect.maxY - k))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + t))
        p.addQuadCurve(to: CGPoint(x: rect.maxX + t, y: rect.minY),
                       control: CGPoint(x: rect.maxX, y: rect.minY))
        if closed { p.closeSubpath() }
        return p
    }
}
