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
//       including deriving the Headroom Adaptive Gain Curve (HAGC) when they
//       decode it to HDR. Requires that the edit kept the same framing.
//
//   embed-curve <edited-hdr-image> <output-image> [--from <original>] [--stops <n>]
//       Attaches an HAGC tag to the ICC profile of an HDR image whose profile
//       uses a PQ, HLG, or linear transfer function. With --from, the curve is
//       copied from the original; otherwise a reference-white tone mapping is
//       built from --stops or the measured headroom.

typealias GainCurve = ColorSyncProfile.HeadroomAdaptiveGainCurve

struct ToolError: Error, CustomStringConvertible {
    let description: String
}

let usage = """
usage:
  sdr-hdr rebuild-gainmap <edited-sdr-image> <output.heic> --from <original-iphone-photo>
  sdr-hdr embed-curve <edited-hdr-image> <output-image> [--from <original-iphone-photo>] [--stops <n>]
"""

// MARK: - Argument parsing

struct Arguments {
    var command: String
    var inputURL: URL
    var outputURL: URL
    var originalURL: URL?
    var stops: Float?

    init(_ args: [String]) throws {
        var positional: [String] = []
        var originalPath: String?
        var stops: Float?
        var index = 0
        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--from":
                index += 1
                guard index < args.count else { throw ToolError(description: "--from needs a path") }
                originalPath = args[index]
            case "--stops":
                index += 1
                guard index < args.count, let value = Float(args[index]) else {
                    throw ToolError(description: "--stops needs a number")
                }
                stops = value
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
/// orientation applied.
func rotateGainMap(_ data: Data, width: Int, height: Int, bytesPerRow: Int,
                   orientation: CGImagePropertyOrientation) throws -> (data: Data, width: Int, height: Int) {
    switch orientation {
    case .up:
        return (data, width, height)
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

    // Verify: decoding to HDR should now yield headroom and a derived curve.
    let (_, hdr) = try loadHDRImage(at: arguments.outputURL)
    let hasCurve = ColorSyncProfileContainsHeadroomAdaptiveGainCurve(try profile(for: hdr))
    print(String(format: "Wrote %@: HDR headroom %.2f, adaptive gain curve derived: %@",
                 arguments.outputURL.path, hdr.contentHeadroom, hasCurve ? "yes" : "no"))
    guard hasCurve else {
        throw ToolError(description: "The output decoded without an adaptive gain curve")
    }
}

// MARK: - embed-curve

/// Returns the raw HAGC payload embedded in the original photo, if any.
func existingCurveMetadata(at url: URL) throws -> Data? {
    let (_, image) = try loadHDRImage(at: url)
    return try profile(for: image).headroomAdaptiveGainCurveMetadata
}

/// Builds the system's default reference-white tone mapping for a baseline headroom.
func referenceWhiteCurve(stops: Float) throws -> GainCurve {
    let toneMapping = try GainCurve.ColorVolumeTransform.ToneMapping(
        baselineHeadroomStops: stops,
        method: .referenceWhiteBased)
    return try GainCurve(colorVolumeTransform: GainCurve.ColorVolumeTransform(adaptiveToneMapping: toneMapping))
}

/// Copies the descriptive metadata blocks from the edited file so EXIF and
/// similar information survive the rewrite.
func carriedProperties(from source: CGImageSource) -> CFDictionary? {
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
    return kept as CFDictionary
}

func embedCurve(_ arguments: Arguments) throws {
    let (editedSource, edited) = try loadHDRImage(at: arguments.inputURL)
    let editedProfile = try profile(for: edited)

    if ColorSyncProfileContainsHeadroomAdaptiveGainCurve(editedProfile) {
        print("Input already carries an adaptive gain curve; replacing it.")
    }

    let taggedProfile: ColorSyncProfile?
    if let originalURL = arguments.originalURL {
        guard let metadata = try existingCurveMetadata(at: originalURL) else {
            throw ToolError(description: "No adaptive gain curve could be derived from \(originalURL.path)")
        }
        print("Copying \(metadata.count)-byte curve from \(originalURL.lastPathComponent)")
        taggedProfile = editedProfile.adding(headroomAdaptiveGainCurveMetadata: metadata)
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
        in Rec. 2100 PQ/HLG), not as an SDR image. For an SDR edit, use rebuild-gainmap instead.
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
    CGImageDestinationAddImage(destination, tagged, carriedProperties(from: editedSource))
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
