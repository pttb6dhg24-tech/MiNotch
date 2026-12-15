// Dibuja el icono de la app con trazados vectoriales y lo guarda como PNG de 1024 px.
// Uso: swift Support/make-icon.swift salida.png   (lo llama Support/make-icon.sh)
//
// Motivo: una pantalla con su notch desplegado: carátula, título y artista, y la barra fina
// del Pomodoro. Sin texto ni emojis: solo formas.
import AppKit

let side: CGFloat = 1024
guard CommandLine.arguments.count > 1 else {
    FileHandle.standardError.write("Falta la ruta de salida\n".data(using: .utf8)!)
    exit(1)
}

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

func gray(_ white: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(calibratedWhite: white, alpha: alpha)
}

func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

// Base: la forma estándar de icono de macOS (824 px centrados en un lienzo de 1024).
let base = NSRect(x: 100, y: 100, width: 824, height: 824)
let basePath = rounded(base, 186)

NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = gray(0, 0.30)
shadow.shadowBlurRadius = 20
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.set()
gray(0.05).setFill() // bisel
basePath.fill()
NSGraphicsContext.restoreGraphicsState()

// Pantalla: grafito con un degradado mínimo, solo para dar volumen.
let screen = base.insetBy(dx: 40, dy: 40)
let screenPath = rounded(screen, 112)
NSGradient(colors: [gray(0.25), gray(0.16)])!.draw(in: screenPath, angle: -90)

// Notch desplegado: esquinas inferiores amplias y curvas cóncavas que lo unen al borde.
let top = screen.maxY
let bodyWidth: CGFloat = 440
let bodyHeight: CGFloat = 330
let bottomRadius: CGFloat = 84
let flare: CGFloat = 34
let minX = screen.midX - bodyWidth / 2
let maxX = screen.midX + bodyWidth / 2
let minY = top - bodyHeight
let k: CGFloat = 0.30 // puntos de control cerca del vértice: esquina continua

let notch = NSBezierPath()
notch.move(to: NSPoint(x: minX - flare, y: top))
notch.curve(to: NSPoint(x: minX, y: top - flare),
            controlPoint1: NSPoint(x: minX - flare * 0.45, y: top),
            controlPoint2: NSPoint(x: minX, y: top - flare * 0.55))
notch.line(to: NSPoint(x: minX, y: minY + bottomRadius))
notch.curve(to: NSPoint(x: minX + bottomRadius, y: minY),
            controlPoint1: NSPoint(x: minX, y: minY + bottomRadius * k),
            controlPoint2: NSPoint(x: minX + bottomRadius * k, y: minY))
notch.line(to: NSPoint(x: maxX - bottomRadius, y: minY))
notch.curve(to: NSPoint(x: maxX, y: minY + bottomRadius),
            controlPoint1: NSPoint(x: maxX - bottomRadius * k, y: minY),
            controlPoint2: NSPoint(x: maxX, y: minY + bottomRadius * k))
notch.line(to: NSPoint(x: maxX, y: top - flare))
notch.curve(to: NSPoint(x: maxX + flare, y: top),
            controlPoint1: NSPoint(x: maxX, y: top - flare * 0.55),
            controlPoint2: NSPoint(x: maxX + flare * 0.45, y: top))
notch.close()

NSGraphicsContext.saveGraphicsState()
screenPath.addClip()
NSColor.black.setFill()
notch.fill()
NSGraphicsContext.restoreGraphicsState()

// Carátula, título y artista.
let art = NSRect(x: minX + 52, y: minY + 128, width: 112, height: 112)
gray(1, 0.92).setFill()
rounded(art, 26).fill()
gray(1, 0.88).setFill()
rounded(NSRect(x: art.maxX + 32, y: art.midY + 10, width: 180, height: 30), 15).fill()
gray(1, 0.40).setFill()
rounded(NSRect(x: art.maxX + 32, y: art.midY - 38, width: 116, height: 24), 12).fill()

// Barra del Pomodoro: pista tenue y progreso.
let track = NSRect(x: minX + 52, y: minY + 60, width: bodyWidth - 104, height: 14)
gray(1, 0.16).setFill()
rounded(track, 7).fill()
gray(1, 0.9).setFill()
rounded(NSRect(x: track.minX, y: track.minY, width: track.width * 0.62, height: track.height), 7).fill()

NSGraphicsContext.current?.flushGraphics()
try rep.representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
