import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
// Decodes an iPhone gain-map photo to HDR (linear, 1.0 = SDR white) and
// PQ-encodes it by hand with SDR white at `refWhite` nits, writing a 16-bit
// PNG tagged ITU-R BT.2100 PQ.
let input = URL(fileURLWithPath: CommandLine.arguments[1]), output = URL(fileURLWithPath: CommandLine.arguments[2])
let refWhite: Float = CommandLine.arguments.count > 3 ? Float(CommandLine.arguments[3])! : 203
let src = CGImageSourceCreateWithURL(input as CFURL, nil)!
let hdr = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary)!
let w = hdr.width, h = hdr.height
// Linear BT.2020 primaries, extended range.
let lin = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
let finfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
let fctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 32, bytesPerRow: 0, space: lin, bitmapInfo: finfo)!
fctx.draw(hdr, in: CGRect(x: 0, y: 0, width: w, height: h))
let f = fctx.data!.assumingMemoryBound(to: Float.self); let fstride = fctx.bytesPerRow / 4
// PQ constants
let m1: Float = 2610.0/16384, m2: Float = 2523.0/4096*128, c1: Float = 3424.0/4096, c2: Float = 2413.0/4096*32, c3: Float = 2392.0/4096*32
func pq(_ linear: Float) -> Float {
    let y = max(linear, 0) * refWhite / 10000
    let ym = powf(y, m1)
    return powf((c1 + c2*ym) / (1 + c3*ym), m2)
}
var out = [UInt16](repeating: 0, count: w*h*4)
var peak: Float = 0
for y in 0..<h { for x in 0..<w {
    let p = f + y*fstride + x*4
    for c in 0..<3 { out[(y*w+x)*4+c] = UInt16(min(pq(p[c]), 1) * 65535 + 0.5); peak = max(peak, p[c]) }
    out[(y*w+x)*4+3] = 65535
} }
let pqSpace = CGColorSpace(name: CGColorSpace.itur_2100_PQ)!
let data = out.withUnsafeBufferPointer { Data(buffer: $0) }
let provider = CGDataProvider(data: data as CFData)!
let img = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w*8, space: pqSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
let dest = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
let check = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(output as CFURL, nil)!, 0, [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary)!
print("source linear peak \(peak); wrote \(output.path): \(check.bitsPerComponent)-bit, measured headroom \(check.calculatedContentHeadroom)")
