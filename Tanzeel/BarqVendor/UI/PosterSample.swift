import UIKit

extension Poster {
    /// A child with a kite at sunset. Drawn here, so it needs no real photo and no space in the app.
    static let sample = Poster(image: drawSample())

    private static func drawSample() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let g = renderer.cgContext
            g.scaleBy(x: size.width / 576, y: size.height / 720)
            func color(_ hex: UInt32) -> CGColor {
                UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1).cgColor
            }
            func gradient(_ colors: [UInt32], _ stops: [CGFloat], from: CGFloat, to: CGFloat) {
                g.saveGState()
                g.clip(to: CGRect(x: 0, y: from, width: 576, height: to - from))
                let shades = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map(color) as CFArray, locations: stops)!
                g.drawLinearGradient(shades, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to), options: [])
                g.restoreGState()
            }
            func fill(_ hex: UInt32, _ points: [(CGFloat, CGFloat)]) {
                g.setFillColor(color(hex))
                g.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
                g.fillPath()
            }
            func disc(_ hex: UInt32, _ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
                g.setFillColor(color(hex))
                g.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
            }
            gradient([0x1b3a78, 0xd9647a, 0xffb35c, 0xffe2a0], [0, 0.45, 0.85, 1], from: 0, to: 462)
            disc(0xfff6d8, 395, 402, 64)
            gradient([0xe58a5e, 0x3f6f97, 0x12325c], [0, 0.3, 1], from: 462, to: 720)
            g.setFillColor(color(0xffeebd))
            for i in 0..<9 {
                let width = 100 - CGFloat(i) * 8
                g.fill(CGRect(x: 395 - width / 2 + (i % 2 == 1 ? 14 : -10), y: 476 + CGFloat(i) * 17, width: width, height: 6))
            }
            let night: UInt32 = 0x0d1a30
            g.setFillColor(color(night))
            g.move(to: CGPoint(x: 0, y: 640))
            g.addCurve(to: CGPoint(x: 400, y: 664), control1: CGPoint(x: 140, y: 596), control2: CGPoint(x: 250, y: 650))
            g.addLine(to: CGPoint(x: 576, y: 684)); g.addLine(to: CGPoint(x: 576, y: 720)); g.addLine(to: CGPoint(x: 0, y: 720))
            g.fillPath()
            disc(night, 128, 520, 19)
            fill(night, [(108, 545), (150, 545), (154, 600), (146, 662), (131, 662), (129, 606), (120, 662), (104, 662), (103, 600)])
            g.setStrokeColor(color(night)); g.setLineCap(.round)
            g.setLineWidth(11); g.move(to: CGPoint(x: 143, y: 552)); g.addLine(to: CGPoint(x: 184, y: 512)); g.strokePath()
            g.setLineWidth(2.5); g.move(to: CGPoint(x: 184, y: 512)); g.addQuadCurve(to: CGPoint(x: 318, y: 250), control: CGPoint(x: 300, y: 410)); g.strokePath()
            g.setStrokeColor(color(0xffffff)); g.setLineWidth(7); g.move(to: CGPoint(x: 292, y: 262))
            g.addCurve(to: CGPoint(x: 262, y: 372), control1: CGPoint(x: 250, y: 300), control2: CGPoint(x: 300, y: 330)); g.strokePath()
            g.translateBy(x: 320, y: 170); g.rotate(by: 0.3)
            fill(0xffffff, [(0, -18), (78, -18), (0, 96)])
            fill(0xff5a36, [(0, -118), (78, -18), (0, -18)])
            fill(0xffd23f, [(0, -118), (-78, -18), (0, -18)])
            fill(0x2f7de1, [(0, 96), (-78, -18), (0, -18)])
        }
    }
}
