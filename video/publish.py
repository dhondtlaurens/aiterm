"""Assemble the local README assets. This module never uploads anything."""

import json
import subprocess
from itertools import pairwise
from pathlib import Path

from PIL import Image, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
DOCS = ROOT / "docs"
MAX_BYTES = 10_000_000
AUDIO_KBPS = 124
MOVIE_WIDTH = 1440


def preview(camera, cut, output, width=1152):
    """Expose the loop at double size, then downsample once for the page."""
    size = (width, width * 9 // 16)
    source = (size[0] * 2, size[1] * 2)
    amount = source[0] * source[1] * 4
    count, rate = cut["count"], cut["rate"]
    # AVIF durations are given to Pillow in milliseconds. Round timestamps
    # before subtracting so the seam stays exactly on the cut.
    stamps = [round(i * 1000 / rate) for i in range(count + 1)]
    durations = [b - a for a, b in pairwise(stamps)]
    frames = []
    print(f"Rendering {count} frames for the README", flush=True)
    with subprocess.Popen([camera, str(source[0]), "--loop"], stdout=subprocess.PIPE, cwd=ROOT) as render:
        try:
            for index in range(count):
                pixels = render.stdout.read(amount)
                if len(pixels) != amount:
                    raise RuntimeError(f"Incomplete frame {index} in the README loop")
                image = Image.frombytes("RGB", source, pixels, "raw", "BGRX")
                if index == cut["poster"]:
                    image.save(output / "tour-still.webp", quality=92, method=5)
                replica = image.resize(size, Image.Resampling.LANCZOS)
                frames.append(replica.filter(ImageFilter.UnsharpMask(radius=0.82, percent=8, threshold=3)))
            if render.stdout.read(1):
                raise ValueError("Unexpected frames after the README loop")
        finally:
            render.stdout.close()
        if render.wait():
            raise RuntimeError("The camera failed while rendering the README loop")

    raw = output / "frames.avif"
    print("Encoding the README loop", flush=True)
    frames[0].save(
        raw, save_all=True, append_images=frames[1:], duration=durations, quality=72, speed=6, max_threads=4, subsampling="4:2:0"
    )
    del frames

    # 33, 34, 33 ms makes Chrome occasionally hold a frame for an extra
    # refresh. Give every encoded sample exactly 1/rate without recompressing.
    # FFmpeg may also expose the file's single cover image as a video stream.
    tracks = subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "stream=index,nb_frames", "-of", "json", raw])
    track = next((s["index"] for s in json.loads(tracks)["streams"] if s.get("nb_frames") == str(count)), None)
    if track is None:
        raise ValueError("FFmpeg could not read the AVIF animation")
    path = output / "tour.avif"
    reader = ["ffmpeg", "-nostdin", "-v", "warning", "-r", str(rate), "-i", raw, "-map", f"0:{track}"]
    clock = f"setts=ts=N:duration=1:time_base=1/{rate}"
    subprocess.run([*reader, "-c:v", "copy", "-bsf:v", clock, "-loop", "0", path], check=True)
    with Image.open(path) as saved:
        if not saved.is_animated or saved.size != size or saved.n_frames != count:
            raise ValueError("Could not write the animated AVIF")
        saved.seek(saved.n_frames - 1)
        saved.load()
        if saved.info["timestamp"] + saved.info["duration"] != stamps[-1]:
            raise ValueError("The loop does not match the edit")
    with Image.open(output / "tour-still.webp") as saved:
        saved.load()
        if saved.is_animated or saved.size != source:
            raise ValueError("Could not write the reduced-motion still")


def encode(movie, path, timeline, bitrate):
    # The compact release keeps alternate frames. x264 numbers the last
    # frame in each zone inclusively, unlike the film's edit.
    zones = "/".join(f"{(d['first'] + 1) // 2},{(d['end'] - 1) // 2},b={d['factor']}" for d in timeline["detail"])
    settings = (
        "ref=4:aq-mode=2:aq-strength=0.395:qcomp=0.723:psy-rd=0.27,0:"
        "deblock=-1,-1:bframes=9:rc-lookahead=142:merange=36:subme=11:"
        "qblur=0.28:dct-decimate=0:zones=" + zones
    )
    scratch = path.with_suffix("")
    source = ["ffmpeg", "-nostdin", "-v", "warning", "-y", "-i", movie]
    # Restore a little edge contrast on the type. Leave colour untouched.
    filters = f"fps=30,scale={MOVIE_WIDTH}:-2:flags=spline+accurate_rnd,unsharp=5:5:0.165:3:3:0"
    codec = ["-pix_fmt", "yuv420p", "-c:v", "libx264", "-profile:v", "high", "-preset", "veryslow"]
    passes = ["-b:v", f"{bitrate}k", "-g", "136", "-x264-params", settings, "-passlogfile", scratch]
    video = ["-map", "0:v:0", "-vf", filters, *codec, *passes]
    print(f"Encoding the compact tour at {bitrate} kb/s", flush=True)
    subprocess.run([*source, *video, "-fastfirstpass", "0", "-pass", "1", "-an", "-f", "null", "-"], check=True)
    # Go back to the uncompressed mix to avoid a second generation of AAC.
    audio = movie.parent / "audio" / "master.wav"
    mix = ["-map", "1:a:0", "-map_chapters", "0", "-c:a", "aac", "-b:a", f"{AUDIO_KBPS}k"]
    subprocess.run([*source, "-i", audio, *video, "-pass", "2", *mix, "-movflags", "+faststart", path], check=True)


def prepare(camera, movie, timeline, check):
    staging = movie.parent
    path = staging / "tour.mp4"
    # Leave space for the MP4 container, chapter metadata and the
    # encoders' rate control. Try a wider margin if they overshoot.
    seconds = timeline["frames"] / timeline["fps"]
    budget = MAX_BYTES * 8 / (1000 * seconds)
    for margin in (0.974, 0.93):
        bitrate = round(budget * margin) - AUDIO_KBPS
        encode(movie, path, timeline, bitrate)
        if path.stat().st_size < MAX_BYTES:
            break
    else:
        raise ValueError("Tour exceeds the attachment budget")
    check(path, MOVIE_WIDTH, 30, timeline["frames"] // 2, timeline)
    preview(camera, timeline["cover"], staging)
    for asset in ("tour.mp4", "tour.avif", "tour-still.webp"):
        target = (staging / asset).replace(DOCS / asset)
        print(f"Wrote {target} ({target.stat().st_size:,} bytes)")
