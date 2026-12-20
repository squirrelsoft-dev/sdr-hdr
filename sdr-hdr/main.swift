import Foundation
import CoreGraphics
import ImageIO
import ColorSync
import UniformTypeIdentifiers

// sdr-hdr: put HDR tone-mapping information back into photos that an editor
// exported without it.
//
// Subcommands:
//
//   rebuild-gainmap <edited-sdr-image> <output.heic> --from <original-iphone-photo>
//       Builds an iPhone-style gain-map HEIC: the edited SDR image becomes the
//       base layer, and the gain map plus EXIF/Maker metadata are copied from
//       the original. Apple apps treat the result exactly like the original,
//       applying the same gain-map tone mapping when they decode it to HDR.
//       Requires that the edit kept the same framing.
//
//   synthesize-gainmap <sdr-image> <output.heic> [--stops <n>] [--knee <0-1>] [--blur <px>]
//       Invents HDR for an SDR image that has no original to borrow from. A
//       gain map is derived from the image's own luminance: pixels below the
//       knee are left alone, and brighter pixels are lifted smoothly up to
//       --stops above SDR white. Clipped highlights cannot be recovered, only
//       brightened, so this is an effect rather than a restoration.
//
//   embed-curve <edited-hdr-image> <output-image> [--from <original>] [--stops <n>]
//       Attaches an HAGC tag to the ICC profile of an HDR image whose profile
//       uses a PQ, HLG, or linear transfer function. Profiles that lack a CICP
//       tag but are clearly Rec. 2100 PQ/HLG are relabeled with the system's
//       equivalent first. With --from, the curve is copied from the original
//       when it has one; iPhone gain-map photos do not, so their measured
//       headroom seeds a reference-white tone mapping instead. Without --from,
//       the baseline comes from --stops or the input's measured headroom.

typealias GainCurve = ColorSyncProfile.HeadroomAdaptiveGainCurve

struct ToolError: Error, CustomStringConvertible {
    let description: String
}

let usage = """
usage:
  sdr-hdr rebuild-gainmap <edited-sdr-image> <output.heic> --from <original-iphone-photo>
  sdr-hdr synthesize-gainmap <sdr-image> <output.heic> [--stops <n>] [--knee <0-1>] [--blur <px>]
  sdr-hdr embed-curve <edited-hdr-image> <output-image> [--from <original-iphone-photo>] [--stops <n>]
"""

// MARK: - Argument parsing

struct Arguments {
    var command: String
    var inputURL: URL
    var outputURL: URL
    var originalURL: URL?
    var stops: Float?
    var knee: Float?
    var blur: Int?

    init(_ args: [String]) throws {
        var positional: [String] = []
        var originalPath: String?
        var stops: Float?
        var knee: Float?
        var blur: Int?
        var index = 0

        /// Consumes the value following a flag and parses it.
        func value<T: LosslessStringConvertible>(for flag: String, as type: T.Type) throws -> T {
            index += 1
            guard index < args.count, let parsed = T(args[index]) else {
                throw ToolError(description: "\(flag) needs a \(type == Int.self ? "whole number" : "number")")
            }
            return parsed
        }

        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--from":
                index += 1
                guard index < args.count else { throw ToolError(description: "--from needs a path") }
                originalPath = args[index]
            case "--stops":
                stops = try value(for: arg, as: Float.self)
            case "--knee":
                knee = try value(for: arg, as: Float.self)
            case "--blur":
                blur = try value(for: arg, as: Int.self)
            default:
                positional.append(arg)
            }
            index += 1
        }
        guard positional.count == 3 else { throw ToolError(description: usage) }
        command = positional[0]
        inputURL = URL(fileURLWithPath: positional[1])
        outputURL = URL(fileURLWithPath: positional[2])
        originalURL = originalPath.map { URL(fileURLWithPath: $0) }
        self.stops = stops
        self.knee = knee
        self.blur = blur
    }
}

// MARK: - Shared image helpers

