#!/bin/zsh
# scripts/render-video.sh — Syncs AiTerm UI tokens from Swift, synthesizes & masters the
# 112 BPM soundtrack + UI SFX, verifies timeline/hygiene, and renders the Remotion showcase
# video into build/video/.
#
# Usage:
#   scripts/render-video.sh [--1080p | --4k | --preview | --stills | --act <0-7>] [--music <file>]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VIDEO="$ROOT/video"
OUT="$ROOT/build/video"

mode="1080p"
act_id=""
music_file=""

die() { print -u2 "render-video: $*"; exit 1; }

while (( $# > 0 )); do
    case "$1" in
        --1080p) mode="1080p"; shift ;;
        --4k) mode="4k"; shift ;;
        --preview) mode="preview"; shift ;;
        --stills) mode="stills"; shift ;;
        --act)
            (( $# >= 2 )) || die "--act requires an act index (0-7)"
            mode="act"
            act_id="$2"
            shift 2
            ;;
        --music)
            (( $# >= 2 )) || die "--music requires a path to an audio file"
            music_file="$2"
            shift 2
            ;;
        -h|--help)
            sed -n '2,8p' "$0"
            exit 0
            ;;
        *) die "unknown option: $1" ;;
    esac
done

PYTHON="${PYTHON:-python3}"
command -v ffmpeg >/dev/null 2>&1 || die "ffmpeg is required on PATH"
"$PYTHON" -c 'import numpy' >/dev/null 2>&1 || die "numpy is required in $PYTHON (install with \`$PYTHON -m pip install numpy\` or override PYTHON=...)"

[[ -d "$VIDEO/node_modules" ]] || (cd "$VIDEO" && npm install)
mkdir -p "$OUT"

print "render-video: syncing Swift tokens & logos..."
(cd "$VIDEO" && npm run sync-tokens && npm run export-timeline && npm run verify && npm run typecheck)

print "render-video: generating & mastering audio..."
audio_args=()
[[ -n "$music_file" ]] && audio_args+=(--music "$music_file")
"$PYTHON" "$VIDEO/audio/generate.py" "${audio_args[@]}"

case "$mode" in
    1080p)
        out_mp4="$OUT/aiterm-showcase.mp4"
        print "render-video: rendering 1080p @ 60 fps -> $out_mp4"
        (cd "$VIDEO" && npx remotion render src/index.ts AiTermShowcase "$out_mp4")
        print "render-video: done -> $out_mp4"
        ;;
    4k)
        out_mp4="$OUT/aiterm-showcase-4k.mp4"
        print "render-video: rendering 4K @ 60 fps -> $out_mp4"
        (cd "$VIDEO" && npx remotion render src/index.ts AiTermShowcase "$out_mp4" --scale=2)
        print "render-video: done -> $out_mp4"
        ;;
    preview)
        out_mp4="$OUT/aiterm-showcase-preview.mp4"
        print "render-video: rendering fast half-res preview -> $out_mp4"
        (cd "$VIDEO" && npx remotion render src/index.ts AiTermShowcase "$out_mp4" --scale=0.5 --crf=26)
        print "render-video: done -> $out_mp4"
        ;;
    act)
        range="$(node -e '
            const t = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
            const a = t.acts[Number(process.argv[2])];
            if (!a) { console.error("invalid act id"); process.exit(1); }
            console.log(`${a.startFrame}-${a.startFrame + a.durationFrames - 1}`);
        ' "$OUT/timeline.json" "$act_id")"
        out_mp4="$OUT/act-${act_id}.mp4"
        print "render-video: rendering Act $act_id (frames $range) -> $out_mp4"
        (cd "$VIDEO" && npx remotion render src/index.ts AiTermShowcase "$out_mp4" --frames="$range")
        print "render-video: done -> $out_mp4"
        ;;
    stills)
        stills_dir="$OUT/stills"
        bundle_dir="$OUT/bundle"
        rm -rf "$stills_dir" "$bundle_dir"
        mkdir -p "$stills_dir"
        print "render-video: bundling once for key stills..."
        (cd "$VIDEO" && npx remotion bundle src/index.ts --out-dir "$bundle_dir" --log=error < /dev/null)
        print "render-video: rendering key stills across all 8 acts -> $stills_dir"
        node -e '
            const t = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
            for (const a of t.acts) {
                a.stillOffsetsSec.forEach((off, idx) => {
                    const frame = Math.round((a.startSec + off) * t.fps);
                    console.log(`act${a.id}-${idx + 1}-${a.slug}.png\t${frame}`);
                });
            }
        ' "$OUT/timeline.json" | while IFS=$'\t' read -r name frame; do
            print "  frame $frame -> $name"
            (cd "$VIDEO" && npx remotion still "$bundle_dir" AiTermShowcase "$stills_dir/$name" --frame="$frame" --log=error)
        done
        rm -rf "$bundle_dir"
        print "render-video: done -> $stills_dir"
        ;;
esac
