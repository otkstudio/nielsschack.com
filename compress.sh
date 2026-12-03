#!/usr/bin/env bash
# compress.sh — encode one project's media and print its HTML.
#
#   ./compress.sh <project> [--force]
#
# Reads   src/<project>/*      stills (png jpg tif heic webp) and films (mov mp4), in name order
# Writes  content/<project>/    and prints a <details> block to paste into index.html
#
# An authoring tool, not a build step: the output is committed, the HTML is written by hand.
# Run one at a time. After changing which asset is first on the page, run ./first_paint.py.
#
# Why these choices
#   Height   Every asset is HEIGHT CSS px tall, so the files are exact multiples of it and a
#            screen gets its own pixels 1:1: 1x, 1.5x (3x phones, where the asset is narrowed to
#            the screen), 2x, 3x. A rung taller than the source is skipped: never upscaled.
#   Stills   AVIF, 4:4:4 so coloured edges stay sharp. Colours are converted to sRGB before the
#            profile is stripped (stripping a P3 profile without converting dulls the image),
#            and the downscale is done in linear light, where Lanczos is correct.
#   Films    One size (2x), three codecs, best first: AV1, H.265, H.264. All 4:2:0, because that
#            is what phone and laptop hardware decodes; 10-bit for AV1 and H.265 (no banding,
#            still hardware), 8-bit for H.264 (the fallback that plays everywhere).
#            faststart puts the index first, so playback starts before the download ends.
set -euo pipefail
cd "$(dirname "$0")"

# ── Settings ────────────────────────────────────────────────────────────────────
HEIGHT=480                 # CSS px. The height of every asset on the page.
SCALES=(1 1.5 2)           # still rungs, as multiples of HEIGHT
IMG_QUALITY=70             # AVIF, 0–100. 70 is visually clean; raise for flat graphic work.
IMG_SPEED=4                # 0 slowest – 9 fastest. Measured: 4 is 3x faster than 1 and no larger.
VID_SCALE=2                # film height as a multiple of HEIGHT
CRF_AV1=30                 # lower = better and larger
CRF_H265=24
CRF_H264=20
AUDIO_BITRATE=128k         # used only if the source has sound
SRGB="/System/Library/ColorSync/Profiles/sRGB Profile.icc"

