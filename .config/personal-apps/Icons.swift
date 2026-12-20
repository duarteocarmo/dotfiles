import AppKit

private func iconPath(_ points: [(CGFloat, CGFloat)], closed: Bool = false) -> NSBezierPath {
    let path = NSBezierPath()
    guard let first = points.first else { return path }
    path.move(to: NSPoint(x: first.0, y: first.1))
    for point in points.dropFirst() { path.line(to: NSPoint(x: point.0, y: point.1)) }
    if closed { path.close() }
    return path
}

private func iconCurve(_ start: NSPoint, _ end: NSPoint, _ c1: NSPoint, _ c2: NSPoint) -> NSBezierPath {
    let path = NSBezierPath()
    path.move(to: start)
    path.curve(to: end, controlPoint1: c1, controlPoint2: c2)
    return path
}

private func drawIcon(spotify: Bool, template: Bool) {
    let ink = template ? NSColor.black : NSColor(calibratedRed: 0.09, green: 0.16, blue: 0.19, alpha: 1)
    let green = template ? ink : NSColor(calibratedRed: 0.22, green: 0.78, blue: 0.36, alpha: 1)
    let blue = template ? ink : NSColor(calibratedRed: 0.12, green: 0.65, blue: 0.88, alpha: 1)

    func fill(_ path: NSBezierPath, _ color: NSColor) {
        color.setFill()
        path.fill()
    }
    func stroke(_ path: NSBezierPath, _ width: CGFloat, cutout: Bool = false) {
        NSGraphicsContext.saveGraphicsState()
        if template && cutout { NSGraphicsContext.current?.compositingOperation = .clear }
        ink.setStroke()
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
    func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: NSRect(x: x, y: y, width: w, height: h))
    }

    if !template {
        let background = NSBezierPath(roundedRect: NSRect(x: 4, y: 4, width: 92, height: 92), xRadius: 22, yRadius: 22)
        let gradient = NSGradient(starting: spotify ? NSColor(calibratedRed: 0.12, green: 0.30, blue: 0.22, alpha: 1) : NSColor(calibratedRed: 0.84, green: 0.95, blue: 0.98, alpha: 1), ending: spotify ? NSColor(calibratedRed: 0.04, green: 0.13, blue: 0.11, alpha: 1) : NSColor(calibratedRed: 0.40, green: 0.76, blue: 0.83, alpha: 1))!
        gradient.draw(in: background, angle: 90)
    }

    if spotify {
        fill(oval(12, 12, 76, 76), green)
        for (start, end, c1, c2, width) in [
            (NSPoint(x: 28, y: 62), NSPoint(x: 73, y: 58), NSPoint(x: 42, y: 68), NSPoint(x: 62, y: 66), CGFloat(5)),
            (NSPoint(x: 31, y: 51), NSPoint(x: 70, y: 47), NSPoint(x: 43, y: 56), NSPoint(x: 59, y: 54), CGFloat(4.5)),
            (NSPoint(x: 34, y: 40), NSPoint(x: 66, y: 37), NSPoint(x: 44, y: 44), NSPoint(x: 57, y: 43), CGFloat(4))
        ] { stroke(iconCurve(start, end, c1, c2), width, cutout: true) }
        return
    }

    if !template {
        let context = NSGraphicsContext.current!.cgContext
        context.translateBy(x: 9, y: 9)
        context.scaleBy(x: 0.79, y: 0.79)
    }
    // Feet and domed shell, with the head rising above its right edge.
    let feet = iconPath([(12, 28), (12, 16), (25, 16), (29, 11), (42, 11), (44, 18), (70, 18), (73, 15), (85, 15), (85, 31)], closed: true)
    fill(feet, green)
    if !template { stroke(feet, 3) }
    let shell = NSBezierPath()
    shell.move(to: NSPoint(x: 10, y: 29))
    shell.curve(to: NSPoint(x: 26, y: 67), controlPoint1: NSPoint(x: 4, y: 38), controlPoint2: NSPoint(x: 16, y: 59))
    shell.curve(to: NSPoint(x: 61, y: 72), controlPoint1: NSPoint(x: 35, y: 72), controlPoint2: NSPoint(x: 49, y: 71))
    shell.curve(to: NSPoint(x: 76, y: 29), controlPoint1: NSPoint(x: 77, y: 70), controlPoint2: NSPoint(x: 81, y: 45))
    shell.close()
    fill(shell, blue)
    if !template { stroke(shell, 3.5) }
    let seams: [[(CGFloat, CGFloat)]] = [[(12, 39), (28, 35), (43, 42), (44, 62), (27, 65)], [(28, 35), (29, 20)], [(43, 42), (58, 34), (59, 20)], [(44, 62), (64, 62)], [(58, 34), (74, 40)]]
    for line in seams {
        stroke(iconPath(line), template ? 2.4 : 2, cutout: true)
    }
    let head = NSBezierPath()
    head.move(to: NSPoint(x: 60, y: 22))
    head.curve(to: NSPoint(x: 62, y: 53), controlPoint1: NSPoint(x: 54, y: 24), controlPoint2: NSPoint(x: 57, y: 42))
    head.curve(to: NSPoint(x: 66, y: 90), controlPoint1: NSPoint(x: 55, y: 71), controlPoint2: NSPoint(x: 58, y: 86))
    head.curve(to: NSPoint(x: 95, y: 72), controlPoint1: NSPoint(x: 77, y: 100), controlPoint2: NSPoint(x: 91, y: 88))
    head.curve(to: NSPoint(x: 81, y: 55), controlPoint1: NSPoint(x: 99, y: 61), controlPoint2: NSPoint(x: 91, y: 57))
    head.curve(to: NSPoint(x: 75, y: 23), controlPoint1: NSPoint(x: 82, y: 41), controlPoint2: NSPoint(x: 81, y: 25))
    head.close()
    fill(head, green)
    if !template { stroke(head, 3.5) }
    NSGraphicsContext.saveGraphicsState()
    if template { NSGraphicsContext.current?.compositingOperation = .clear }
    ink.setFill()
    oval(69, 72, 5, 5).fill()
    oval(85, 72, 5, 5).fill()
    NSGraphicsContext.restoreGraphicsState()
    stroke(iconCurve(NSPoint(x: 73, y: 67), NSPoint(x: 87, y: 67), NSPoint(x: 77, y: 63), NSPoint(x: 83, y: 63)), 2, cutout: true)
}

private func renderIcon(spotify: Bool, size: Int, template: Bool) -> NSImage {
    precondition(size > 0)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(size) / 100, y: CGFloat(size) / 100)
    drawIcon(spotify: spotify, template: template)
    NSGraphicsContext.restoreGraphicsState()
    let image = NSImage(size: NSSize(width: size, height: size))
    image.addRepresentation(bitmap)
    image.isTemplate = template
    return image
}

func menuIcon(spotify: Bool) -> NSImage {
    let icon = renderIcon(spotify: spotify, size: 54, template: true)
    icon.size = NSSize(width: 18, height: 18)
    return icon
}

#if ICON_BUILDER
@main
struct IconBuilder {
    static func main() throws {
        let spotify = CommandLine.arguments[1] == "SpotiSkip"
        let folder = URL(fileURLWithPath: CommandLine.arguments[2])
        for side in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let image = renderIcon(spotify: spotify, size: side * scale, template: false)
                let rep = image.representations[0] as! NSBitmapImageRep
                let name = "icon_\(side)x\(side)\(scale == 2 ? "@2x" : "").png"
                try rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
            }
        }
    }
}
#endif
