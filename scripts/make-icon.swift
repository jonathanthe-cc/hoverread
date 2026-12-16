// Renders HoverRead's app icon: a highlighted line of text that turns into a sound wave.
// Usage: swift scripts/make-icon.swift <output.icns> [preview.png]
import AppKit

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: make-icon.swift <output.icns> [preview.png]"); exit(1) }

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Draws the icon on a 1024×1024 canvas (origin bottom-left), scaled to `size`.
func render(size: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(size) / 1024
    ctx.scaleBy(x: s, y: s)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    // macOS icon grid: 824×824 rounded square, centred, with a soft drop shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(tilePath)
    ctx.setFillColor(color(0x15132E))
    ctx.fillPath()
    ctx.restoreGState()

    // Background: deep indigo → violet.
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    let bg = CGGradient(colorsSpace: space, colors: [color(0x1B1740), color(0x2E1F6B), color(0x4A2A8C)] as CFArray,
                        locations: [0, 0.6, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 160, y: 924), end: CGPoint(x: 880, y: 100), options: [])
    // Warm glow behind the highlight.
    let glow = CGGradient(colorsSpace: space, colors: [color(0xFFB347, 0.38), color(0xFFB347, 0)] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 470, y: 512), startRadius: 0,
                           endCenter: CGPoint(x: 470, y: 512), endRadius: 400, options: [])
    // Subtle top sheen.
    let sheen = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.10), color(0xFFFFFF, 0)] as CFArray,
                           locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 640), options: [])
    ctx.restoreGState()

    func pill(_ r: CGRect, radius: CGFloat? = nil) -> CGPath {
        let rad = radius ?? min(r.width, r.height) / 2
        return CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)
    }

    // Plain text lines above and below.
    ctx.setFillColor(color(0xFFFFFF, 0.30))
    ctx.addPath(pill(CGRect(x: 236, y: 662, width: 470, height: 52)))
    ctx.addPath(pill(CGRect(x: 236, y: 310, width: 360, height: 52)))
    ctx.fillPath()

    // The highlight (amber → coral) and the sound wave it becomes share one gradient.
    let warm = CGGradient(colorsSpace: space, colors: [color(0xFFD166), color(0xFF9F43), color(0xFF6B6B)] as CFArray,
                          locations: [0, 0.55, 1])!
    let highlight = CGRect(x: 216, y: 452, width: 344, height: 120)
    let barWidth: CGFloat = 42, pitch: CGFloat = 66
    let heights: [CGFloat] = [176, 268, 196, 112]
    var shapes = [pill(highlight, radius: 38)]
    for (i, h) in heights.enumerated() {
        shapes.append(pill(CGRect(x: 600 + CGFloat(i) * pitch, y: 512 - h / 2, width: barWidth, height: h)))
    }
    ctx.saveGState()
    for p in shapes { ctx.addPath(p) }
    ctx.clip()
    ctx.drawLinearGradient(warm, start: CGPoint(x: 216, y: 512), end: CGPoint(x: 840, y: 512), options: [])
    ctx.restoreGState()

    // The highlighted "words": dark bars inside the highlight.
    ctx.setFillColor(color(0x241B52, 0.85))
    ctx.addPath(pill(CGRect(x: 250, y: 495, width: 96, height: 34)))
    ctx.addPath(pill(CGRect(x: 362, y: 495, width: 116, height: 34)))
    ctx.addPath(pill(CGRect(x: 494, y: 495, width: 34, height: 34)))
    ctx.fillPath()

    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to path: String) {
    let rep = NSBitmapImageRep(cgImage: image)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let output = args[1]
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(getpid()).iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    writePNG(render(size: base), to: iconset.appendingPathComponent("icon_\(base)x\(base).png").path)
    writePNG(render(size: base * 2), to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png").path)
}
if args.count >= 3 { writePNG(render(size: 1024), to: args[2]) }

let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", output]
try! task.run()
task.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print(task.terminationStatus == 0 ? "wrote \(output)" : "iconutil failed")
exit(task.terminationStatus)
