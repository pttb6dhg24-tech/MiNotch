import AppKit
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
/// - abierto, la ventana recibe el ratón, y cualquier clic fuera de ella la cierra.
@MainActor
final class NotchController {
    private static let hoverDelay: TimeInterval = 0.15
    private static let collapseDelay: TimeInterval = 0.12

    let model: NotchModel
    private let panel = NotchPanel()
    private var geometry: NotchGeometry?

    private var moveMonitors: [Any] = []
    private var clickMonitor: Any?
    private var localClickMonitor: Any?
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
            panel.orderOut(nil)
            return
        }
        geometry = geo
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
        let point = NSEvent.mouseLocation
        if model.isExpanded {
            if overOpen(point) {
                cancelCollapse()
                pinned = false // a partir de aquí se comporta como si se hubiera abierto con el ratón
            } else if !pinned {
                scheduleCollapse()
            }
        } else if overClosed(point) {
            // Tras cerrar con el atajo con el cursor encima, no se reabre hasta que salga.
            if !hoverSuppressed { scheduleExpand() }
        } else {
            hoverSuppressed = false
            expandWork?.cancel()
            expandWork = nil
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
    }
}
