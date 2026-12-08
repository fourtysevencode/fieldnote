import AppKit

let pixels = 1024
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                        bytesPerRow: pixels * 4, space: colorSpace,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ rgb: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
            green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}
func shape(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}
func fill(_ path: CGPath, _ color: CGColor) {
    context.setFillColor(color)
    context.addPath(path)
    context.fillPath()
}

let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -20), blur: 42, color: color(0x251247, 0.45))
fill(shape(tile, 182), color(0x54349E))
context.restoreGState()
context.saveGState()
context.addPath(shape(tile, 182))
context.clip()
let gradient = CGGradient(colorsSpace: colorSpace, colors: [color(0x9B77EA), color(0x50309D)] as CFArray, locations: [0, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: 160, y: 955), end: CGPoint(x: 835, y: 140), options: [])
let inner = shape(tile.insetBy(dx: 4, dy: 4), 178)
context.setStrokeColor(color(0xF1E4FF, 0.3))
context.setLineWidth(5)
context.addPath(inner)
context.strokePath()
context.restoreGState()

context.saveGState()
context.translateBy(x: 507, y: 513)
context.rotate(by: -.pi / 21)
context.translateBy(x: -507, y: -513)
context.setShadow(offset: CGSize(width: 0, height: -22), blur: 28, color: color(0x281745, 0.38))
fill(shape(CGRect(x: 319, y: 266, width: 398, height: 503), 56), color(0xD4BCFB))
context.restoreGState()

let paper = CGRect(x: 317, y: 284, width: 375, height: 476)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -14), blur: 20, color: color(0x342357, 0.35))
fill(shape(paper, 49), color(0xFFF8FF))
context.restoreGState()
fill(shape(CGRect(x: 366, y: 337, width: 8, height: 363), 4), color(0xE0CBFA))
for (height, width) in [(644, 216), (567, 193), (490, 222), (413, 151)] {
    fill(shape(CGRect(x: 403, y: height, width: width, height: 16), 8), color(0x7754B9, 0.72))
}

let ribbon = CGMutablePath()
ribbon.move(to: CGPoint(x: 574, y: 774))
ribbon.addLine(to: CGPoint(x: 640, y: 774))
ribbon.addLine(to: CGPoint(x: 640, y: 670))
ribbon.addLine(to: CGPoint(x: 607, y: 693))
ribbon.addLine(to: CGPoint(x: 574, y: 670))
ribbon.closeSubpath()
fill(ribbon, color(0x56339E))

let rendered = NSBitmapImageRep(cgImage: context.makeImage()!)
try rendered.representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
