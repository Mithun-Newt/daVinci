#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Draws the daVinci app icon: the Option-key mark (⌥) on a #181818 tile in
// Apple's macOS app-icon grid. The mark is #373737, centred at 55.4 % of the
// tile's width and 47.9 % of its height. The Icon Composer document, compiled
// Assets.car/AppIcon.icns, the 1024 master and the site favicon all come from
// this one pass.

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let fm = FileManager.default

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("gen-app-icon: \(message)\n".utf8))
    exit(1)
}

func color(_ hex: String) -> CGColor {
    var digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
    guard digits.count == 6, let value = UInt32(digits, radix: 16) else { fail("unsupported colour \(hex)") }
    return CGColor(
        srgbRed: CGFloat((value >> 16) & 0xff) / 255,
        green: CGFloat((value >> 8) & 0xff) / 255,
        blue: CGFloat(value & 0xff) / 255,
        alpha: 1
    )
}

let tileHex = "#181818"
let markHex = "#373737"
let tileColor = color(tileHex)
let markColor = color(markHex)

// The mark's geometry as fractions of the tile, measured from the owner's
// reference rendering. It is centred: 22.3 % on each side and 26.1 % above
// and below. The top bar is split into two pieces; the left piece joins the
// diagonal and the bottom bar starts at the diagonal's lower-left corner.
let markTop: CGFloat = 0.2605
let markBottom: CGFloat = 0.7394
let barBottom: CGFloat = 0.3209
let bottomTop: CGFloat = 0.6789
let barLeft: CGFloat = 0.2230
let markRight: CGFloat = 0.7773
let diagonalTopLeft: CGFloat = 0.3470
let diagonalTopRight: CGFloat = 0.4136
let topRightStart: CGFloat = 0.5527
let diagonalBottomLeft: CGFloat = 0.5883
let diagonalBottomRight: CGFloat = 0.6548
let barCornerX: CGFloat = 0.3774

func glyphPath(side: CGFloat) -> CGPath {
    let path = CGMutablePath()
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x * side, y: (1 - y) * side)
    }

    // Top-left bar with the diagonal stroke beneath it.
    path.move(to: point(barLeft, markTop))
    path.addLine(to: point(diagonalTopRight, markTop))
    path.addLine(to: point(diagonalBottomRight, markBottom))
    path.addLine(to: point(diagonalBottomLeft, markBottom))
    path.addLine(to: point(barCornerX, barBottom))
    path.addLine(to: point(barLeft, barBottom))
    path.closeSubpath()

    // Separate top-right bar.
    path.move(to: point(topRightStart, markTop))
    path.addLine(to: point(markRight, markTop))
    path.addLine(to: point(markRight, barBottom))
    path.addLine(to: point(topRightStart, barBottom))
    path.closeSubpath()

    // Bottom bar, starting at the diagonal's foot.
    path.move(to: point(diagonalBottomLeft, bottomTop))
    path.addLine(to: point(markRight, bottomTop))
    path.addLine(to: point(markRight, markBottom))
    path.addLine(to: point(diagonalBottomLeft, markBottom))
    path.closeSubpath()

    return path
}

func makeContext(_ width: Int, _ height: Int) -> CGContext {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { fail("could not create a bitmap context") }
    context.interpolationQuality = .high
    return context
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fail("could not write \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fail("could not finish \(url.path)") }
}

let canvas: CGFloat = 1024
let layer = makeContext(Int(canvas), Int(canvas))
layer.setFillColor(markColor)
layer.addPath(glyphPath(side: canvas))
layer.fillPath(using: .winding)
guard let layerImage = layer.makeImage() else { fail("could not render the mark layer") }

let iconDirectory = root.appendingPathComponent("brand/AppIcon.icon")
let assetsDirectory = iconDirectory.appendingPathComponent("Assets")
try? fm.removeItem(at: assetsDirectory)
do {
    try fm.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
} catch {
    fail("could not create \(assetsDirectory.path): \(error)")
}
writePNG(layerImage, to: assetsDirectory.appendingPathComponent("mark.png"))

// Specializations, not a plain fill, keep the tile #181818 and the mark
// #373737 in light, dark and tinted appearances; a plain fill or layer colour
// would win and the system would derive a different tile in dark mode.
let tileFill = "{ \"solid\" : \"extended-srgb:0.094118,0.094118,0.094118,1.00000\" }"
let markFill = "{ \"solid\" : \"extended-srgb:0.215686,0.215686,0.215686,1.00000\" }"
let iconJSON = """
{
  "fill-specializations" : [
    { "value" : \(tileFill) },
    { "appearance" : "dark", "value" : \(tileFill) },
    { "appearance" : "tinted", "value" : \(tileFill) }
  ],
  "groups" : [
    {
      "layers" : [
        {
          "glass" : false,
          "image-name" : "mark.png",
          "fill-specializations" : [
            { "value" : \(markFill) },
            { "appearance" : "dark", "value" : \(markFill) },
            { "appearance" : "tinted", "value" : \(markFill) }
          ]
        }
      ]
    }
  ],
  "supported-platforms" : {
    "squares" : [
      "macOS"
    ]
  }
}
"""
do {
    try iconJSON.write(to: iconDirectory.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)
} catch {
    fail("could not write icon.json: \(error)")
}

func run(_ tool: String, _ arguments: [String]) -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = [tool] + arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    do { try process.run() } catch { fail("could not run \(tool): \(error)") }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        FileHandle.standardError.write(data)
        fail("\(tool) failed with status \(process.terminationStatus)")
    }
    return data
}

