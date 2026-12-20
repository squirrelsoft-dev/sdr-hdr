#!/bin/zsh
# Regenerates the example HEICs and the README preview images.
#
#   SRC       folder holding IMG_5330.png (SDR export) and IMG_5330.HEIC (iPhone original)
#   HEIC_OUT  where the full-size example HEICs go (they are too large for the repo)
#   TOOL      path to a built sdr-hdr binary
set -euo pipefail

HERE="${0:A:h}"
REPO="${HERE:h}"
SRC="${SRC:-$HOME/Downloads}"
HEIC_OUT="${HEIC_OUT:-$HOME/Downloads/sdr-hdr-examples}"
TOOL="${TOOL:-$REPO/dist/Release/sdr-hdr}"
PREVIEW="$HERE"
W=900

RENDER="$(mktemp -d)/render"
swiftc -O "$HERE/render.swift" -o "$RENDER"

mkdir -p "$HEIC_OUT"

# Shared "before" panels, rendered through the same pipeline as every "after".
"$RENDER" sdr "$SRC/IMG_5330.png" "$PREVIEW/original-sdr.jpg" $W
"$RENDER" sim "$SRC/IMG_5330.png" "$PREVIEW/before.jpg" $W
"$RENDER" sim "$SRC/IMG_5330.HEIC" "$PREVIEW/iphone-original-hdr.jpg" $W
"$RENDER" gainmap "$SRC/IMG_5330.HEIC" "$PREVIEW/iphone-original-gainmap.jpg" $W

# name|command (OUT is replaced with the output path)
examples=(
  "rebuild|rebuild-gainmap IMG_5330.png OUT --from IMG_5330.HEIC"
  "synth-default|synthesize-gainmap IMG_5330.png OUT"
  "synth-stops-1|synthesize-gainmap IMG_5330.png OUT --stops 1"
  "synth-stops-3|synthesize-gainmap IMG_5330.png OUT --stops 3"
  "synth-knee-0.25|synthesize-gainmap IMG_5330.png OUT --knee 0.25"
  "synth-knee-0.75|synthesize-gainmap IMG_5330.png OUT --knee 0.75"
  "synth-blur-0|synthesize-gainmap IMG_5330.png OUT --blur 0"
  "synth-blur-16|synthesize-gainmap IMG_5330.png OUT --blur 16"
  "synth-strong|synthesize-gainmap IMG_5330.png OUT --stops 3 --knee 0.3 --blur 8"
)

cd "$SRC"
for entry in "${examples[@]}"; do
  name="${entry%%|*}"
  cmd="${entry#*|}"
  out="$HEIC_OUT/$name.heic"
  echo "== $name: sdr-hdr ${cmd/OUT/$name.heic}"
  eval "\"$TOOL\" ${cmd/OUT/\"$out\"}"
  "$RENDER" sim "$out" "$PREVIEW/$name-after.jpg" $W
  "$RENDER" gainmap "$out" "$PREVIEW/$name-gainmap.jpg" $W
  "$RENDER" pair "$PREVIEW/before.jpg" "$PREVIEW/$name-after.jpg" "$PREVIEW/$name-compare.jpg"
done

echo
du -sh "$HEIC_OUT" "$PREVIEW"
