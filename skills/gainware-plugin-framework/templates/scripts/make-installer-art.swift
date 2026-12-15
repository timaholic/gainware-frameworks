// make-installer-art.swift: brand the installers from ONE logo file.
// Gainware Frameworks (public domain, Unlicense).
//
//   swift packaging/make-installer-art.swift path/to/logo.png ["App Name"]
//
// Writes:
//   packaging/installer/background.png  600x400, transparent, the logo set
//       evenly in the bottom-left corner: the .pkg Installer window shows it under the
//       step list (Introduction / License / Install...), in light AND dark
//       mode (distribution.xml declares it for both).
//   packaging/dmg-background.png        640x400: the DMG window, with an arrow
//       from the app to Applications, a "Drag to install" line and the logo.
//
// The logo: a square PNG with transparency works best (the app icon at
// 1024x1024 is ideal). It is scaled to fit; nothing is cropped.

import AppKit

let args = CommandLine.arguments
guard args.count >= 2, let logo = NSImage(contentsOfFile: args[1]) else {
    FileHandle.standardError.write("usage: swift make-installer-art.swift logo.png [\"App Name\"]\n".data(using: .utf8)!)
    exit(1)
}
let appName = args.count >= 3 ? args[2] : ""
let packaging = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

func render(width: Int, height: Int, to url: URL, draw: (NSRect) -> Void) {
    // 1x pixel-exact canvas (Installer and Finder draw these at 1 point = 1 pixel).
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    draw(NSRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.restoreGraphicsState()
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
    print("wrote \(url.path)")
}

func fit(_ image: NSImage, in box: NSRect) -> NSRect {
    let s = image.size
    let scale = min(box.width / s.width, box.height / s.height)
    let w = s.width * scale, h = s.height * scale
    return NSRect(x: box.minX, y: box.minY, width: w, height: h)   // anchored bottom-left
}

/// The logo cropped to its visible pixels. Logos often carry transparent
/// padding (app icons do: ~10% each side). Placing the padded file puts the
/// visible shape off-center, so everything is placed from what you SEE.
func trimmed(_ image: NSImage) -> NSImage {
    guard let src = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
    let w = src.width, h = src.height
    // Redraw into a known RGBA layout so the alpha byte is always index 3.
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
    ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let base = ctx.data?.assumingMemoryBound(to: UInt8.self), let cg = ctx.makeImage() else { return image }
    var minX = w, minY = h, maxX = -1, maxY = -1
    for y in 0..<h {            // row 0 = top of the image
        for x in 0..<w where base[(y * w + x) * 4 + 3] > 8 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
    }
    guard maxX >= minX, let crop = cg.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    else { return image }
    return NSImage(cgImage: crop, size: NSSize(width: crop.width, height: crop.height))
}
let visible = trimmed(logo)

// ---- .pkg Installer background (600x400, transparent).
// Installer draws this image in the window's bottom-left corner. Measured
// from a screenshot of the window on macOS 26: the image's left edge sits on
// the window's left edge, and its bottom ~1 pt below the window's bottom.
// The visible logo gets EQUAL gaps to the window's left and bottom edges and
// stays clear of the content pane (which starts ~179 pt from the left edge).
// If a later macOS moves it, screenshot the Installer window, measure both
// gaps and adjust insetX / insetY.
let installerLogo: CGFloat = 128      // visible logo box, points
let installerGap: CGFloat = 21        // window edge -> logo, left and bottom
let insetX: CGFloat = 0, insetY: CGFloat = -1
render(width: 600, height: 400, to: packaging.appendingPathComponent("installer/background.png")) { _ in
    let f = fit(visible, in: NSRect(x: 0, y: 0, width: installerLogo, height: installerLogo))
    // centered within the square box, so wide and tall logos sit evenly too
    let x = installerGap - insetX + (installerLogo - f.width) / 2
    let y = installerGap - insetY + (installerLogo - f.height) / 2
    visible.draw(in: NSRect(x: x, y: y, width: f.width, height: f.height))
}

// ---- DMG window background (Finder icon centers at (160,200) and (480,200) from the top-left)
render(width: 640, height: 400, to: packaging.appendingPathComponent("dmg-background.png")) { r in
    NSGradient(starting: NSColor(white: 0.97, alpha: 1), ending: NSColor(white: 0.90, alpha: 1))!
        .draw(in: r, angle: -90)
    // Arrow between the two icons (y = 400 - 200 in bottom-left coordinates).
    let arrow = NSBezierPath()
    arrow.lineWidth = 6; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: 250, y: 200)); arrow.line(to: NSPoint(x: 386, y: 200))
    arrow.move(to: NSPoint(x: 366, y: 220)); arrow.line(to: NSPoint(x: 390, y: 200)); arrow.line(to: NSPoint(x: 366, y: 180))
    NSColor(white: 0.55, alpha: 1).setStroke(); arrow.stroke()
    let text = appName.isEmpty ? "Drag to Applications to install" : "Drag \(appName) to Applications to install"
    let style = NSMutableParagraphStyle(); style.alignment = .center
    (text as NSString).draw(in: NSRect(x: 0, y: 92, width: 640, height: 24), withAttributes: [
        .font: NSFont.systemFont(ofSize: 15, weight: .medium),
        .foregroundColor: NSColor(white: 0.35, alpha: 1), .paragraphStyle: style])
    let box = NSRect(x: 0, y: 0, width: 56, height: 56)
    let f = fit(visible, in: box)
    visible.draw(in: NSRect(x: (640 - f.width) / 2, y: 24, width: f.width, height: f.height))
}
