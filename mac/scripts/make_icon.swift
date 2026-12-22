// Draws the app icon: dark glass tile with a green, an orange and a grey dot.
import AppKit
let out = CommandLine.arguments[1]
let size = 1024.0
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(calibratedRed: 0.17, green: 0.18, blue: 0.22, alpha: 1),
           ending: NSColor(calibratedRed: 0.06, green: 0.06, blue: 0.08, alpha: 1))!.draw(in: tile, angle: -90)
NSColor(white: 1, alpha: 0.12).setStroke(); tile.lineWidth = 6; tile.stroke()
// The pill
let pill = NSBezierPath(roundedRect: NSRect(x: 190, y: 432, width: 644, height: 160), xRadius: 80, yRadius: 80)
NSColor(white: 1, alpha: 0.08).setFill(); pill.fill()
NSColor(calibratedRed: 1, green: 0.6, blue: 0.08, alpha: 0.9).setStroke(); pill.lineWidth = 10; pill.stroke()
let colors: [NSColor] = [NSColor(calibratedRed: 0.2, green: 0.84, blue: 0.42, alpha: 1),
                         NSColor(calibratedRed: 1, green: 0.6, blue: 0.08, alpha: 1),
                         NSColor(white: 0.6, alpha: 1)]
for (i, c) in colors.enumerated() {
    let r = NSRect(x: 280 + Double(i) * 170, y: 462, width: 100, height: 100)
    c.withAlphaComponent(0.35).setFill(); NSBezierPath(ovalIn: r.insetBy(dx: -18, dy: -18)).fill()
    c.setFill(); NSBezierPath(ovalIn: r).fill()
}
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
