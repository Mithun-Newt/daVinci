import CoreGraphics
import Foundation
import ImageIO

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("icon-check: \(message)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 2 else { fail("usage: icon-check.swift <1024 png>") }
let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    fail("could not read \(url.lastPathComponent)")
}
let width = image.width
let height = image.height
guard width == 1024, height == 1024 else { fail("expected 1024x1024, got \(width)x\(height)") }
guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ) else { fail("could not create a bitmap context") }
context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
guard let data = context.data else { fail("no bitmap data") }
let pixels = data.assumingMemoryBound(to: UInt8.self)

func rgba(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    let offset = (y * width + x) * 4
    return (Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2]), Int(pixels[offset + 3]))
}

var tileMinX = width, tileMaxX = -1, tileMinY = height, tileMaxY = -1
for y in 0..<height {
    for x in 0..<width where rgba(x, y).a >= 128 {
        if x < tileMinX { tileMinX = x }
        if x > tileMaxX { tileMaxX = x }
        if y < tileMinY { tileMinY = y }
        if y > tileMaxY { tileMaxY = y }
    }
}
guard tileMaxX >= tileMinX, tileMaxY >= tileMinY else { fail("no opaque tile") }
let tileWidth = tileMaxX - tileMinX + 1
let tileHeight = tileMaxY - tileMinY + 1
guard tileWidth >= 800, tileHeight >= 800, abs(tileWidth - tileHeight) <= 1 else {
    fail("unexpected tile size \(tileWidth)x\(tileHeight)")
}

var markMinX = width, markMaxX = -1, markMinY = height, markMaxY = -1
var nearTile = 0
var nearMark = 0
var total = 0
// The system draws a thin rim gradient around the tile that passes through
// the mark's grey, so measure the mark's bounds inside the tile's inner 80 %.
let bandX = tileWidth / 10
let bandY = tileHeight / 10
for y in tileMinY...tileMaxY {
    for x in tileMinX...tileMaxX {
        let pixel = rgba(x, y)
        guard pixel.a >= 128 else { continue }
        total += 1
        if abs(pixel.r - 24) <= 2, abs(pixel.g - 24) <= 2, abs(pixel.b - 24) <= 2 { nearTile += 1 }
        if abs(pixel.r - 55) <= 2, abs(pixel.g - 55) <= 2, abs(pixel.b - 55) <= 2 {
            nearMark += 1
            guard x >= tileMinX + bandX, x <= tileMaxX - bandX,
                  y >= tileMinY + bandY, y <= tileMaxY - bandY else { continue }
            if x < markMinX { markMinX = x }
            if x > markMaxX { markMaxX = x }
            if y < markMinY { markMinY = y }
            if y > markMaxY { markMaxY = y }
        }
    }
}
guard total > 0, nearTile * 2 > total else { fail("tile is not #181818") }
guard nearMark > total / 50, markMaxX >= markMinX, markMaxY >= markMinY else {
    fail("no #373737 mark")
}

let left = Double(markMinX - tileMinX) / Double(tileWidth)
let rightInset = Double(tileMaxX - markMaxX) / Double(tileWidth)
let top = Double(markMinY - tileMinY) / Double(tileHeight)
let bottomInset = Double(tileMaxY - markMaxY) / Double(tileHeight)
let tolerance = 0.02
guard abs(left - 0.223) <= tolerance,
      abs(rightInset - 0.223) <= tolerance,
      abs(top - 0.2605) <= tolerance,
      abs(bottomInset - 0.2605) <= tolerance else {
    fail(String(format: "mark placement out of bounds: left %.4f right %.4f top %.4f bottom %.4f", left, rightInset, top, bottomInset))
}
print(String(format: "icon-check: #181818 tile %dx%d, #373737 mark left %.3f right %.3f top %.3f bottom %.3f", tileWidth, tileHeight, left, rightInset, top, bottomInset))