func openSource(_ url: URL) throws -> CGImageSource {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
        throw ToolError(description: "Cannot open \(url.path)")
    }
    return source
}

/// Decodes the first image in a file to HDR so ImageIO attaches any derived
/// HAGC metadata to the image's color space.
func loadHDRImage(at url: URL) throws -> (source: CGImageSource, image: CGImage) {
    let source = try openSource(url)
    let options = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
        throw ToolError(description: "Cannot decode \(url.path)")
    }
    return (source, image)
}

/// Builds a ColorSync profile from the image's color space.
func profile(for image: CGImage) throws -> ColorSyncProfile {
    guard let colorSpace = image.colorSpace,
          let iccData = colorSpace.copyICCData(),
          let profile = ColorSyncProfileCreate(iccData, nil)?.takeRetainedValue() else {
        throw ToolError(description: "Image has no ICC-representable color space")
    }
    return profile
}

func properties(of source: CGImageSource) -> [CFString: Any] {
    (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
}

/// Picks a UTType for the output from its file extension.
func outputType(for url: URL) throws -> UTType {
    guard let type = UTType(filenameExtension: url.pathExtension),
          type.conforms(to: .image) else {
        throw ToolError(description: "Unknown output image type for extension '\(url.pathExtension)'")
    }
    return type
}

// MARK: - rebuild-gainmap

/// Rotates an 8-bit single-channel buffer so a gain map stored for an image
/// with EXIF `orientation` lines up with pixels that already have that
/// orientation applied. The result is always tightly packed (one byte per
/// pixel, no row padding), so callers can describe it with BytesPerRow == Width.
func rotateGainMap(_ data: Data, width: Int, height: Int, bytesPerRow: Int,
                   orientation: CGImagePropertyOrientation) throws -> (data: Data, width: Int, height: Int) {
    switch orientation {
    case .up:
        // No rotation, but the source rows may be padded (e.g. 2856 px stored
        // at 3200 bytes/row). Strip the padding so the stride matches the width.
        guard bytesPerRow != width else { return (data, width, height) }
        var packed = [UInt8](repeating: 0, count: width * height)
        data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            for y in 0..<height {
                let row = src[(y * bytesPerRow)..<(y * bytesPerRow + width)]
                packed.replaceSubrange((y * width)..<((y + 1) * width), with: row)
            }
        }
        return (Data(packed), width, height)
    case .right, .left, .down:
        break
    default:
        throw ToolError(description: "Unsupported EXIF orientation \(orientation.rawValue) in the original")
    }
    let swaps = orientation == .right || orientation == .left
    let newWidth = swaps ? height : width
    let newHeight = swaps ? width : height
    var out = [UInt8](repeating: 0, count: newWidth * newHeight)
    data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
        for y in 0..<height {
            for x in 0..<width {
                let value = src[y * bytesPerRow + x]
                let (nx, ny): (Int, Int)
                switch orientation {
                case .right: (nx, ny) = (height - 1 - y, x)          // 90° clockwise
                case .left:  (nx, ny) = (y, width - 1 - x)           // 90° counter-clockwise
                default:     (nx, ny) = (width - 1 - x, height - 1 - y) // 180°
                }
                out[ny * newWidth + nx] = value
            }
        }
    }
    return (Data(out), newWidth, newHeight)
}

