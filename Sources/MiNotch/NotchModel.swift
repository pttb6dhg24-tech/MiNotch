import AppKit
import Observation
import SwiftUI

/// Medidas fijas de la interfaz, en puntos. Todo cae en la rejilla de 4/8/12/16.
enum NotchMetrics {
    /// Ancho de cada ala lateral en reposo. Nunca se dibuja nada por debajo del notch: el
    /// estado cerrado vive entero dentro de la altura de la barra de menús.
    static let wingWidth: CGFloat = 26
    /// Ala algo más ancha cuando a la derecha va el tiempo restante del Pomodoro ("24m").
    static let timerWingWidth: CGFloat = 36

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
    /// Al pasar el ratón crece hacia los lados y un poco hacia abajo, y se redondea más: se
    /// nota que hay algo que pulsar o deslizar. Solo mientras el cursor está encima.
    static let peekGrowth: CGFloat = 12
    static let peekDrop: CGFloat = 6
    static let peekBottomRadius: CGFloat = 12
    static let peekSpring = Animation.spring(response: 0.26, dampingFraction: 0.72)
    /// Segundos que la música sigue en el notch tras pausarla, con las barras quietas.
    static let pausedLinger: TimeInterval = 8
    /// Al quedarse sin nada que enseñar, la silueta espera a que las alas se recojan dentro del
    /// notch y entonces se desvanece.
    static let retractFade = Animation.easeOut(duration: 0.2).delay(0.32)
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
    let displayID: CGDirectDisplayID?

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
        displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}

/// Lo que puede asomar en reposo, como las actividades en vivo de la Dynamic Island.
enum LiveActivity: Equatable {
    case media, timer
}

/// Qué enseña el notch cerrado. Con una sola actividad, sus dos alas son una única pieza
/// de información (como el modo compacto del iPhone); con dos, cada ala lleva la forma
/// mínima de una de ellas.
enum CompactLayout: Equatable {
    case none, media, timer, both
}

/// Lo que eligió el usuario con el gesto lateral. Dura hasta que cambia qué está activo.
enum CompactChoice: Equatable {
    case automatic, only(LiveActivity), hidden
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

    var nowPlaying: NowPlaying? {
        didSet {
            updateLinger(previous: oldValue)
            forgetChoiceIfActivitiesChanged()
        }
    }
    /// Recién pausada: la música sigue unos segundos en el notch. Pausar y reanudar no lo hace
    /// desaparecer y volver, y al irse se recoge con calma en vez de esfumarse.
    private(set) var mediaLingering = false { didSet { forgetChoiceIfActivitiesChanged() } }
    @ObservationIgnored private var lingerWork: DispatchWorkItem?
    /// Lo conecta `MediaController`; la vista solo pide órdenes.
    @ObservationIgnored var mediaCommand: ((MediaCommand) -> Void)?
    /// Progreso 0…1 del Pomodoro en curso; `nil` si no hay ninguno.
    var focusProgress: Double? { didSet { forgetChoiceIfActivitiesChanged() } }
    var focusPreset: FocusPreset = .focus25
    var focusRemaining: TimeInterval = FocusPreset.focus25.seconds
    var focusRunning = false
    /// Final del bloque mientras corre (`nil` en pausa o sin bloque): el anillo del notch
    /// cerrado avanza solo hasta esa hora, sin esperar a cada latido.
    var focusEndDate: Date?
    /// Sube en uno al terminar cada Pomodoro: dispara el pulso visual.
    var focusPulse = 0
    var isPulsing = false { didSet { forgetChoiceIfActivitiesChanged() } }
    var autoAmbient = false
    var ambientActive: Set<AmbientSound> = []
    var ambientVolume = 0.5
    @ObservationIgnored var focusActions = FocusActions()

    /// Volumen del sistema 0…1; `nil` si la salida actual no permite cambiarlo.
    var systemVolume: Double?
    var systemMuted = false
    @ObservationIgnored var volumeActions = VolumeActions()

    /// La pantalla con notch muestra ahora un espacio a pantalla completa.
    var inFullScreen = false
    /// Preferencia: en pantalla completa el notch cerrado no enseña nada.
    var hideInFullScreen = true
    /// Preferencia: abrir al dejar el ratón encima (si no, se abre con un clic).
    var openOnHover = false
    /// El cursor está sobre el notch cerrado: crece un poco, sin abrirse.
    var isPeeking = false
    /// `true` mientras encoge tras dejar de crecer: la silueta no se oculta hasta el final.
    var isUnpeeking = false
    /// Desplazamiento elástico del contenido mientras se arrastra el notch cerrado.
    var dragOffset: CGFloat = 0

    private(set) var compactChoice: CompactChoice = .automatic
    /// Actividades que había cuando se eligió: si cambian, se vuelve a lo automático.
    private var choiceActivities: [LiveActivity] = []

    // MARK: - Actividades y disposición compacta

