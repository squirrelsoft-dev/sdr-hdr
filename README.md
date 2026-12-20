# sdr-hdr

A macOS command-line tool that puts HDR back into photos that an editor exported as SDR.

iPhone photos store HDR as an SDR base image plus a *gain map* that tells the display how much
brighter each region may go. Most editors drop the gain map on export, so the edited photo is
flat SDR. `sdr-hdr` can restore the original gain map onto your edit, or invent one when there is
no original to borrow from.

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
| `embed-curve` | You already have a true HDR export (PQ, HLG, or linear) and want Apple's adaptive tone mapping metadata on it. | Attaches a Headroom Adaptive Gain Curve to the ICC profile. Refuses SDR input by design. |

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
sdr-hdr embed-curve edited-hdr.heic output.heic --stops 2
```

This command works on images that are already HDR. It adds a Headroom Adaptive Gain Curve tag to
the ICC profile so Apple displays with less headroom than the content can tone map it gracefully.
There is no visual example here because the difference only appears on displays with limited
headroom. If you pass an SDR image it will tell you to use one of the gain map commands instead.

## Building

Open `sdr-hdr.xcodeproj` and build the `sdr-hdr` scheme, or from the command line:

```sh
xcodebuild -project sdr-hdr.xcodeproj -scheme sdr-hdr -configuration Release \
  -destination 'generic/platform=macOS' SYMROOT="$PWD/dist" build
```

The binary lands in `dist/Release/sdr-hdr`. For distribution outside your own Mac, sign with a
Developer ID Application certificate, enable the hardened runtime, and notarize the result.

## Regenerating the example images

`examples/make-examples.sh` runs every example above and renders the previews with
`examples/render.swift`. It expects `IMG_5330.png` and `IMG_5330.HEIC` in `~/Downloads` by
default; set `SRC` to point elsewhere.
