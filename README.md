# sdr-hdr

A macOS command-line tool that puts HDR back into photos that an editor exported as SDR.

iPhone photos store HDR as an SDR base image plus a *gain map* that tells the display how much
brighter each region may go. Most editors drop the gain map on export, so the edited photo is
flat SDR. `sdr-hdr` can restore the original gain map onto your edit, or invent one when there is
no original to borrow from.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/squirrelsoft-dev/sdr-hdr/main/install.sh | sh
```

This downloads the notarized universal binary from the latest GitHub release, checks that it is
signed by SquirrelSoft, and installs it to `/usr/local/bin` (or `~/.local/bin` if that is not
writable). Requires macOS 27 or later. Files fetched with curl carry no quarantine flag, so you
will not see the "Apple could not verify" dialog that a browser download of a command-line tool
can trigger.

Options are passed as environment variables:

```sh
curl -fsSL https://raw.githubusercontent.com/squirrelsoft-dev/sdr-hdr/main/install.sh | VERSION=v0.2.0 INSTALL_DIR=~/bin sh
```

To uninstall, delete the binary:

```sh
rm /usr/local/bin/sdr-hdr
```

If you prefer to download the zip from the [releases page](https://github.com/squirrelsoft-dev/sdr-hdr/releases)
instead, the binary is notarized, but as a bare executable it cannot carry a stapled ticket, so the
first launch needs an internet connection for Gatekeeper to confirm it.

## Commands

```
sdr-hdr rebuild-gainmap    <edited-sdr-image> <output.heic> --from <original-iphone-photo>
sdr-hdr synthesize-gainmap <sdr-image>        <output.heic> [--stops <n>] [--knee <0-1>] [--blur <px>]
sdr-hdr embed-curve        <edited-hdr-image> <output-image> [--from <original>] [--stops <n>]
```

| Command | Use it when | What it does |
|---|---|---|
| `rebuild-gainmap` | You still have the original iPhone photo and the edit kept the same framing. | Copies the real gain map and metadata from the original onto your edited SDR pixels. Genuine HDR. |
| `synthesize-gainmap` | There is no original, or the framing changed. | Derives a gain map from the image's own luminance. An effect, not a restoration: clipped highlights only get brighter, not recovered. |
| `embed-curve` | You already have a true HDR export (PQ, HLG, or linear) and want Apple's adaptive tone mapping metadata on it. | Attaches a Headroom Adaptive Gain Curve to the ICC profile. The HDR pixels are untouched; what changes is how the system tone maps them. Refuses SDR input by design. |

## About the preview images below

Web pages cannot show HDR. Every before/after pair on this page is rendered through the same
pipeline: decoded to HDR, exposed **one stop down**, and soft-clipped. That gives the HDR lift room
to show on an SDR screen, which is why both panels look a little darker than the plain SDR file.
The left panel is always the SDR input, the right panel the tool's output. The gain map images
show where brightness is added: black means none, white means the full `--stops` lift.

The plain SDR input, at normal exposure, for reference:

![SDR input](examples/original-sdr.jpg)

## rebuild-gainmap

```sh
sdr-hdr rebuild-gainmap IMG_5330.png rebuild.heic --from IMG_5330.HEIC
```

Before (SDR export) / After (gain map restored from the iPhone original):

![rebuild-gainmap before and after](examples/rebuild-compare.jpg)

The copied gain map. Note that Apple's map lifts almost the whole scene, not just the highlights:

![rebuild-gainmap gain map](examples/rebuild-gainmap.jpg)

The output decodes identically to the untouched iPhone photo:

![iPhone original decoded to HDR](examples/iphone-original-hdr.jpg)

## synthesize-gainmap

The gain map is computed from linear luminance. Pixels below `--knee` are left alone. Above the
knee a smooth ramp rises to the full `--stops` lift at white. The map is then blurred by `--blur`
pixels (at the half-resolution of the gain map) to suppress speckle from 8-bit quantization.

| Option | Default | Effect |
|---|---|---|
| `--stops <n>` | `2` | Maximum lift above SDR white, in stops. 2 stops is 4x brighter. |
| `--knee <0-1>` | `0.5` | Linear luminance where the lift begins. Lower pulls more of the scene into HDR. |
| `--blur <px>` | `4` | Blur radius for the gain map. `0` disables it. Large values spread the lift into neighbouring areas and lower the peak. |

Measured headroom is the peak brightness ImageIO finds in the decoded output, relative to SDR white.

| Example | Command | Declared headroom | Measured headroom |
|---|---|---|---|
| Defaults | `synthesize-gainmap IMG_5330.png out.heic` | 4.00 | 3.21 |
| `--stops 1` | `synthesize-gainmap IMG_5330.png out.heic --stops 1` | 2.00 | 1.78 |
| `--stops 3` | `synthesize-gainmap IMG_5330.png out.heic --stops 3` | 8.00 | 5.78 |
| `--knee 0.25` | `synthesize-gainmap IMG_5330.png out.heic --knee 0.25` | 4.00 | 3.45 |
| `--knee 0.75` | `synthesize-gainmap IMG_5330.png out.heic --knee 0.75` | 4.00 | 2.65 |
| `--blur 0` | `synthesize-gainmap IMG_5330.png out.heic --blur 0` | 4.00 | 3.98 |
| `--blur 16` | `synthesize-gainmap IMG_5330.png out.heic --blur 16` | 4.00 | 1.62 |
| Strong | `synthesize-gainmap IMG_5330.png out.heic --stops 3 --knee 0.3 --blur 8` | 8.00 | 4.04 |

### Defaults

```sh
sdr-hdr synthesize-gainmap IMG_5330.png synth-default.heic
```

![defaults before and after](examples/synth-default-compare.jpg)

![defaults gain map](examples/synth-default-gainmap.jpg)

### `--stops`

`--stops` only changes how far the lift goes. The gain map itself is the same shape, so only the
after image changes.

```sh
sdr-hdr synthesize-gainmap IMG_5330.png synth-stops-1.heic --stops 1
```

![stops 1 before and after](examples/synth-stops-1-compare.jpg)

```sh
sdr-hdr synthesize-gainmap IMG_5330.png synth-stops-3.heic --stops 3
```

![stops 3 before and after](examples/synth-stops-3-compare.jpg)

### `--knee`

A lower knee lets more of the scene into HDR. A higher knee restricts the lift to the very
brightest pixels.

```sh
sdr-hdr synthesize-gainmap IMG_5330.png synth-knee-0.25.heic --knee 0.25
```

![knee 0.25 before and after](examples/synth-knee-0.25-compare.jpg)

![knee 0.25 gain map](examples/synth-knee-0.25-gainmap.jpg)

```sh
sdr-hdr synthesize-gainmap IMG_5330.png synth-knee-0.75.heic --knee 0.75
```

![knee 0.75 before and after](examples/synth-knee-0.75-compare.jpg)

![knee 0.75 gain map](examples/synth-knee-0.75-gainmap.jpg)

### `--blur`

Without blur, every pixel that crosses the knee is lifted on its own, which shows as speckle in
textured areas such as the crop field. Heavy blur smooths the map into soft pools of light but
also lowers the peak, because small bright details are averaged with their dark surroundings.

```sh
sdr-hdr synthesize-gainmap IMG_5330.png synth-blur-0.heic --blur 0
```

![blur 0 before and after](examples/synth-blur-0-compare.jpg)

![blur 0 gain map](examples/synth-blur-0-gainmap.jpg)

```sh
sdr-hdr synthesize-gainmap IMG_5330.png synth-blur-16.heic --blur 16
```

![blur 16 before and after](examples/synth-blur-16-compare.jpg)

![blur 16 gain map](examples/synth-blur-16-gainmap.jpg)

### Combined

```sh
sdr-hdr synthesize-gainmap IMG_5330.png synth-strong.heic --stops 3 --knee 0.3 --blur 8
```

![strong before and after](examples/synth-strong-compare.jpg)

![strong gain map](examples/synth-strong-gainmap.jpg)

## embed-curve

```sh
sdr-hdr embed-curve <edited-hdr-image> <output-image> [--from <original>] [--stops <n>]
```

This command works on images that are already HDR, such as a 16-bit PQ or HLG export. It adds a
Headroom Adaptive Gain Curve (HAGC) tag to the ICC profile. The curve tells Apple's rendering
pipeline how to tone map the content on displays with less headroom than the image needs, and it
also steers the SDR rendition the system derives from the file. The pixel data is not changed.

| Option | Default | Effect |
|---|---|---|
| `--stops <n>` | measured headroom of the input | Baseline headroom the curve is built for, in stops above SDR white. |
| `--from <original>` | none | Copies the curve out of the original if it has one. iPhone gain-map photos do not carry one, so their measured headroom is used as the baseline instead. |

The input used below, `IMG_5330-pq16.png`, is the iPhone original decoded to HDR and written as a
16-bit PNG in ITU-R BT.2100 PQ (see `examples/make-pq-png.swift`). It measures 6.4x headroom.
Decoded to HDR and shown one stop down, like the gain map examples above:

![16-bit PQ input](examples/pq16-input.jpg)

### Before and after

Because the HDR pixels do not change, these pairs show ImageIO's **SDR rendition** of each file at
normal exposure. Left is the input without a curve, right is the output with one. The curve pulls
the sky and the bright field back from clipping and keeps a little more contrast in the highlights.
The effect is deliberately gentle.

| Example | Command | Curve baseline |
|---|---|---|
| Default | `embed-curve IMG_5330-pq16.png out.heic` | 2.67 stops, measured from the input |
| `--stops 2` | `embed-curve IMG_5330-pq16.png out.heic --stops 2` | 2.00 stops |
| `--from` | `embed-curve IMG_5330-pq16.png out.heic --from IMG_5330.HEIC` | 2.59 stops, measured from the original |
| 8-bit editor export | `embed-curve IMG_5330-pq.png out.heic --stops 2` | 2.00 stops, after re-encoding (see below) |

```sh
sdr-hdr embed-curve IMG_5330-pq16.png embed-curve.heic
```

![embed-curve default, SDR renditions](examples/embed-curve-compare.jpg)

```sh
sdr-hdr embed-curve IMG_5330-pq16.png embed-curve-stops-2.heic --stops 2
```

![embed-curve stops 2, SDR renditions](examples/embed-curve-stops-2-compare.jpg)

```sh
sdr-hdr embed-curve IMG_5330-pq16.png embed-curve-from.heic --from IMG_5330.HEIC
```

![embed-curve from original, SDR renditions](examples/embed-curve-from-compare.jpg)

### Exports whose PQ profile has no CICP tag

Some editors export "Rec.2100 PQ" with a LUT-based ICC profile that lacks a CICP tag. ColorSync
needs that tag to know the transfer function, so it refuses to attach a curve. Those profiles also
place SDR white at a different PQ level than the system's BT.2100 PQ space, so simply relabeling
the pixels would halve their brightness. `embed-curve` detects this case, decodes the image through
its own profile, and re-encodes it as 16-bit BT.2100 PQ with SDR white at 203 nits. Appearance is
preserved and the curve attaches normally. The command prints a note when it does this.

`IMG_5330-pq.png` is such an export, 8-bit, made from the SDR edit rather than the HDR original, so
it has no real highlights. The pair below shows the system's SDR rendition before and after:

```sh
sdr-hdr embed-curve IMG_5330-pq.png embed-curve-8bit.heic --stops 2
```

![embed-curve on an 8-bit export without CICP, SDR renditions](examples/embed-curve-8bit-compare.jpg)

For real HDR results, export from your editor as 16-bit in Rec. 2100 PQ or HLG from the HDR
original, not from an SDR version. If you only have SDR, use `rebuild-gainmap` or
`synthesize-gainmap` instead.

## Building

Open `sdr-hdr.xcodeproj` and build the `sdr-hdr` scheme, or from the command line:

```sh
xcodebuild -project sdr-hdr.xcodeproj -scheme sdr-hdr -configuration Release \
  -destination 'generic/platform=macOS' SYMROOT="$PWD/dist" build
