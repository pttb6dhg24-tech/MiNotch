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

    /// Espacio alrededor del panel abierto para su sombra.
    static let shadowMargin: CGFloat = 24

    static let spring = Animation.spring(response: 0.30, dampingFraction: 0.86)
}

/// Órdenes del volumen del sistema. Las conecta `SystemVolume`.
struct VolumeActions {
    var set: (Double) -> Void = { _ in }
    var toggleMute: () -> Void = {}
}

/// Órdenes del Pomodoro y del sonido ambiental. Las conecta `FocusEngine`.
struct FocusActions {
    var toggleRun: () -> Void = {}
    var reset: () -> Void = {}
    var select: (FocusPreset) -> Void = { _ in }
    var setAutoAmbient: (Bool) -> Void = { _ in }
    var toggleSound: (AmbientSound) -> Void = { _ in }
    var setVolume: (Double) -> Void = { _ in }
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
    var focusPreset: FocusPreset = .focus25
    var focusRemaining: TimeInterval = FocusPreset.focus25.seconds
    var focusRunning = false
    /// Sube en uno al terminar cada Pomodoro: dispara el pulso visual.
    var focusPulse = 0
    var isPulsing = false
    var autoAmbient = false
    var ambientActive: Set<AmbientSound> = []
    var ambientVolume = 0.5
    @ObservationIgnored var focusActions = FocusActions()

    /// Volumen del sistema 0…1; `nil` si la salida actual no permite cambiarlo.
    var systemVolume: Double?
    var systemMuted = false
    @ObservationIgnored var volumeActions = VolumeActions()

    // MARK: - Geometría derivada

    /// Las alas solo aparecen mientras algo suena de verdad; en pausa el notch vuelve a su sitio.
    var hasWings: Bool { nowPlaying?.isPlaying == true }
    var hasLip: Bool { focusProgress != nil || isPulsing }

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

    /// Lienzo fijo de la ventana: cabe el estado abierto con sus curvas superiores y su sombra.
    var canvasSize: CGSize {
        CGSize(
            width: openSize.width + NotchMetrics.openTopRadius * 2 + NotchMetrics.shadowMargin * 2,
            height: openSize.height + NotchMetrics.shadowMargin
        )
    }
}
