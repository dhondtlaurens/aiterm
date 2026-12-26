#!/usr/bin/env python3
"""Render stereo stems from the Swift cut list and master the exact sample count."""

import argparse
import json
import re
import subprocess
from pathlib import Path

import numpy as np
from effects import effects
from score import score
from sound import RATE, ease

DEFAULT = Path(__file__).resolve().parents[2] / "build" / "video"


def ffmpeg(*args, samples=None):
    if samples is not None:
        args = ("-f", "f32le", "-ar", str(RATE), "-ac", "2", "-i", "pipe:0", *args)
    result = subprocess.run(
        ["ffmpeg", "-nostdin", "-y", "-hide_banner", "-nostats", *args],
        input=None if samples is None else samples.astype("<f4", copy=False).tobytes(),
        capture_output=True,
        check=False,
    )
    if result.returncode:
        raise RuntimeError(result.stderr.decode(errors="replace"))
    return result


def loudness(samples):
    result = ffmpeg("-af", "ebur128=peak=true:framelog=verbose", "-f", "null", "-", samples=samples)
    output = result.stderr.decode()
    match = re.search(r"I:\s+(-?\d+\.\d+) LUFS", output)
    if not match or float(match[1]) < -65:
        raise ValueError("No measurable music")
    return float(match[1])


def track(path, seconds):
    if not path.is_file():
        raise FileNotFoundError(path)
    command = ffmpeg(
        "-protocol_whitelist",
        "file,pipe",
        "-i",
        path,
        "-map",
        "0:a:0",
        "-af",
        f"aresample={RATE},apad=whole_dur={seconds},atrim=0:{seconds}",
        "-f",
        "f32le",
        "-ar",
        str(RATE),
        "-ac",
        "2",
        "pipe:1",
    )
    music = np.frombuffer(command.stdout, dtype="<f4").reshape((-1, 2))
    return music * 10 ** ((-22.2 - loudness(music)) / 20)


def render(timeline, out, music=None):
    seconds = timeline["frames"] / timeline["fps"]
    out.mkdir(exist_ok=True, parents=True)
    bed = track(music, seconds) if music else score(seconds)
    sound = effects(seconds, timeline)
    length = round(seconds * RATE)
    for name, audio in (("music", bed), ("effects", sound)):
        if audio.shape != (length, 2) or not np.isfinite(audio).all():
            raise ValueError(f"Bad {name} stem")
        ffmpeg("-c:a", "pcm_s24le", out / f"{name}.wav", samples=audio)

    mix = bed + sound
    # Leave the last chord room to decay and come to rest before playback stops.
    mix[-RATE:, :] *= ease(np.linspace(1.0, 0.0, RATE))[:, None]
    mix[:480, :] *= ease(np.linspace(0.0, 1.0, 480))[:, None]
    gain = -15.0 - loudness(mix)
    master = out / "master.wav"
    # Preserve the contrasts in the performance. Only constrain the very
    # highest transients, at 4x sample rate, with some headroom for AAC.
    filters = (
        f"volume={gain:.2f}dB,aresample={RATE * 4},"
        "alimiter=limit=0.795:attack=4:release=83:level=false:latency=true,"
        f"aresample={RATE},apad=whole_len={length},atrim=end_sample={length}"
    )
    ffmpeg("-af", filters, "-c:a", "pcm_s24le", master, samples=mix)
    print(f"Mixed {len(timeline['cues'])} cues ({seconds:g} s, {RATE} Hz stereo)")
    return master


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--timeline", type=Path, default=DEFAULT / "timeline.json")
    parser.add_argument("--out", type=Path, default=DEFAULT / "audio")
    parser.add_argument("--music", type=Path)
    args = parser.parse_args()
    render(json.loads(args.timeline.read_text()), args.out, args.music)
