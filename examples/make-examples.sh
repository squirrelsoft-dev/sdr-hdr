#!/bin/zsh
# Regenerates the example HEICs and the README preview images.
#
#   SRC       folder holding IMG_5330.png (SDR export), IMG_5330.HEIC (iPhone original)
#             and, for embed-curve, IMG_5330-pq.png (an 8-bit "Rec.2100 PQ" export).
#             IMG_5330-pq16.png (a true 16-bit PQ export) is generated here if missing.
#   HEIC_OUT  where the full-size example outputs go (they are too large for the repo)
#   TOOL      path to a built sdr-hdr binary
set -euo pipefail

HERE="${0:A:h}"
REPO="${HERE:h}"
SRC="${SRC:-$HOME/Downloads}"
HEIC_OUT="${HEIC_OUT:-$HOME/Downloads/sdr-hdr-examples}"
TOOL="${TOOL:-$REPO/dist/Release/sdr-hdr}"
PREVIEW="$HERE"
W=900

BIN="$(mktemp -d)"
swiftc -O "$HERE/render.swift" -o "$BIN/render"
swiftc -O "$HERE/make-pq-png.swift" -o "$BIN/make-pq-png"
RENDER="$BIN/render"

mkdir -p "$HEIC_OUT"

# A real HDR export to feed embed-curve: the iPhone original decoded to HDR
# and written as 16-bit PNG in ITU-R BT.2100 PQ.
[ -f "$SRC/IMG_5330-pq16.png" ] || "$BIN/make-pq-png" "$SRC/IMG_5330.HEIC" "$SRC/IMG_5330-pq16.png"

# Shared "before" panels, rendered through the same pipeline as every "after".
"$RENDER" sdr "$SRC/IMG_5330.png" "$PREVIEW/original-sdr.jpg" $W
"$RENDER" sim "$SRC/IMG_5330.png" "$PREVIEW/before.jpg" $W
"$RENDER" sim "$SRC/IMG_5330.HEIC" "$PREVIEW/iphone-original-hdr.jpg" $W
"$RENDER" gainmap "$SRC/IMG_5330.HEIC" "$PREVIEW/iphone-original-gainmap.jpg" $W
"$RENDER" sim "$SRC/IMG_5330-pq16.png" "$PREVIEW/pq16-input.jpg" $W
"$RENDER" tonemap "$SRC/IMG_5330-pq16.png" "$PREVIEW/pq16-input-sdr.jpg" $W
"$RENDER" tonemap "$SRC/IMG_5330-pq.png" "$PREVIEW/pq8-input-sdr.jpg" $W

# name|command (OUT is replaced with the output path)
gainmap_examples=(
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
curve_examples=(
  "embed-curve|embed-curve IMG_5330-pq16.png OUT"
  "embed-curve-stops-2|embed-curve IMG_5330-pq16.png OUT --stops 2"
  "embed-curve-from|embed-curve IMG_5330-pq16.png OUT --from IMG_5330.HEIC"
  "embed-curve-8bit|embed-curve IMG_5330-pq.png OUT --stops 2"
)

cd "$SRC"
for entry in "${gainmap_examples[@]}"; do
  name="${entry%%|*}"
  cmd="${entry#*|}"
  out="$HEIC_OUT/$name.heic"
  echo "== $name: sdr-hdr ${cmd/OUT/$name.heic}"
  eval "\"$TOOL\" ${cmd/OUT/\"$out\"}"
  "$RENDER" sim "$out" "$PREVIEW/$name-after.jpg" $W
  "$RENDER" gainmap "$out" "$PREVIEW/$name-gainmap.jpg" $W
  "$RENDER" pair "$PREVIEW/before.jpg" "$PREVIEW/$name-after.jpg" "$PREVIEW/$name-compare.jpg"
done

# embed-curve leaves the HDR pixels alone; what changes is how the system tone
# maps them, so the before/after here is ImageIO's SDR rendition of each file.
for entry in "${curve_examples[@]}"; do
  name="${entry%%|*}"
  cmd="${entry#*|}"
  out="$HEIC_OUT/$name.heic"
  echo "== $name: sdr-hdr ${cmd/OUT/$name.heic}"
  eval "\"$TOOL\" ${cmd/OUT/\"$out\"}"
  "$RENDER" tonemap "$out" "$PREVIEW/$name-sdr.jpg" $W
  before="$PREVIEW/pq16-input-sdr.jpg"
  [[ "$name" == *8bit* ]] && before="$PREVIEW/pq8-input-sdr.jpg"
  "$RENDER" pair "$before" "$PREVIEW/$name-sdr.jpg" "$PREVIEW/$name-compare.jpg"
done
"$RENDER" sim "$HEIC_OUT/embed-curve.heic" "$PREVIEW/embed-curve-after.jpg" $W

echo
du -sh "$HEIC_OUT" "$PREVIEW"