let temporary = fm.temporaryDirectory.appendingPathComponent("davinci-icon-\(UUID().uuidString)")
let actoolOutput = temporary.appendingPathComponent("actool")
do {
    try fm.createDirectory(at: actoolOutput, withIntermediateDirectories: true)
} catch {
    fail("could not create a temporary directory: \(error)")
}
defer { try? fm.removeItem(at: temporary) }

let partialInfo = actoolOutput.appendingPathComponent("partial.plist")
_ = run("actool", [
    "--compile", actoolOutput.path,
    "--platform", "macosx",
    "--minimum-deployment-target", "14.0",
    "--app-icon", "AppIcon",
    "--standalone-icon-behavior", "all",
    "--errors", "--warnings",
    "--output-partial-info-plist", partialInfo.path,
    iconDirectory.path
])
let partial = (try? String(contentsOf: partialInfo, encoding: .utf8)) ?? ""
guard partial.contains("<key>CFBundleIconName</key>"), partial.contains("<key>CFBundleIconFile</key>") else {
    fail("actool did not declare the bundle icon keys")
}
for name in ["Assets.car", "AppIcon.icns"] {
    let source = actoolOutput.appendingPathComponent(name)
    let destination = root.appendingPathComponent("brand").appendingPathComponent(name)
    try? fm.removeItem(at: destination)
    do { try fm.copyItem(at: source, to: destination) } catch { fail("could not copy \(name): \(error)") }
}

// The legacy .icns carries the 1024 rendering in Apple's macOS icon grid; keep
// it beside the source as the pixel-checked master.
let iconset = temporary.appendingPathComponent("AppIcon.iconset")
_ = run("iconutil", ["-c", "iconset", "-o", iconset.path, root.appendingPathComponent("brand/AppIcon.icns").path])
let master = root.appendingPathComponent("brand/daVinci-icon-1024.png")
try? fm.removeItem(at: master)
do {
    try fm.copyItem(at: iconset.appendingPathComponent("icon_512x512@2x.png"), to: master)
} catch {
    fail("could not extract the 1024 icon rendering: \(error)")
}

func scaled(_ value: CGFloat) -> String {
    String(format: "%.3f", Double(value * canvas))
}

let topLeftPath = """
M\(scaled(barLeft)) \(scaled(markTop)) L\(scaled(diagonalTopRight)) \(scaled(markTop)) L\(scaled(diagonalBottomRight)) \(scaled(markBottom)) L\(scaled(diagonalBottomLeft)) \(scaled(markBottom)) L\(scaled(barCornerX)) \(scaled(barBottom)) L\(scaled(barLeft)) \(scaled(barBottom)) Z
"""
let topRightPath = """
M\(scaled(topRightStart)) \(scaled(markTop)) H\(scaled(markRight)) V\(scaled(barBottom)) H\(scaled(topRightStart)) Z
"""
let bottomPath = """
M\(scaled(diagonalBottomLeft)) \(scaled(bottomTop)) H\(scaled(markRight)) V\(scaled(markBottom)) H\(scaled(diagonalBottomLeft)) Z
"""
let siteDirectory = root.appendingPathComponent("site")
let faviconSVG = """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
  <rect width="1024" height="1024" rx="290" fill="\(tileHex)"/>
  <path d="\(topLeftPath)" fill="\(markHex)"/>
  <path d="\(topRightPath)" fill="\(markHex)"/>
  <path d="\(bottomPath)" fill="\(markHex)"/>
</svg>

"""
do {
    try faviconSVG.write(to: siteDirectory.appendingPathComponent("favicon.svg"), atomically: true, encoding: .utf8)
} catch {
    fail("could not write favicon.svg: \(error)")
}

// PNG fallback for the favicon, drawn at 32 px from the same geometry.
let faviconSize = 32
let favicon = makeContext(faviconSize, faviconSize)
favicon.setFillColor(tileColor)
favicon.addPath(CGPath(
    roundedRect: CGRect(x: 0, y: 0, width: faviconSize, height: faviconSize),
    cornerWidth: 290 * CGFloat(faviconSize) / canvas,
    cornerHeight: 290 * CGFloat(faviconSize) / canvas,
    transform: nil
))
favicon.fillPath()
favicon.setFillColor(markColor)
favicon.addPath(glyphPath(side: CGFloat(faviconSize)))
favicon.fillPath(using: .winding)
guard let faviconImage = favicon.makeImage() else { fail("could not render favicon.png") }
writePNG(faviconImage, to: siteDirectory.appendingPathComponent("favicon.png"))

print("gen-app-icon: option mark, layer 1024x1024, tile \(tileHex), mark \(markHex)")
