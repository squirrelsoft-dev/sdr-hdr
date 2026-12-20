import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

// Renders README previews.
//   render sim <image> <out.jpg> [width]      HDR decode, exposed 1 stop down, soft-clipped
//   render sdr <image> <out.jpg> [width]      plain SDR decode (no exposure change)
//   render tonemap <image> <out.jpg> [width]  ImageIO's SDR rendition (DecodeToSDR), normal exposure
//   render gainmap <heic> <out.jpg> [width]   ISO/Apple gain map as grayscale
//   render pair <left> <right> <out.jpg>      side-by-side composite with a thin gutter

let args = Array(CommandLine.arguments.dropFirst())
let mode = args[0]

func source(_ p: String) -> CGImageSource { CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil)! }

func writeJPEG(_ img: CGImage, to path: String, quality: Double = 0.86) {
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    CGImageDestinationFinalize(dest)
}

/// Draws `img` into a float linear extended P3 buffer at `width`, applies
/// exposure and a soft clip, and returns an 8-bit Display P3 image.
func tonemapped(_ img: CGImage, width: Int, exposure: Float, softClip: Bool) -> CGImage {
    let height = Int(Double(img.height) * Double(width) / Double(img.width))
    let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    let info = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 32, bytesPerRow: 0, space: linear, bitmapInfo: info)!
    ctx.interpolationQuality = .high
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
    let f = ctx.data!.assumingMemoryBound(to: Float.self)
    let stride = ctx.bytesPerRow / 4
    for y in 0..<height {
        for x in 0..<width {
            let p = f + y * stride + x * 4
            for c in 0..<3 {
                var v = max(p[c], 0) * exposure
                if softClip, v > 0.8 { v = 0.8 + 0.2 * tanh((v - 0.8) / 0.2) }
                p[c] = min(v, 1)
            }
        }
    }
    let floatImage = ctx.makeImage()!
    let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
    let out = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    out.draw(floatImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    return out.makeImage()!
}

switch mode {
case "sim", "sdr":
    let src = source(args[1])
    let width = args.count > 3 ? Int(args[3])! : 900
    let img: CGImage
    if mode == "sim" {
        img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary)!
    } else {
        img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    }
    let exposure: Float = mode == "sim" ? 0.5 : 1.0
    writeJPEG(tonemapped(img, width: width, exposure: exposure, softClip: mode == "sim"), to: args[2])
    print("wrote \(args[2]) (peak \(img.calculatedContentHeadroom))")

case "tonemap":
    // ImageIO's own SDR rendition of the file, at normal exposure. This is
    // where a Headroom Adaptive Gain Curve shows: it steers the tone mapping.
    let src = source(args[1])
    let width = args.count > 3 ? Int(args[3])! : 900
    let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR] as CFDictionary)!
    writeJPEG(tonemapped(img, width: width, exposure: 1.0, softClip: false), to: args[2])
    print("wrote \(args[2])")

case "gainmap":
    let src = source(args[1])
    let width = args.count > 3 ? Int(args[3])! : 900
    let type = kCGImageAuxiliaryDataTypeISOGainMap
    guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, type) as? [CFString: Any],
          let data = info[kCGImageAuxiliaryDataInfoData] as? Data,
          let desc = info[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any],
          let w = desc["Width" as CFString] as? Int, let h = desc["Height" as CFString] as? Int,
          let bpr = desc["BytesPerRow" as CFString] as? Int else { fatalError("no gain map in \(args[1])") }
    let provider = CGDataProvider(data: data as CFData)!
    let gray = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: bpr,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    let height = h * width / w
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(gray, in: CGRect(x: 0, y: 0, width: width, height: height))
    writeJPEG(ctx.makeImage()!, to: args[2])
    print("wrote \(args[2])")

case "pair":
    let left = CGImageSourceCreateImageAtIndex(source(args[1]), 0, nil)!
    let right = CGImageSourceCreateImageAtIndex(source(args[2]), 0, nil)!
    let gutter = 12
    let w = left.width + gutter + right.width, h = max(left.height, right.height)
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.draw(left, in: CGRect(x: 0, y: h - left.height, width: left.width, height: left.height))
    ctx.draw(right, in: CGRect(x: left.width + gutter, y: h - right.height, width: right.width, height: right.height))
    writeJPEG(ctx.makeImage()!, to: args[3])
    print("wrote \(args[3])")

default:
    fatalError("unknown mode")
}
