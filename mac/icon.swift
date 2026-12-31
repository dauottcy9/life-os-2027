import CoreGraphics
import Foundation
import ImageIO

let dest = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
func ink(_ col: Int, _ alpha: CGFloat = 1) -> CGColor {
  return CGColor(
    colorSpace: cs,
    components: [
      CGFloat((col >> 16) & 255) / 255, CGFloat((col >> 8) & 255) / 255, CGFloat(col & 255) / 255,
      alpha,
    ])!
}
func dg(_ cols: [CGColor]) -> CGGradient {
  CGGradient(colorsSpace: cs, colors: cols as CFArray, locations: nil)!
}
func xy(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func render(_ pt: Int, _ scale: Int) {
  let n = pt * scale
  let r = CGFloat(n) / 1024
  let g = CGContext(
    data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  g.scaleBy(x: r, y: r)
  let rect = CGRect(x: 96, y: 96, width: 832, height: 832)
  let mask = CGPath(roundedRect: rect, cornerWidth: 190, cornerHeight: 190, transform: nil)
  g.saveGState()
  g.setShadow(offset: CGSize(width: 0, height: -10 * r), blur: 16 * r, color: ink(0x000000, 0.44))
  g.addPath(mask)
  g.setFillColor(ink(0x100b09))
  g.fillPath()
  g.restoreGState()
  g.saveGState()
  g.addPath(mask)
  g.clip()
  g.drawLinearGradient(
    dg([ink(0x642817), ink(0x2b1111), ink(0x120b16), ink(0x1e121b)]), start: xy(896, 70),
    end: xy(325, 945), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
  g.drawRadialGradient(
    dg([ink(0xfe3d0a, 0.75), ink(0xd02c04, 0)]), startCenter: xy(535, 520), startRadius: 0,
    endCenter: xy(535, 520), endRadius: 390, options: [])
  g.drawRadialGradient(
    dg([ink(0xfaa365, 0.25), ink(0xff9887, 0)]), startCenter: xy(200, 1000), startRadius: 0,
    endCenter: xy(200, 1000), endRadius: 550, options: [])
  g.restoreGState()
  g.addPath(mask)
  g.setStrokeColor(ink(0xffbe95, 0.52))
  g.setLineWidth(4)
  g.strokePath()
  g.setLineCap(.round)
  g.setLineJoin(.round)
  let center = xy(512, 512)
  for i in 0...3 {
    let start = CGFloat(i) * CGFloat.pi / 2 + 0.155
    let finish = start + CGFloat.pi / 2 - 0.31
    g.saveGState()
    g.setShadow(offset: .zero, blur: 45 * r, color: ink(0xff5810, 1))
    g.addArc(center: center, radius: 306, startAngle: start, endAngle: finish, clockwise: false)
    g.setLineWidth(58)
    g.setStrokeColor(ink([0xffdb8d, 0xff9454, 0xff5922, 0xff721d][i]))
    g.strokePath()
    g.restoreGState()
    g.addArc(center: center, radius: 317, startAngle: start, endAngle: finish, clockwise: false)
    g.setLineWidth(8)
    g.setStrokeColor(ink(0xffedcc, 0.42))
    g.strokePath()
  }
  g.saveGState()
  g.setShadow(offset: CGSize(width: 0, height: -12 * r), blur: 25 * r, color: ink(0x3c1000, 0.85))
  g.move(to: xy(310, 411))
  g.addLine(to: xy(461, 642))
  g.addLine(to: xy(611, 411))
  g.addLine(to: xy(462, 411))
  g.addLine(to: xy(591, 582))
  g.addLine(to: xy(714, 411))
  g.setLineWidth(53)
  g.setStrokeColor(ink(0xfff0d7))
  g.strokePath()
  g.restoreGState()
  let fn = "icon_\(pt)x\(pt)" + (scale == 1 ? "" : "@2x") + ".png"
  let out = CGImageDestinationCreateWithURL(
    dest.appendingPathComponent(fn) as CFURL, "public.png" as CFString, 1, nil)!
  CGImageDestinationAddImage(out, g.makeImage()!, nil)
  guard CGImageDestinationFinalize(out) else { fatalError("Échec de la création de " + fn) }
}
for pt in [16, 32, 128, 256, 512] {
  render(pt, 1)
  render(pt, 2)
}
