import AppKit
import Observation
import SwiftUI

/// Medidas fijas de la interfaz, en puntos. Todo cae en la rejilla de 4/8/12/16.
enum NotchMetrics {
    /// Ancho de cada ala lateral en reposo, cuando hay algo sonando.
    static let wingWidth: CGFloat = 26
    /// Franja que asoma por debajo del notch físico para la barra del Pomodoro.
    static let lipHeight: CGFloat = 4

    static let closedBottomRadius: CGFloat = 8
    static let closedTopRadius: CGFloat = 6
    static let openBottomRadius: CGFloat = 22
    static let openTopRadius: CGFloat = 10

    static let openWidth: CGFloat = 580
    /// Alto del contenido desplegado, sin contar la franja que ocupa el notch físico.
    static let openContentHeight: CGFloat = 124

    static let spring = Animation.spring(response: 0.30, dampingFraction: 0.86)
}

/// Posición del notch físico de una pantalla, en coordenadas globales de AppKit.
struct NotchGeometry: Equatable {
    let screenFrame: CGRect
    let notchRect: CGRect

    /// Devuelve `nil` si la pantalla no tiene notch (monitores externos, Macs sin muesca).
    init?(screen: NSScreen) {
        guard screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea else { return nil }
        let frame = screen.frame
        // Solo se usan los anchos: así da igual en qué sistema de coordenadas vengan las áreas.
        let width = frame.width - left.width - right.width
        let height = screen.safeAreaInsets.top
        guard width > 0, height > 0 else { return nil }
        screenFrame = frame
        notchRect = CGRect(x: frame.minX + left.width, y: frame.maxY - height, width: width, height: height)
    }
}

/// Lo que suena ahora mismo. Lo rellena `MediaController` (paso 2).
struct NowPlaying: Equatable {
    var title: String
    var artist: String
    var artwork: NSImage?
    var isPlaying: Bool
}

/// Estado compartido entre la ventana y la vista. Solo guarda datos: la lógica vive en
/// `NotchController` (ventana y ratón), `MediaController` y `FocusEngine`.
@Observable
final class NotchModel {
    var isExpanded = false
    /// `true` mientras dura la animación de cierre: la silueta no debe ocultarse hasta el final.
    var isCollapsing = false
    var notchSize = CGSize(width: 200, height: 32)

    var nowPlaying: NowPlaying?
    /// Lo conecta `MediaController`; la vista solo pide órdenes.
    @ObservationIgnored var mediaCommand: ((MediaCommand) -> Void)?
    /// Progreso 0…1 del Pomodoro en curso; `nil` si no hay ninguno.
    var focusProgress: Double?

    // MARK: - Geometría derivada

    /// Las alas solo aparecen mientras algo suena de verdad; en pausa el notch vuelve a su sitio.
    var hasWings: Bool { nowPlaying?.isPlaying == true }
    var hasLip: Bool { focusProgress != nil }

    /// Sin música ni Pomodoro, en reposo no se dibuja nada.
    var isIdle: Bool { !isExpanded && !isCollapsing && !hasWings && !hasLip }

    var closedSize: CGSize {
        CGSize(
            width: notchSize.width + (hasWings ? NotchMetrics.wingWidth * 2 : 0),
            height: notchSize.height + (hasLip ? NotchMetrics.lipHeight : 0)
        )
    }

    var openSize: CGSize {
        CGSize(width: NotchMetrics.openWidth, height: notchSize.height + NotchMetrics.openContentHeight)
    }

    var shapeSize: CGSize { isExpanded ? openSize : closedSize }

    func send(_ command: MediaCommand) { mediaCommand?(command) }

    /// Lienzo fijo de la ventana: cabe el estado abierto con sus curvas superiores.
    var canvasSize: CGSize {
        CGSize(width: openSize.width + NotchMetrics.openTopRadius * 2, height: openSize.height)
    }
}