/// Copies a gain map out of the original, rotated to match the edited pixels.
func gainMapInfo(from source: CGImageSource, type: CFString,
                 orientation: CGImagePropertyOrientation) throws -> [CFString: Any]? {
    guard var info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, type) as? [CFString: Any] else {
        return nil
    }
    guard let data = info[kCGImageAuxiliaryDataInfoData] as? Data,
          var description = info[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any],
          let width = description["Width" as CFString] as? Int,
          let height = description["Height" as CFString] as? Int,
          let bytesPerRow = description["BytesPerRow" as CFString] as? Int,
          let format = description["PixelFormat" as CFString] as? UInt32 else {
        throw ToolError(description: "Gain map auxiliary data is missing its description")
    }
    // 'L008': one 8-bit channel. Other layouts would need a different rotation.
    guard format == 0x4C303038 else {
        throw ToolError(description: String(format: "Unsupported gain map pixel format 0x%08X", format))
    }
    let rotated = try rotateGainMap(data, width: width, height: height, bytesPerRow: bytesPerRow, orientation: orientation)
    // The description below declares a tight stride; make sure the buffer agrees,
    // otherwise ImageIO reads the rows at the wrong offsets and the map is garbage.
    guard rotated.data.count == rotated.width * rotated.height else {
        throw ToolError(description: "Internal error: gain map buffer is \(rotated.data.count) bytes but \(rotated.width)x\(rotated.height) was expected")
    }
    description["Width" as CFString] = rotated.width
    description["Height" as CFString] = rotated.height
    description["BytesPerRow" as CFString] = rotated.width
    info[kCGImageAuxiliaryDataInfoData] = rotated.data
    info[kCGImageAuxiliaryDataInfoDataDescription] = description
    return info
}

/// Redraws the edited image into the original base layer's pixel layout.
func convertBase(_ image: CGImage, like reference: CGImage) throws -> CGImage {
    guard let space = reference.colorSpace,
          let context = CGContext(data: nil, width: image.width, height: image.height,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        throw ToolError(description: "Cannot create a bitmap in the original's color space")
    }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let converted = context.makeImage() else {
        throw ToolError(description: "Bitmap conversion failed")
    }
    return converted
}

