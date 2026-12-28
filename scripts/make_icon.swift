// Draws the app icon (an original mark: a "J" with a reminder dot) as a 1024x1024 PNG.
// Usage: swift scripts/make_icon.swift OUT.png
import AppKit

let side = 1024
guard CommandLine.arguments.count == 2,
      let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                 isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(2) }
func rgb(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: a) }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// The macOS tile: 824 points square in a 1024 canvas, with its soft shadow.
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow(); shadow.shadowOffset = NSSize(width: 0, height: -12); shadow.shadowBlurRadius = 24; shadow.shadowColor = rgb(0, 0, 0, 0.3); shadow.set()
rgb(38, 42, 102).setFill(); tile.fill()
NSGraphicsContext.restoreGraphicsState()
NSGradient(colors: [rgb(82, 96, 214), rgb(38, 42, 102), rgb(20, 22, 54)])!.draw(in: tile, angle: -90)

let j = NSBezierPath()
j.lineWidth = 104; j.lineCapStyle = .round; j.lineJoinStyle = .round
j.move(to: NSPoint(x: 600, y: 600))
j.line(to: NSPoint(x: 600, y: 418))
j.appendArc(withCenter: NSPoint(x: 474, y: 418), radius: 126, startAngle: 0, endAngle: 180, clockwise: true)
rgb(255, 255, 255).setStroke(); j.stroke()
rgb(94, 230, 197).setFill(); NSBezierPath(ovalIn: NSRect(x: 536, y: 694, width: 128, height: 128)).fill()

NSGraphicsContext.restoreGraphicsState()
do { try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1])) } catch { print(error); exit(1) }