```

The binary lands in `dist/Release/sdr-hdr`.

### Building for distribution

Copies that other people download must be signed with a Developer ID Application certificate,
built with the hardened runtime, carry a secure timestamp, and be notarized. Plain `build` actions
also inject the `get-task-allow` debugging entitlement, which notarization rejects, so turn that
off:

```sh
xcodebuild -project sdr-hdr.xcodeproj -scheme sdr-hdr -configuration Release \
  -destination 'generic/platform=macOS' ONLY_ACTIVE_ARCH=NO ARCHS='arm64 x86_64' \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY='Developer ID Application' \
  ENABLE_HARDENED_RUNTIME=YES CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  OTHER_CODE_SIGN_FLAGS='--timestamp' SYMROOT="$PWD/dist" build
```

Then notarize. The credentials profile is created once with
`xcrun notarytool store-credentials` and an app-specific password:

```sh
cd dist/Release
zip -j sdr-hdr.zip sdr-hdr
xcrun notarytool submit sdr-hdr.zip --keychain-profile "notary" --wait
spctl -a -vv -t install sdr-hdr   # should report "accepted" with source=Notarized Developer ID
```

Ship the zip. A bare executable cannot have the ticket stapled, so Gatekeeper confirms the
notarization online the first time it runs.

## Regenerating the example images

`examples/make-examples.sh` runs every example above and renders the previews with
`examples/render.swift`. It expects `IMG_5330.png`, `IMG_5330.HEIC`, and `IMG_5330-pq.png` in
`~/Downloads` by default, and generates `IMG_5330-pq16.png` there with `examples/make-pq-png.swift`
if it is missing. Set `SRC` to point elsewhere. The full-size outputs go to
`~/Downloads/sdr-hdr-examples` (override with `HEIC_OUT`); only the previews live in the repo.