func rebuildGainMap(_ arguments: Arguments) throws {
    guard let originalURL = arguments.originalURL else {
        throw ToolError(description: "rebuild-gainmap needs --from <original-iphone-photo>")
    }
    guard arguments.outputURL.pathExtension.lowercased() == "heic" else {
        throw ToolError(description: "rebuild-gainmap writes HEIC; use a .heic output path")
    }

    let original = try openSource(originalURL)
    let originalProps = properties(of: original)
    let orientationValue = (originalProps[kCGImagePropertyOrientation] as? UInt32) ?? 1
    let orientation = CGImagePropertyOrientation(rawValue: orientationValue) ?? .up
    guard let originalBase = CGImageSourceCreateImageAtIndex(original, 0, nil) else {
        throw ToolError(description: "Cannot decode \(originalURL.path)")
    }

    let edited = try openSource(arguments.inputURL)
    guard let editedImage = CGImageSourceCreateImageAtIndex(edited, 0, nil) else {
        throw ToolError(description: "Cannot decode \(arguments.inputURL.path)")
    }
    let editedOrientation = (properties(of: edited)[kCGImagePropertyOrientation] as? UInt32) ?? 1
    guard editedOrientation == 1 else {
        throw ToolError(description: "The edited image carries EXIF orientation \(editedOrientation); export it with the rotation baked in")
    }

    // The edited pixels must match the original's displayed size.
    let swaps = orientation == .right || orientation == .left
    let displayedWidth = swaps ? originalBase.height : originalBase.width
    let displayedHeight = swaps ? originalBase.width : originalBase.height
    guard editedImage.width == displayedWidth, editedImage.height == displayedHeight else {
        throw ToolError(description: """
        Size mismatch: edited image is \(editedImage.width)x\(editedImage.height) but the original \
        displays at \(displayedWidth)x\(displayedHeight). The gain map only lines up if the framing is unchanged.
        """)
    }

    let gainMaps = try [kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap].compactMap {
        type -> (CFString, [CFString: Any])? in
        guard let info = try gainMapInfo(from: original, type: type, orientation: orientation) else { return nil }
        return (type, info)
    }
    guard !gainMaps.isEmpty else {
        throw ToolError(description: "\(originalURL.lastPathComponent) has no gain map to copy")
    }

    let base = try convertBase(editedImage, like: originalBase)

    // Carry the original's metadata, but describe the pixels as already upright.
    var props = originalProps
    props[kCGImagePropertyOrientation] = 1
    if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
        tiff[kCGImagePropertyTIFFOrientation] = 1
        props[kCGImagePropertyTIFFDictionary] = tiff
    }
    props[kCGImagePropertyPixelWidth] = base.width
    props[kCGImagePropertyPixelHeight] = base.height
    props[kCGImageDestinationLossyCompressionQuality] = 0.95

    guard let destination = CGImageDestinationCreateWithURL(
        arguments.outputURL as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
        throw ToolError(description: "Cannot create \(arguments.outputURL.path)")
    }
    CGImageDestinationAddImage(destination, base, props as CFDictionary)
    for (type, info) in gainMaps {
        CGImageDestinationAddAuxiliaryDataInfo(destination, type, info as CFDictionary)
        print("Copied \(type as String) gain map, rotated for orientation \(orientation.rawValue)")
    }
    guard CGImageDestinationFinalize(destination) else {
        throw ToolError(description: "Failed to write \(arguments.outputURL.path)")
    }

    // Verify: decoding to HDR should pick up the gain map. The declared headroom
    // comes straight from the copied metadata, so also report the headroom
    // measured from the decoded pixels next to the original's. A large gap
    // means the gain map is not lining up with the base (or the edit changed
    // the brightness substantially).
    //
    // Note: gain-map HEICs do not carry an HAGC tag; the decoded profile uses
    // Apple's 'hdgm' tag instead, so ColorSyncProfileContainsHeadroomAdaptiveGainCurve
    // is false even for untouched iPhone photos and is not a useful check here.
    let (_, hdr) = try loadHDRImage(at: arguments.outputURL)
    let (_, originalHDR) = try loadHDRImage(at: originalURL)
    let measured = hdr.calculatedContentHeadroom
    let expected = originalHDR.calculatedContentHeadroom
    print(String(format: "Wrote %@: HDR headroom %.2f declared, %.2f measured (original measures %.2f)",
                 arguments.outputURL.path, hdr.contentHeadroom, measured, expected))
    guard hdr.contentHeadroom > 1 else {
        throw ToolError(description: "The output decoded as SDR; the gain map was not picked up")
    }
    if abs(measured - expected) > 0.25 * expected {
        print("warning: measured headroom differs from the original by more than 25%; check that the HDR rendering looks right")
    }
}

// MARK: - synthesize-gainmap

/// Renders the image into a linear Display P3 float bitmap at the given size
/// and returns one relative-luminance value per pixel, top row first.
func linearLuminance(of image: CGImage, width: Int, height: Int) throws -> [Float] {
    guard let space = CGColorSpace(name: CGColorSpace.linearDisplayP3) else {
        throw ToolError(description: "Linear Display P3 is unavailable")
    }
    let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
        | CGBitmapInfo.floatComponents.rawValue
        | CGBitmapInfo.byteOrder32Little.rawValue
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 32,
                                  bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo),
          let buffer = context.data else {
        throw ToolError(description: "Cannot create a linear float bitmap")
    }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

    let floats = buffer.assumingMemoryBound(to: Float.self)
    let stride = context.bytesPerRow / MemoryLayout<Float>.size
    var luminance = [Float](repeating: 0, count: width * height)
    for y in 0..<height {
        for x in 0..<width {
            let pixel = floats + y * stride + x * 4
            // Luminance coefficients for the Display P3 primaries.
            luminance[y * width + x] = 0.2290 * pixel[0] + 0.6917 * pixel[1] + 0.0793 * pixel[2]
        }
    }
    return luminance
}

