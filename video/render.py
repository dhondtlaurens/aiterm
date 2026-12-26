#!/usr/bin/env python3
"""Build the native camera and render AiTerm's README film on macOS."""

import argparse
import importlib.util
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

VIDEO = Path(__file__).resolve().parent
ROOT = VIDEO.parent
OUT = ROOT / "build" / "video"

# The renderer and native drawing contexts both supply sRGB. Tag the
# transfer on each frame before encoding so QuickTime preserves the grays.
COLOUR = "setparams=range=tv:color_primaries=bt709:color_trc=iec61966-2-1:colorspace=bt709"


def arguments():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    for flag, help_text in [
        ("1080p", "Full HD at 60 fps (default)"),
        ("4k", "Ultra HD at 60 fps"),
        ("preview", "Fast 960 × 540 draft"),
        ("audio", "Render just the soundtrack, effects and mix"),
        ("github", "Render the HD master and prepare the README media"),
    ]:
        mode.add_argument("--" + flag, dest="mode", action="store_const", const=flag, help=help_text)
    mode.add_argument("--act", type=int, metavar="N", help="Render one chapter at 60 fps (0–8)")
    mode.add_argument("--stills", type=int, nargs="*", metavar="FRAME", help="Export selected frame numbers or a set of key frames as PNGs")
    parser.add_argument("--music", type=Path, help="Replace the score with a local audio file and retain the effects")
    args = parser.parse_args()
    args.mode = "stills" if args.stills is not None else "act" if args.act is not None else args.mode or "1080p"
    if args.music is not None and not args.music.is_file():
        parser.error("Choose an existing file for --music")
    if args.mode != "stills":
        for tool in ("ffmpeg", "ffprobe"):
            if not shutil.which(tool):
                parser.error(f"{tool} is required")
        if not importlib.util.find_spec("numpy"):
            parser.error(f"Install NumPy in {sys.executable} or set PYTHON")
    if args.mode == "github":
        if not importlib.util.find_spec("PIL"):
            parser.error("The README preview needs Pillow")
        from PIL import features

        if not (features.check("avif") and features.check("webp")):
            parser.error("Install Pillow with AVIF and WebP support for the README preview")
    return args


def build(staging):
    # Keep the application package and its normal build directory untouched.
    package = OUT / "package"
    package.mkdir(parents=True, exist_ok=True)
    for name, path in (("Package.swift", VIDEO / "Package.swift"), ("Sources", VIDEO / "Sources"), ("App", ROOT / "app" / "Sources")):
        target = package / name
        if target.is_symlink() and target.resolve() == path:
            continue
        if target.is_symlink():
            target.unlink()
        target.symlink_to(path)
    subprocess.run([ROOT / "scripts" / "swift.sh", "build", "--package-path", package, "--product", "Tour"], cwd=ROOT, check=True)
    camera = package / ".build" / "debug" / "Tour"
    cut = subprocess.check_output([camera, "--timeline"], cwd=ROOT)
    timeline = json.loads(cut)
    validate(timeline)
    (staging / "timeline.json").write_bytes(cut)
    return camera, timeline


def chapters(timeline, path):
    lines = [";FFMETADATA1", "title=AiTerm"]
    for first, last, name in intervals(timeline):
        lines.extend(("[CHAPTER]", f"TIMEBASE=1/{timeline['fps']}", f"START={first}", f"END={last}", f"title={name}"))
    path.write_text("\n".join(lines) + "\n")


def intervals(timeline):
    acts = timeline["acts"]
    boundaries = [act["first"] for act in acts] + [timeline["frames"]]
    return [(boundaries[i], boundaries[i + 1], a["title"]) for i, a in enumerate(acts)]


def validate(timeline):
    """Catch timing mistakes before spending a render on a bad edit."""
    frames = timeline["frames"]
    if timeline["fps"] != 60 or frames % 2:
        raise ValueError("The compact edit needs pairs of 60 fps frames")
    if not timeline["acts"] or timeline["acts"][0]["first"] != 0:
        raise ValueError("The first chapter must start at frame zero")
    for (first, end, title), act in zip(intervals(timeline), timeline["acts"], strict=True):
        if first >= end or any(f not in range(first, end) for f in act["stills"]):
            raise ValueError(f"Check the chapter and stills for {title}")
    if any(cue["frame"] not in range(frames) for cue in timeline["cues"]):
        raise ValueError("A sound cue falls outside the film")
    previous = 0
    for shot in timeline["detail"]:
        if not previous <= shot["first"] < shot["end"] <= frames:
            raise ValueError("Check the positions of the compact encoder's detail shots")
        previous = shot["end"]
    cover = timeline["cover"]
    if cover["poster"] not in range(cover["count"]) or cover["rate"] <= 0:
        raise ValueError("Check the README loop and poster frame")