    /// Las alas de música solo aparecen mientras algo suena de verdad.
    var activities: [LiveActivity] {
        var list: [LiveActivity] = []
        if nowPlaying?.isPlaying == true || (nowPlaying != nil && mediaLingering) { list.append(.media) }
        if focusProgress != nil || isPulsing { list.append(.timer) }
        return list
    }

    var effectiveChoice: CompactChoice {
        choiceActivities == activities ? compactChoice : .automatic
    }

    private func updateLinger(previous: NowPlaying?) {
        guard let nowPlaying, !nowPlaying.isPlaying else {
            // Suena, o ya no hay nada: sin espera.
            lingerWork?.cancel()
            lingerWork = nil
            if mediaLingering { mediaLingering = false }
            return
        }
        // Solo al pasar de sonar a pausa (una carátula que llega tarde no reinicia la cuenta).
        guard previous?.isPlaying == true else { return }
        lingerWork?.cancel()
        mediaLingering = true
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.endLinger() }
        }
        lingerWork = work
        // Hora de reloj, no de actividad: si se cierra la tapa justo después de pausar, la
        // espera no queda congelada hasta despertar.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + NotchMetrics.pausedLinger, execute: work)
    }

    private func endLinger() {
        lingerWork = nil
        // Si se había ocultado todo con el gesto, que siga oculto: que la música termine de
        // irse no debe destapar nada sin que el usuario haga nada.
        if compactChoice == .hidden && choiceActivities == activities {
            choiceActivities = activities.filter { $0 != .media }
        }
        mediaLingering = false
    }

    /// Lo elegido con el gesto vale mientras sigan activas las mismas cosas. En cuanto algo
    /// empieza o termina se olvida, para que no reaparezca horas después (otro Pomodoro, otra
    /// canción) con el notch oculto sin explicación.
    private func forgetChoiceIfActivitiesChanged() {
        guard compactChoice != .automatic, activities != choiceActivities else { return }
        compactChoice = .automatic
        choiceActivities = []
    }

    /// El gesto solo hace algo cuando su efecto se ve: hay más de una opción y ni el aviso de
    /// fin ni la pantalla completa mandan sobre la elección.
    var canCycleCompact: Bool {
        compactOptions.count > 1 && !isPulsing && !(inFullScreen && hideInFullScreen)
    }

    /// Opciones por las que pasa el gesto lateral, en orden.
    var compactOptions: [CompactChoice] {
        switch activities.count {
        case 0: return []
        case 1: return [.automatic, .hidden]
        default: return [.automatic, .only(.media), .only(.timer), .hidden]
        }
    }

    /// Avanza (o retrocede) a la siguiente forma de verse en reposo. Devuelve `false` si no
    /// hay nada que cambiar.
    @discardableResult
    func cycleCompact(forward: Bool) -> Bool {
        let options = compactOptions
        guard canCycleCompact else { return false }
        let index = options.firstIndex(of: effectiveChoice) ?? 0
        let next = (index + (forward ? 1 : options.count - 1)) % options.count
        compactChoice = options[next]
        choiceActivities = activities
        return true
    }

    var compactLayout: CompactLayout {
        // El aviso de fin del Pomodoro se ve siempre: es el único aviso y es mudo.
        // (Al empezar el aviso el Pomodoro ya terminó, así que la elección es la automática.)
        if isPulsing {
            let showMedia = activities.contains(.media) && !(inFullScreen && hideInFullScreen)
            return showMedia ? .both : .timer
        }
        if inFullScreen && hideInFullScreen { return .none }
        let current = activities
        let shown: [LiveActivity]
        switch effectiveChoice {
        case .automatic: shown = current
        case .only(let activity): shown = current.contains(activity) ? [activity] : current
        case .hidden: shown = []
        }
        switch (shown.contains(.media), shown.contains(.timer)) {
        case (true, true): return .both
        case (true, false): return .media
        case (false, true): return .timer
        case (false, false): return .none
        }
    }

    var wingWidth: CGFloat {
        switch compactLayout {
        case .none: return 0
        case .timer: return NotchMetrics.timerWingWidth
        case .media, .both: return NotchMetrics.wingWidth
        }
    }

    // MARK: - Geometría derivada

    /// Sin nada que enseñar, en reposo no se dibuja nada.
    var isIdle: Bool { !isExpanded && !isCollapsing && !isPeeking && !isUnpeeking && compactLayout == .none }

    /// En reposo mide lo que el notch de alto y nunca invade las ventanas; solo con el cursor
    /// encima baja unos puntos, como respuesta al ratón.
    var closedSize: CGSize {
        let peek = isPeeking ? NotchMetrics.peekGrowth : 0
        return CGSize(width: notchSize.width + (wingWidth + peek) * 2,
                      height: notchSize.height + (isPeeking ? NotchMetrics.peekDrop : 0))
    }

    /// Zona donde se reconoce el gesto lateral: el notch con alas aunque estén ocultas, para
    /// poder volver a mostrarlas.
    var gestureSize: CGSize {
        CGSize(width: notchSize.width + max(wingWidth + NotchMetrics.peekGrowth, NotchMetrics.timerWingWidth) * 2,
               height: notchSize.height)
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