/// Separable box blur with clamped edges, run twice to approximate a Gaussian.
/// Softens the gain map so 8-bit quantization noise near the knee does not
/// turn into HDR speckle.
func boxBlur(_ values: inout [Float], width: Int, height: Int, radius: Int) {
    guard radius > 0 else { return }
    var prefix = [Float](repeating: 0, count: max(width, height) + 1)
    for _ in 0..<2 {
        for y in 0..<height {
            for x in 0..<width { prefix[x + 1] = prefix[x] + values[y * width + x] }
            for x in 0..<width {
                let lo = max(0, x - radius), hi = min(width - 1, x + radius)
                values[y * width + x] = (prefix[hi + 1] - prefix[lo]) / Float(hi - lo + 1)
            }
        }
        for x in 0..<width {
            for y in 0..<height { prefix[y + 1] = prefix[y] + values[y * width + x] }
            for y in 0..<height {
                let lo = max(0, y - radius), hi = min(height - 1, y + radius)
                values[y * width + x] = (prefix[hi + 1] - prefix[lo]) / Float(hi - lo + 1)
            }
        }
    }
}

/// Builds the ISO 21496-1 style gain map metadata that Apple's decoder reads
/// from the HDRToneMap XMP namespace. The map is encoded with Gamma 1 and a
/// range of 0...`stops`, so a pixel value v means a gain of 2^(v/255 * stops).
func gainMapMetadata(stops: Float) throws -> CGImageMetadata {
    let maxText = String(format: "%.6f", stops)
    let xmp = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="XMP Core 6.0.0">
       <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
                xmlns:HDRToneMap="http://ns.apple.com/HDRToneMap/1.0/">
             <HDRToneMap:Version>1</HDRToneMap:Version>
             <HDRToneMap:BaseHeadroom>0.000000</HDRToneMap:BaseHeadroom>
             <HDRToneMap:AlternateHeadroom>\(maxText)</HDRToneMap:AlternateHeadroom>
             <HDRToneMap:ChannelMetadata>
                <rdf:Seq>
                   <rdf:li rdf:parseType="Resource">
                      <HDRToneMap:GainMapMin>0.000000</HDRToneMap:GainMapMin>
                      <HDRToneMap:GainMapMax>\(maxText)</HDRToneMap:GainMapMax>
                      <HDRToneMap:Gamma>1.000000</HDRToneMap:Gamma>
                      <HDRToneMap:BaseOffset>0.000010</HDRToneMap:BaseOffset>
                      <HDRToneMap:AlternateOffset>0.000010</HDRToneMap:AlternateOffset>
                   </rdf:li>
                </rdf:Seq>
             </HDRToneMap:ChannelMetadata>
             <HDRToneMap:BaseColorIsWorkingColor>True</HDRToneMap:BaseColorIsWorkingColor>
          </rdf:Description>
       </rdf:RDF>
    </x:xmpmeta>
    """
    guard let data = xmp.data(using: .utf8),
          let metadata = CGImageMetadataCreateFromXMPData(data as CFData) else {
        throw ToolError(description: "Could not build gain map metadata")
    }
    return metadata
}

func synthesizeGainMap(_ arguments: Arguments) throws {
    guard arguments.outputURL.pathExtension.lowercased() == "heic" else {
        throw ToolError(description: "synthesize-gainmap writes HEIC; use a .heic output path")
    }
    let stops = arguments.stops ?? 2
    let knee = arguments.knee ?? 0.5
    let blurRadius = arguments.blur ?? 4
    guard stops > 0 else { throw ToolError(description: "--stops must be greater than 0") }
    guard knee >= 0, knee < 1 else { throw ToolError(description: "--knee must be between 0 and 1 (exclusive)") }
    guard blurRadius >= 0 else { throw ToolError(description: "--blur must be 0 or more") }

    let source = try openSource(arguments.inputURL)
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw ToolError(description: "Cannot decode \(arguments.inputURL.path)")
    }
    if CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil
        || CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil {
        print("note: the input already has a gain map; it will be replaced with a synthesized one")
    }

    // Base layer: 8-bit, no alpha, in the input's own color space. The gain
    // map is computed from, and stored against, these unrotated pixels, so any
    // EXIF orientation carried over below applies to both equally.
    let base = try convertBase(image, like: image)

    // Half-resolution map, like iPhone photos. Everything below the knee keeps
    // a gain of 1; above it, a smoothstep ramps up to the full `stops`.
    let mapWidth = max(1, base.width / 2)
    let mapHeight = max(1, base.height / 2)
    var fraction = try linearLuminance(of: base, width: mapWidth, height: mapHeight)
    for i in fraction.indices {
        let t = min(max((fraction[i] - knee) / (1 - knee), 0), 1)
        fraction[i] = t * t * (3 - 2 * t)
    }
    boxBlur(&fraction, width: mapWidth, height: mapHeight, radius: blurRadius)
    var pixels = [UInt8](repeating: 0, count: mapWidth * mapHeight)
    for i in pixels.indices {
        pixels[i] = UInt8((min(max(fraction[i], 0), 1) * 255).rounded())
    }

    let description: [CFString: Any] = [
        "Width" as CFString: mapWidth,
        "Height" as CFString: mapHeight,
        "BytesPerRow" as CFString: mapWidth,
        "PixelFormat" as CFString: UInt32(0x4C303038), // 'L008'
    ]
    let info: [CFString: Any] = [
        kCGImageAuxiliaryDataInfoData: Data(pixels),
        kCGImageAuxiliaryDataInfoDataDescription: description,
        kCGImageAuxiliaryDataInfoMetadata: try gainMapMetadata(stops: stops),
    ]

    var props = carriedProperties(from: source)
    props[kCGImageDestinationLossyCompressionQuality] = 0.95

    guard let destination = CGImageDestinationCreateWithURL(
        arguments.outputURL as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
        throw ToolError(description: "Cannot create \(arguments.outputURL.path)")
    }
    CGImageDestinationAddImage(destination, base, props as CFDictionary)
    CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeISOGainMap, info as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
        throw ToolError(description: "Failed to write \(arguments.outputURL.path)")
    }

    let (_, hdr) = try loadHDRImage(at: arguments.outputURL)
    print(String(format: "Synthesized %dx%d gain map: up to %.2f stops (%.1fx) above a luminance knee of %.2f, blur radius %d",
                 mapWidth, mapHeight, stops, pow(2, stops), knee, blurRadius))
    print(String(format: "Wrote %@: HDR headroom %.2f declared, %.2f measured",
                 arguments.outputURL.path, hdr.contentHeadroom, hdr.calculatedContentHeadroom))
    guard hdr.contentHeadroom > 1 else {
        throw ToolError(description: "The output decoded as SDR; the gain map was not picked up")
    }
}

// MARK: - embed-curve

/// Returns the raw HAGC payload embedded in the original photo, if any.
func existingCurveMetadata(at url: URL) throws -> Data? {
    let (_, image) = try loadHDRImage(at: url)
    return try profile(for: image).headroomAdaptiveGainCurveMetadata
}

/// Re-encodes an image as 16-bit ITU-R BT.2100 PQ while preserving its
/// appearance: whatever the input profile calls SDR white lands on PQ's
/// 203-nit reference white, which is where the system PQ color space expects it.
func reencodedAsPQ(_ image: CGImage) throws -> CGImage {
    let width = image.width, height = image.height
    guard let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020),
          let pqSpace = CGColorSpace(name: CGColorSpace.itur_2100_PQ) else {
        throw ToolError(description: "BT.2020 color spaces are unavailable")
    }
    let floatInfo = CGImageAlphaInfo.noneSkipLast.rawValue
        | CGBitmapInfo.floatComponents.rawValue
        | CGBitmapInfo.byteOrder32Little.rawValue
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 32,
                                  bytesPerRow: 0, space: linearSpace, bitmapInfo: floatInfo),
          let buffer = context.data else {
        throw ToolError(description: "Cannot create a linear float bitmap")
    }
    // Core Graphics decodes through the input's own ICC profile here, so 1.0
    // in the buffer is that profile's idea of SDR white.
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let floats = buffer.assumingMemoryBound(to: Float.self)
    let stride = context.bytesPerRow / MemoryLayout<Float>.size

    // SMPTE ST 2084 (PQ) inverse EOTF.
    let m1: Float = 2610.0 / 16384, m2: Float = 2523.0 / 4096 * 128
    let c1: Float = 3424.0 / 4096, c2: Float = 2413.0 / 4096 * 32, c3: Float = 2392.0 / 4096 * 32
    let referenceWhite: Float = 203
    func encode(_ linear: Float) -> UInt16 {
        let y = max(linear, 0) * referenceWhite / 10000
        let ym = powf(y, m1)
        let signal = powf((c1 + c2 * ym) / (1 + c3 * ym), m2)
        return UInt16(min(signal, 1) * 65535 + 0.5)
    }

    var pixels = [UInt16](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let source = floats + y * stride + x * 4
            let offset = (y * width + x) * 4
            pixels[offset] = encode(source[0])
            pixels[offset + 1] = encode(source[1])
            pixels[offset + 2] = encode(source[2])
            pixels[offset + 3] = UInt16.max
        }
    }
    let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
    guard let provider = CGDataProvider(data: data as CFData),
          let result = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
                               bytesPerRow: width * 8, space: pqSpace, bitmapInfo: bitmapInfo,
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
        throw ToolError(description: "Could not build the PQ image")
    }
    return result
}

/// ColorSync only attaches a curve to profiles whose CICP tag says PQ, HLG, or
/// linear. Some exporters (including Apple's own "Rec.2100 PQ" display profile)
/// write LUT-based profiles without that tag. Those profiles also disagree with
/// the system PQ space about where SDR white sits, so a plain relabel would
/// halve the brightness. When the description shows the file is meant to be
/// HDR, re-encode it into the system PQ space instead.
func imageWithCICPProfile(_ image: CGImage, current: ColorSyncProfile) throws -> (image: CGImage, profile: ColorSyncProfile) {
    if ColorSyncProfileContainsTag(current, "cicp" as CFString) {
        return (image, current)
    }
    let description = (ColorSyncProfileCopyDescriptionString(current)?.takeRetainedValue() as String?) ?? "untitled"
    let looksHDR = description.localizedCaseInsensitiveContains("PQ")
        || description.contains("2084")
        || description.localizedCaseInsensitiveContains("HLG")
    guard looksHDR else {
        throw ToolError(description: """
        The input profile '\(description)' has no CICP tag, so ColorSync cannot tell whether it is \
        PQ, HLG, or linear. Re-export with a Rec. 2100 PQ or HLG profile.
        """)
    }
    print("note: profile '\(description)' has no CICP tag; re-encoding as 16-bit ITU-R BT.2100 PQ with SDR white at 203 nits (appearance preserved)")
    let reencoded = try reencodedAsPQ(image)
    return (reencoded, try profile(for: reencoded))
}

/// Builds the system's default reference-white tone mapping for a baseline headroom.
func referenceWhiteCurve(stops: Float) throws -> GainCurve {
    let toneMapping = try GainCurve.ColorVolumeTransform.ToneMapping(
        baselineHeadroomStops: stops,
        method: .referenceWhiteBased)
    return try GainCurve(colorVolumeTransform: GainCurve.ColorVolumeTransform(adaptiveToneMapping: toneMapping))
}

/// Copies the descriptive metadata blocks from the input file so EXIF and
/// similar information survive the rewrite.
func carriedProperties(from source: CGImageSource) -> [CFString: Any] {
    let all = properties(of: source)
    let keys: [CFString] = [
        kCGImagePropertyOrientation,
        kCGImagePropertyExifDictionary,
        kCGImagePropertyTIFFDictionary,
        kCGImagePropertyGPSDictionary,
        kCGImagePropertyIPTCDictionary,
    ]
    var kept: [CFString: Any] = [:]
    for key in keys {
        if let value = all[key] { kept[key] = value }
    }
    return kept
}

func embedCurve(_ arguments: Arguments) throws {
    let (editedSource, loaded) = try loadHDRImage(at: arguments.inputURL)
    let (edited, editedProfile) = try imageWithCICPProfile(loaded, current: try profile(for: loaded))

    if ColorSyncProfileContainsHeadroomAdaptiveGainCurve(editedProfile) {
        print("Input already carries an adaptive gain curve; replacing it.")
    }

    let taggedProfile: ColorSyncProfile?
    if let originalURL = arguments.originalURL, let metadata = try existingCurveMetadata(at: originalURL) {
        print("Copying \(metadata.count)-byte curve from \(originalURL.lastPathComponent)")
        taggedProfile = editedProfile.adding(headroomAdaptiveGainCurveMetadata: metadata)
    } else if let originalURL = arguments.originalURL {
        // iPhone gain-map photos carry no curve to copy, so derive the baseline
        // headroom from the original's decoded HDR content instead.
        let (_, originalHDR) = try loadHDRImage(at: originalURL)
        let stops = arguments.stops ?? log2(max(originalHDR.calculatedContentHeadroom, 1))
        print(String(format: "%@ has no adaptive gain curve to copy; embedding reference-white tone mapping with %.2f stops, its measured headroom",
                     originalURL.lastPathComponent, stops))
        taggedProfile = editedProfile.adding(headroomAdaptiveGainCurve: try referenceWhiteCurve(stops: stops))
    } else {
        // Content headroom is linear; the curve wants stops (log2).
        let measured = log2(max(edited.calculatedContentHeadroom, 1))
        let stops = arguments.stops ?? measured
        print(String(format: "Embedding reference-white tone mapping with %.2f stops of headroom", stops))
        taggedProfile = editedProfile.adding(headroomAdaptiveGainCurve: try referenceWhiteCurve(stops: stops))
    }

    guard let taggedProfile else {
        throw ToolError(description: """
        Could not attach the curve. The edited image's profile must use a PQ, HLG, or linear \
        transfer function. Export it from your editor as 16-bit HDR (for example HEIC or PNG \
        in Rec. 2100 PQ/HLG), not as an SDR image. For an SDR edit, use rebuild-gainmap (with the \
        original photo) or synthesize-gainmap (without one) instead.
        """)
    }

    guard let taggedSpace = CGColorSpaceCreateWithColorSyncProfile(taggedProfile, nil),
          let tagged = edited.copy(colorSpace: taggedSpace) else {
        throw ToolError(description: "Could not relabel the image with the tagged profile")
    }

    let type = try outputType(for: arguments.outputURL)
    guard let destination = CGImageDestinationCreateWithURL(
        arguments.outputURL as CFURL, type.identifier as CFString, 1, nil) else {
        throw ToolError(description: "Cannot create \(arguments.outputURL.path)")
    }
    CGImageDestinationAddImage(destination, tagged, carriedProperties(from: editedSource) as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
        throw ToolError(description: "Failed to write \(arguments.outputURL.path)")
    }

    let (_, written) = try loadHDRImage(at: arguments.outputURL)
    guard ColorSyncProfileContainsHeadroomAdaptiveGainCurve(try profile(for: written)) else {
        throw ToolError(description: "Wrote the file, but the curve did not survive the \(type.identifier) container")
    }
    print("Wrote \(arguments.outputURL.path) with adaptive gain curve embedded.")
}

// MARK: - Main

func run() throws {
    let arguments = try Arguments(Array(CommandLine.arguments.dropFirst()))
    switch arguments.command {
    case "rebuild-gainmap": try rebuildGainMap(arguments)
    case "synthesize-gainmap": try synthesizeGainMap(arguments)
    case "embed-curve": try embedCurve(arguments)
    default: throw ToolError(description: "Unknown command '\(arguments.command)'\n\(usage)")
    }
}

do {
    try run()
} catch {
    FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
    exit(1)
}
