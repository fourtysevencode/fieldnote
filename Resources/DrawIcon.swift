import AppKit

let pixels = 1024
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                        bytesPerRow: pixels * 4, space: colorSpace,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                  cornerWidth: 185, cornerHeight: 185, transform: nil)
context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
context.addPath(tile)
context.fillPath()

let page = CGMutablePath()
page.move(to: CGPoint(x: 371, y: 745))
page.addLine(to: CGPoint(x: 589, y: 745))
page.addLine(to: CGPoint(x: 690, y: 644))
page.addLine(to: CGPoint(x: 690, y: 305))
page.addQuadCurve(to: CGPoint(x: 657, y: 272), control: CGPoint(x: 690, y: 272))
page.addLine(to: CGPoint(x: 367, y: 272))
page.addQuadCurve(to: CGPoint(x: 334, y: 305), control: CGPoint(x: 334, y: 272))
page.addLine(to: CGPoint(x: 334, y: 708))
page.addQuadCurve(to: CGPoint(x: 371, y: 745), control: CGPoint(x: 334, y: 745))
page.closeSubpath()
page.move(to: CGPoint(x: 589, y: 742))
page.addLine(to: CGPoint(x: 589, y: 671))
page.addQuadCurve(to: CGPoint(x: 616, y: 644), control: CGPoint(x: 589, y: 644))
page.addLine(to: CGPoint(x: 687, y: 644))

context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
context.setLineWidth(32)
context.setLineCap(.round)
context.setLineJoin(.round)
context.addPath(page)
context.strokePath()

let rendered = NSBitmapImageRep(cgImage: context.makeImage()!)
try rendered.representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