def check(path, width, rate, count, timeline=None):
    probe = subprocess.check_output(["ffprobe", "-v", "error", "-show_streams", "-show_chapters", "-of", "json", path])
    media = json.loads(probe)
    streams = {s["codec_type"]: s for s in media["streams"]}
    video = streams["video"]
    audio = streams["audio"]
    if (
        video["codec_name"] != "h264"
        or video["pix_fmt"] != "yuv420p"
        or video["color_range"] != "tv"
        or video["color_space"] != "bt709"
        or video["color_transfer"] != "iec61966-2-1"
        or video["color_primaries"] != "bt709"
        or video["width"] != width
        or video["height"] != width * 9 // 16
        or video["avg_frame_rate"] != f"{rate}/1"
        or int(video["nb_frames"]) != count
        or abs(float(video["duration"]) - count / rate) > 0.001
        or audio["codec_name"] != "aac"
        or audio["sample_rate"] != "48000"
        or audio["channels"] != 2
        or abs(float(audio["duration"]) - count / rate) > 0.025
    ):
        raise ValueError(f"Unexpected media format in {path}")
    expected = intervals(timeline) if timeline else []
    if len(media["chapters"]) != len(expected):
        raise ValueError(f"Unexpected chapter count in {path}")
    for chapter, (first, end, title) in zip(media["chapters"], expected, strict=True):
        if (
            chapter["tags"]["title"] != title
            or abs(float(chapter["start_time"]) - first / timeline["fps"]) > 0.001
            or abs(float(chapter["end_time"]) - end / timeline["fps"]) > 0.001
        ):
            raise ValueError(f"Check the chapter for {title} in {path}")


def movie(camera, timeline, args, staging):
    fps = timeline["fps"]
    first, end, title = 0, timeline["frames"], "AiTerm"
    width, preset, crf, suffix = {
        "4k": (3840, "medium", 14, "-4k"),
        "preview": (960, "veryfast", 18, "-preview"),
        "act": (1440, "fast", 15, ""),
    }.get(args.mode, (1920, "slow", 14, ""))
    name = f"aiterm-showcase{suffix}.mp4"
    if args.act is not None:
        first, end, title = intervals(timeline)[args.act]
        name = f"act-{args.act}.mp4"
    print(f"Rendering {title} at {width} × {width * 9 // 16}, {end - first} frames", flush=True)
    path = staging / name
    meta = staging / "chapters.txt"
    chapters(timeline, meta)
    size = f"{width}x{width * 9 // 16}"
    audio = f"atrim=start_sample={first * 48000 // fps}:end_sample={end * 48000 // fps},asetpts=PTS-STARTPTS"
    video = "scale=in_range=full:out_range=tv:out_color_matrix=bt709:flags=accurate_rnd+full_chroma_int,format=yuv420p," + COLOUR
    pipe = ["-f", "rawvideo", "-pix_fmt", "bgra", "-s:v", size, "-r", str(fps), "-i", "pipe:0"]
    inputs = [*pipe, "-i", staging / "audio" / "master.wav", "-i", meta]
    tracks = ["-map", "0:v:0", "-map", "1:a:0", "-map_chapters", "2" if args.act is None else "-1"]
    filters = ["-metadata", f"title={title}", "-vf", video, "-af", audio]
    codec = ["-c:v", "libx264", "-preset", preset, "-crf", str(crf), "-g", str(3 * fps), "-refs", "4", "-c:a", "aac", "-b:a", "224k"]
    cmd = ["ffmpeg", "-v", "warning", "-stats", "-nostdin", *inputs, *tracks, *filters, *codec, "-movflags", "+faststart", path]
    command = [camera, str(width), "--stream", str(first), str(end)]
    if args.mode in ("preview", "act"):
        command.append("1" if args.mode == "preview" else "3")
    with subprocess.Popen(command, stdout=subprocess.PIPE, cwd=ROOT) as render:
        try:
            subprocess.run(cmd, stdin=render.stdout, check=True)
        finally:
            render.stdout.close()
        if render.wait():
            raise RuntimeError(f"The camera failed while rendering {title}")
    check(path, width, fps, end - first, timeline if args.act is None else None)
    return path


def finish(path, directory=OUT):
    directory.mkdir(parents=True, exist_ok=True)
    dest = directory / path.name
    path.replace(dest)
    print(f"Wrote {dest}")


def render(args, staging):
    camera, timeline = build(staging)
    edit = staging / "timeline.json"
    if args.mode == "stills":
        if any(f not in range(timeline["frames"]) for f in args.stills):
            raise ValueError(f"Invalid frame number. Use 0 through {timeline['frames'] - 1}")
        subprocess.run([camera, "1920", "--stills", *map(str, args.stills)], cwd=ROOT, check=True)
        edit.replace(OUT / edit.name)
        print(f"Wrote stills to {OUT / 'stills'}")
        return
    if args.act is not None and args.act not in range(len(timeline["acts"])):
        raise ValueError(f"Expected a chapter number between 0 and {len(timeline['acts']) - 1}")
    music = ["--music", args.music.resolve()] if args.music is not None else []
    audio = staging / "audio"
    subprocess.run([sys.executable, VIDEO / "audio" / "generate.py", "--timeline", edit, "--out", audio, *music], cwd=ROOT, check=True)
    if args.mode != "audio":
        output = movie(camera, timeline, args, staging)
        if args.mode == "github":
            from publish import prepare

            prepare(camera, output, timeline, check)
        finish(output)
    for name in ("music.wav", "effects.wav", "master.wav"):
        finish(audio / name, OUT / "audio")
    edit.replace(OUT / edit.name)


def main():
    args = arguments()
    OUT.mkdir(parents=True, exist_ok=True)
    # Keep each run's cut, stems and picture together until verified. A
    # failed render leaves the previous masters available for playback.
    with tempfile.TemporaryDirectory(dir=OUT) as work:
        render(args, Path(work))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        sys.exit(f"render-video: {error}")
