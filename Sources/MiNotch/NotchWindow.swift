import AppKit
import Observation
import SwiftUI

/// Panel sin bordes por encima de la barra de menús. No activa la app ni se queda con el
/// teclado: los clics llegan a sus botones sin quitar el foco a la app que estés usando.
final class NotchPanel: NSPanel {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Ojo: `isFloatingPanel = true` devolvería el nivel a `.floating`; no se usa.
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        // `.stationary` evita que se deslice con Mission Control o al cambiar de espacio.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// AppKit empuja las ventanas por debajo de la barra de menús; esta tiene que cubrirla.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Vista anfitriona que acepta el primer clic (la app nunca está activa) y avisa cuando el
/// ratón entra o sale de la ventana mientras esta lo recibe.
final class NotchHostingView<Content: View>: NSHostingView<Content> {
    var onHover: ((Bool) -> Void)?
    private var hoverArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(false)
    }
}

/// Coloca el panel sobre el notch, decide cuándo se abre y se cierra y gestiona el ratón.
///
/// La ventana mide siempre lo que el estado abierto, así la animación ocurre entera dentro de
/// SwiftUI sin redimensionar la ventana. Para no tapar la barra de menús:
/// - cerrado, `ignoresMouseEvents = true`: todos los clics pasan a lo que haya debajo y el
///   paso del ratón se detecta con un monitor global (solo despierta al mover el ratón);
/// - con el cursor sobre el notch cerrado, la ventana recibe el ratón solo en esa zona: crece
///   un poco para avisar de que reacciona, un clic lo abre y dos dedos de lado cambian lo que
///   enseña. Abrir al dejar el ratón encima es opcional (`openOnHover`);
/// - abierto, la ventana recibe el ratón, y cualquier clic fuera de ella la cierra.
@MainActor
final class NotchController {
    private static let hoverDelay: TimeInterval = 0.15
    private static let collapseDelay: TimeInterval = 0.12

    let model: NotchModel
    private let panel = NotchPanel()
    private var geometry: NotchGeometry?

    private var moveMonitors: [Any] = []
    private var scrollMonitors: [Any] = []
    private var swipeX: CGFloat = 0
    private var swipeY: CGFloat = 0
    private var swipeDone = false
    private let fullScreen = FullScreenWatcher()
    private var clickMonitor: Any?
    private var localClickMonitor: Any?
    private var pressMonitor: Any?
    /// Pulsación en curso sobre el notch cerrado: dónde empezó y si ya hizo un cambio.
    private var press: (start: CGPoint, changed: Bool)?
    private static let dragCommit: CGFloat = 30
    private static let clickSlop: CGFloat = 6
    private var peekGeneration = 0
    private var expandWork: DispatchWorkItem?
    private var collapseWork: DispatchWorkItem?
    /// Abierto con el atajo: no se cierra al no tener el ratón encima hasta que el ratón entre
    /// y vuelva a salir, o se pulse fuera, o se repita el atajo.
    private var pinned = false
    /// Se cerró con el atajo teniendo el cursor encima: el paso del ratón no reabre hasta salir.
    private var hoverSuppressed = false

    /// Avisa al abrir y cerrar (el motor multimedia ajusta su frecuencia de consulta).
    var onExpandedChange: ((Bool) -> Void)?

