// Renders Resources/icon-source.png onto a macOS-style rounded square and
// writes a 1024×1024 PNG. Usage: swift scripts/make-icon.swift <source> <out>
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let source = NSImage(contentsOfFile: args[1]) else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <source.png> <out.png>\n".utf8))
    exit(1)
}

let size = 1024
guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: rep) else { exit(1) }

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.imageInterpolation = .high

// Apple's macOS icon grid: an 824-point rounded square centred in 1024,
// leaving room for the drop shadow.
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

let shadow = NSShadow()
shadow.shadowColor = NSColor(white: 0, alpha: 0.28)
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.shadowBlurRadius = 28
NSGraphicsContext.saveGraphicsState()
shadow.set()
NSColor(white: 0.985, alpha: 1).setFill()
shape.fill()
NSGraphicsContext.restoreGraphicsState()

// The face, scaled to fill the tile (its own margins keep it centred).
NSGraphicsContext.saveGraphicsState()
shape.addClip()
source.draw(in: tile, from: .zero, operation: .sourceOver, fraction: 1)
NSGraphicsContext.restoreGraphicsState()

// A hairline edge so the white tile reads on light backgrounds.
NSColor(white: 0, alpha: 0.10).setStroke()
shape.lineWidth = 2
shape.stroke()

NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