# ── Arguments ───────────────────────────────────────────────────────────────────
[[ $# -ge 1 ]] || { echo "usage: ./compress.sh <project> [--force]" >&2; exit 1; }
PROJECT="$1"; FORCE="${2:-}"
SRC="src/$PROJECT"; OUT="content/$PROJECT"
[[ -d "$SRC" ]] || { echo "no such folder: $SRC" >&2; exit 1; }
command -v magick >/dev/null && command -v ffmpeg >/dev/null || { echo "needs: brew install imagemagick ffmpeg" >&2; exit 1; }
mkdir -p "$OUT"

log()   { echo "  $*" >&2; }
fresh() { [[ "$FORCE" == "--force" || ! -f "$1" ]]; }
size()  { awk -v b="$(stat -f%z "$1")" 'BEGIN { printf "%.1f KB", b / 1000 }'; }
even()  { echo $(( ($1 + 1) / 2 * 2 )); }
# round(a * b / c) for integers a, c and decimal b
scale() { awk -v a="$1" -v b="$2" -v c="$3" 'BEGIN { printf "%d", a * b / c + 0.5 }'; }

# ── Stills ──────────────────────────────────────────────────────────────────────
# still <input> <w> <h> <output> [quality]
still() {
  fresh "$4" || return 0
  magick "$1[0]" -auto-orient -profile "$SRGB" \
    -colorspace RGB -filter Lanczos -resize "$2x$3!" -colorspace sRGB \
    -strip -depth 8 -quality "${5:-$IMG_QUALITY}" \
    -define heic:speed="$IMG_SPEED" -define heic:chroma=444 "$4"
  log "$4  ${2}x${3}  $(size "$4")"
}

image() {
  local in="$1" name="$2" sw sh base w h srcset="" first=""
  read -r sw sh < <(magick identify -auto-orient -format '%w %h\n' "$in[0]")
  base=$(( sh < HEIGHT ? sh : HEIGHT ))
  local bw; bw=$(scale "$sw" "$base" "$sh")
  for s in "${SCALES[@]}"; do
    h=$(scale "$base" "$s" 1); (( h <= sh )) || continue
    w=$(scale "$sw" "$h" "$sh")
    still "$in" "$w" "$h" "$OUT/$name-$h.avif"
    [[ -n "$first" ]] || first="$OUT/$name-$h.avif"
    srcset+="${srcset:+, }$OUT/$name-$h.avif ${w}w"
  done
  # sizes tells the browser the layout width before any CSS is applied: the asset's own
  # width, or the screen minus the page margins when the screen is narrower.
  echo "  <img src=\"$first\" srcset=\"$srcset\" sizes=\"(max-width:$(( bw + 16 ))px) calc(100vw - 16px), ${bw}px\" width=\"$bw\" height=\"$base\" alt=\"\" loading=\"lazy\" decoding=\"async\">"
}

# ── Films ───────────────────────────────────────────────────────────────────────
# film <input> <w> <h> <output> <encoder args…>
film() {
  local in="$1" w="$2" h="$3" out="$4"; shift 4
  fresh "$out" || return 0
  SVT_LOG=1 ffmpeg -loglevel error -y -i "$in" -map 0:v:0 -map '0:a:0?' \
    -vf "scale=$w:$h:flags=lanczos:out_color_matrix=bt709" \
    -color_primaries bt709 -color_trc bt709 -colorspace bt709 \
    "$@" -c:a aac -b:a "$AUDIO_BITRATE" -movflags +faststart "$out"
  log "$out  ${w}x${h}  $(size "$out")"
}

video() {
  local in="$1" name="$2" sw sh base bw w h
  IFS=, read -r sw sh < <(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0 "$in")
  base=$(( sh < HEIGHT ? sh : HEIGHT ))
  bw=$(scale "$sw" "$base" "$sh")
  h=$(scale "$base" "$VID_SCALE" 1); (( h <= sh )) || h=$sh
  h=$(even "$h"); w=$(even "$(scale "$sw" "$h" "$sh")")

  film "$in" "$w" "$h" "$OUT/$name-av1.mp4"  -c:v libsvtav1 -crf "$CRF_AV1"  -preset 4    -pix_fmt yuv420p10le
  film "$in" "$w" "$h" "$OUT/$name-h265.mp4" -c:v libx265   -crf "$CRF_H265" -preset slow -pix_fmt yuv420p10le -tag:v hvc1 -x265-params log-level=error
  film "$in" "$w" "$h" "$OUT/$name-h264.mp4" -c:v libx264   -crf "$CRF_H264" -preset slow -pix_fmt yuv420p -profile:v high

  # Poster: the first frame, through the same still encoder as everything else.
  if fresh "$OUT/$name-poster.avif"; then
    local tmp; tmp="$(mktemp -d)"
    ffmpeg -loglevel error -y -i "$in" -frames:v 1 -update 1 "$tmp/frame.png"
    still "$tmp/frame.png" "$w" "$h" "$OUT/$name-poster.avif"
    rm -r "$tmp"
  fi

  # Films are silent, looping, with no controls. preload="none" means a film fetches nothing
  # until the script at the end of index.html plays it, which it does when its project is
  # opened; it lets go of the film again when the project is closed.
  # playsinline keeps an iPhone from taking the film full screen.
  # The type strings let the browser pick a codec without asking the server.
  cat <<HTML
  <video muted loop playsinline preload="none" poster="$OUT/$name-poster.avif" width="$bw" height="$base" loading="lazy">
    <source src="$OUT/$name-av1.mp4" type="video/mp4; codecs=av01.0.08M.10">
    <source src="$OUT/$name-h265.mp4" type="video/mp4; codecs=hvc1.2.4.L120.B0">
    <source src="$OUT/$name-h264.mp4" type="video/mp4; codecs=avc1.640028">
  </video>
HTML
}

# ── Main ────────────────────────────────────────────────────────────────────────
echo "<details name=\"p\">"
echo "<summary>YEAR $PROJECT</summary>"
echo "<div>"
for f in "$SRC"/*; do
  name="$(basename "${f%.*}")"
  ext="$(echo "${f##*.}" | tr '[:upper:]' '[:lower:]')"
  case "$ext" in
    png|jpg|jpeg|tif|tiff|heic|webp|avif) image "$f" "$name" ;;
    mov|mp4|m4v)                          video "$f" "$name" ;;
    *) log "skipped $f" ;;
  esac
done
echo "</div>"
echo "</details>"