    init(model: NotchModel) {
        self.model = model

        let host = NotchHostingView(rootView: NotchView(model: model))
        host.sizingOptions = [] // la ventana manda; SwiftUI no la redimensiona
        host.onHover = { [weak self] inside in self?.hostHover(inside) }
        panel.contentView = host

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        // Pulsar sobre el notch cerrado (la ventana solo recibe el ratón con el cursor encima):
        // soltar sin moverse lo abre; arrastrar hacia un lado cambia lo que enseña.
        pressMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handlePress(event) ? nil : event
        }
        observeZone()
        fullScreen.onChange = { [weak self] value in
            withAnimation(NotchMetrics.spring) { self?.model.inFullScreen = value }
        }
        layout()
    }

    var isAvailable: Bool { geometry != nil }

    // MARK: - Pantallas

    @objc private func screensChanged() {
        layout()
    }

    /// Prefiere la pantalla principal si tiene notch; si no, la integrada aunque no sea la
    /// principal. Si ninguna lo tiene (pantalla cerrada con un monitor externo), se oculta.
    private static func notchedScreen() -> NotchGeometry? {
        if let main = NSScreen.main, let geo = NotchGeometry(screen: main) { return geo }
        return NSScreen.screens.lazy.compactMap(NotchGeometry.init(screen:)).first
    }

    private func layout() {
        guard let geo = Self.notchedScreen() else {
            geometry = nil
            setExpanded(false, animated: false)
            removeMoveMonitors()
            removeScrollMonitors()
            fullScreen.watch(display: nil)
            panel.orderOut(nil)
            return
        }
        geometry = geo
        fullScreen.watch(display: geo.displayID)
        model.notchSize = geo.notchRect.size

        let canvas = model.canvasSize
        let frame = CGRect(
            x: (geo.notchRect.midX - canvas.width / 2).rounded(),
            y: geo.screenFrame.maxY - canvas.height,
            width: canvas.width,
            height: canvas.height
        )
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        installMoveMonitors()
    }

    // MARK: - Zonas activas (coordenadas de pantalla)

    /// ¿Está el punto sobre la silueta de ese tamaño? El borde superior cuenta (el cursor
    /// pegado arriba está justo en `maxY`), pero nada por encima: ahí empezaría otra pantalla
    /// colocada encima del portátil. `margin` amplía a los lados y por debajo.
    private func hits(_ point: CGPoint, size: CGSize, margin: CGFloat = 0) -> Bool {
        guard let geo = geometry else { return false }
        let top = geo.screenFrame.maxY
        let halfWidth = size.width / 2 + margin
        return point.y <= top
            && point.y >= top - size.height - margin
            && abs(point.x - geo.notchRect.midX) <= halfWidth
    }

    private func overClosed(_ point: CGPoint) -> Bool { hits(point, size: model.closedSize) }
    private func overGestureZone(_ point: CGPoint) -> Bool { hits(point, size: model.gestureSize) }
    private func overOpen(_ point: CGPoint, margin: CGFloat = 4) -> Bool {
        hits(point, size: model.openSize, margin: margin)
    }

    // MARK: - Ratón

    private func installMoveMonitors() {
        guard moveMonitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            self?.mouseMoved()
        }) { moveMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.mouseMoved()
            return event
        }) { moveMonitors.append(local) }
    }

    private func removeMoveMonitors() {
        moveMonitors.forEach(NSEvent.removeMonitor)
        moveMonitors.removeAll()
    }

    private func mouseMoved() {
        // Mientras se arrastra el notch cerrado, la pulsación manda. Si el botón ya no está
        // pulsado es que el «soltar» no llegó: se da por terminada.
        if press != nil {
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            press = nil
            withAnimation(NotchMetrics.peekSpring) { model.dragOffset = 0 }
        }
        let point = NSEvent.mouseLocation
        let nearNotch = overGestureZone(point)
        // El gesto solo se escucha con el cursor sobre el notch: el resto del tiempo, desplazarse
        // en otras apps ni siquiera despierta a MiNotch.
        if nearNotch { installScrollMonitors() } else { removeScrollMonitors() }

        if model.isExpanded {
            if overOpen(point) {
                cancelCollapse()
                pinned = false // a partir de aquí se comporta como si se hubiera abierto con el ratón
            } else if !pinned {
                scheduleCollapse()
            }
        } else if overClosed(point) {
            setPeeking(true)
            // Tras cerrar con el atajo o un gesto con el cursor encima, no se reabre hasta que salga.
            if model.openOnHover && !hoverSuppressed { scheduleExpand() }
        } else {
            setPeeking(false)
            if !nearNotch { hoverSuppressed = false }
            expandWork?.cancel()
            expandWork = nil
        }
    }

    /// Cursor encima del notch cerrado: crece un poco y la ventana pasa a recibir el ratón (el
    /// clic para abrir y el gesto llegan a MiNotch y no a la app de debajo). Al salir, todo
    /// vuelve a atravesarla.
    private func setPeeking(_ peeking: Bool) {
        guard !model.isExpanded else { return }
        // Solo si cambia: esto se llama con cada movimiento del ratón y cada cambio habla con
        // el servidor de ventanas.
        if panel.ignoresMouseEvents == peeking { panel.ignoresMouseEvents = !peeking }
        guard model.isPeeking != peeking else { return }
        peekGeneration += 1
        let generation = peekGeneration
        if peeking {
            model.isUnpeeking = false
            withAnimation(NotchMetrics.peekSpring) { model.isPeeking = true }
        } else {
            // Sin nada que enseñar, la silueta encoge entera y se oculta al terminar, en lugar
            // de desaparecer de golpe a medio camino.
            model.isUnpeeking = true
            withAnimation(NotchMetrics.peekSpring, completionCriteria: .removed) {
                model.isPeeking = false
            } completion: { [weak self] in
                guard let self, self.peekGeneration == generation else { return }
                self.model.isUnpeeking = false
            }
        }
    }

    /// Vuelve a mirar dónde está el cursor. Hace falta cuando la zona cambia de tamaño sin que
    /// el ratón se mueva (un gesto, una pausa desde el teclado, el fin del aviso) o al cerrarse
    /// el panel con el cursor encima: si no, un clic quieto se perdería o atravesaría el notch.
    private func refreshPeek() {
        // Con el botón pulsado no se toca nada: el notch no encoge a mitad de un arrastre. Al
        // soltar se vuelve a mirar.
        guard !model.isExpanded, geometry != nil, press == nil else { return }
        setPeeking(overClosed(NSEvent.mouseLocation))
    }

    /// Avisa cada vez que cambia el ancho de las alas (lo que suena, el Pomodoro, el gesto).
    private func observeZone() {
        withObservationTracking {
            _ = model.wingWidth
        } onChange: { [weak self] in
            // `onChange` llega antes de que se guarde el valor nuevo.
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshPeek()
                self.observeZone()
            }
        }
    }

    // MARK: - Gesto lateral

    private func installScrollMonitors() {
        guard scrollMonitors.isEmpty else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            self?.scrolled(event)
        }) { scrollMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            self?.scrolled(event)
            return event
        }) { scrollMonitors.append(local) }
    }

    private func removeScrollMonitors() {
        scrollMonitors.forEach(NSEvent.removeMonitor)
        scrollMonitors.removeAll()
        // Hasta que empiece un gesto nuevo no cuenta nada: un gesto que salió de la zona y
        // vuelve a entrar no puede hacer un segundo cambio.
        swipeX = 0
        swipeY = 0
        swipeDone = true
    }

    /// Dos dedos hacia un lado sobre el notch: cambia lo que enseña en reposo (las dos
    /// actividades, solo una u ocultas), como al deslizar la Dynamic Island. Solo cuenta un
    /// gesto de trackpad o Magic Mouse (con fases): una rueda de ratón no hace nada.
    private func scrolled(_ event: NSEvent) {
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty, !event.phase.isEmpty else { return }
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            swipeX = 0
            swipeY = 0
            swipeDone = false
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            swipeX = 0
            swipeY = 0
            swipeDone = true
            return
        }
        guard !swipeDone, overGestureZone(NSEvent.mouseLocation) else { return }
        swipeX += event.scrollingDeltaX
        swipeY += event.scrollingDeltaY
        guard abs(swipeX) >= 40, abs(swipeX) > abs(swipeY) * 2 else { return }

        swipeDone = true // un gesto, un cambio
        // Con el desplazamiento natural los dedos y el contenido van en el mismo sentido.
        let fingersRight = event.isDirectionInvertedFromDevice ? swipeX > 0 : swipeX < 0
        cycleCompact(forward: fingersRight)
    }

    /// Cambio de lo que enseña el notch en reposo, por gesto o por arrastre. Si el cambio no
    /// se vería (nada que alternar, aviso de fin, pantalla completa), no toca nada: ni cierra
    /// el panel ni bloquea el paso del ratón.
    @discardableResult
    private func cycleCompact(forward: Bool) -> Bool {
        guard model.canCycleCompact else { return false }
        if model.isExpanded { setExpanded(false) }
        expandWork?.cancel()
        expandWork = nil
        // Que el cursor siga encima no debe abrir el panel justo después del gesto.
        hoverSuppressed = true

        var changed = false
        withAnimation(NotchMetrics.spring) { changed = model.cycleCompact(forward: forward) }
        refreshPeek()
        if changed {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        return changed
    }

    // MARK: - Clic y arrastre

    /// Devuelve `true` si la pulsación era para el notch cerrado (y no debe seguir su camino).
    private func handlePress(_ event: NSEvent) -> Bool {
        let point = NSEvent.mouseLocation
        switch event.type {
        case .leftMouseDown:
            guard event.window === panel, !model.isExpanded, overClosed(point) else { return false }
            press = (point, false)
            expandWork?.cancel()
            expandWork = nil
            return true

        case .leftMouseDragged:
            guard let current = press else { return false }
            let dx = point.x - current.start.x
            let dy = point.y - current.start.y
            // Resistencia elástica: sigue al ratón, cada vez menos, hasta 14 pt.
            let offset = 14 * tanh(dx / 40)
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { model.dragOffset = offset }
            if !current.changed, abs(dx) >= Self.dragCommit, abs(dx) > abs(dy) {
                press?.changed = true
                cycleCompact(forward: dx > 0)
            }
            return true

        case .leftMouseUp:
            guard let current = press else { return false }
            press = nil
            withAnimation(NotchMetrics.peekSpring) { model.dragOffset = 0 }
            let moved = hypot(point.x - current.start.x, point.y - current.start.y)
            if !current.changed && moved <= Self.clickSlop {
                setExpanded(true)
            } else {
                refreshPeek() // arrastre sin cambio o que salió de la zona: el ratón decide
            }
            return true

        default:
            return false
        }
    }

    private func hostHover(_ inside: Bool) {
        guard model.isExpanded else { return }
        if inside {
            cancelCollapse()
            pinned = false
        } else if !pinned {
            scheduleCollapse()
        }
    }

    private func scheduleExpand() {
        guard expandWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.expandWork = nil
            // Solo si el cursor sigue encima pasado el retardo (evita aperturas al cruzar).
            guard self.overClosed(NSEvent.mouseLocation) else { return }
            self.setExpanded(true)
        }
        expandWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDelay, execute: work)
    }

    private func scheduleCollapse() {
        guard collapseWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.collapseWork = nil
            guard !self.overOpen(NSEvent.mouseLocation) else { return }
            self.setExpanded(false)
        }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.collapseDelay, execute: work)
    }

    private func cancelCollapse() {
        collapseWork?.cancel()
        collapseWork = nil
    }

    private func installClickMonitor() {
        guard clickMonitor == nil else { return }
        // Un monitor global solo ve los clics dirigidos a otras apps: cualquiera es "fuera".
        clickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            self?.setExpanded(false)
        }
        // La ventana es algo mayor que el panel (margen para la sombra): un clic en ese margen
        // le llega a ella y también cuenta como "fuera".
        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, event.window === self.panel,
                  !self.overOpen(NSEvent.mouseLocation, margin: 0) else { return event }
            self.setExpanded(false)
            return nil
        }
    }

    private func removeClickMonitor() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        clickMonitor = nil
        localClickMonitor = nil
    }

    // MARK: - Abrir y cerrar

    /// Atajo global: alterna el estado y lo deja fijado hasta que se use el ratón.
    func toggleFromShortcut() {
        guard geometry != nil else { return }
        let point = NSEvent.mouseLocation
        if model.isExpanded {
            setExpanded(false)
            hoverSuppressed = overClosed(point)
        } else {
            setExpanded(true)
            pinned = !overOpen(point)
        }
    }

    func setExpanded(_ expanded: Bool, animated: Bool = true) {
        expandWork?.cancel()
        expandWork = nil
        cancelCollapse()
        guard model.isExpanded != expanded else { return }
        if expanded, geometry == nil { return }

        pinned = false
        hoverSuppressed = false
        if expanded {
            // Abierto (también con el atajo a mitad de una pulsación), un arrastre ya no cuenta.
            press = nil
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { model.dragOffset = 0 }
            // Al recogerse, el ratón decide de nuevo (ver el final de esta función).
            peekGeneration += 1
            model.isPeeking = false
            model.isUnpeeking = false
        }
        onExpandedChange?(expanded)
        panel.ignoresMouseEvents = !expanded
        if expanded { installClickMonitor() } else { removeClickMonitor() }

        if animated && !expanded {
            // La silueta sigue visible (negra) mientras se recoge y se oculta al terminar,
            // en lugar de desvanecerse a medio camino.
            model.isCollapsing = true
            withAnimation(NotchMetrics.spring, completionCriteria: .removed) {
                model.isExpanded = false
            } completion: { [weak self] in
                guard let self, !self.model.isExpanded else { return }
                self.model.isCollapsing = false
            }
        } else if animated {
            model.isCollapsing = false
            withAnimation(NotchMetrics.spring) { model.isExpanded = true }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                model.isCollapsing = false
                model.isExpanded = expanded
            }
        }
        // Cerrado con el atajo o con un gesto, el cursor puede seguir encima sin moverse.
        if !expanded { refreshPeek() }
    }
}
