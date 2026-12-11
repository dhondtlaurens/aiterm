#!/usr/bin/env python3
"""
Deterministic 112 BPM dark minimal electronic score + frame-accurate tactile UI SFX
synthesizer for the AiTerm showcase video.

Reads build/video/timeline.json (exported from video/src/timeline.ts), renders stereo
music and SFX stems, optionally swaps the music bed via --music <path>, and masters
the final 48 kHz stereo track to -14 LUFS via FFmpeg.
"""
from __future__ import annotations

import argparse
import json
import math
import shutil
import subprocess
import tempfile
import wave
from pathlib import Path

try:
    import numpy as NP  # type: ignore
except ImportError as exc:
    raise SystemExit(
        "audio/generate.py: numpy is required to synthesize the showcase score and UI SFX "
        "(install with `python3 -m pip install numpy`, or set PYTHON to an interpreter with numpy)."
    ) from exc

SR = 48_000


def midi_to_hz(midi: float) -> float:
    return 440.0 * (2.0 ** ((midi - 69.0) / 12.0))


def write_wav_stereo(path: Path, left, right) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    l_arr = NP.clip(left, -0.98, 0.98)
    r_arr = NP.clip(right, -0.98, 0.98)
    interleaved = NP.empty(l_arr.size * 2, dtype=NP.int16)
    interleaved[0::2] = (l_arr * 32767.0).astype(NP.int16)
    interleaved[1::2] = (r_arr * 32767.0).astype(NP.int16)
    raw = interleaved.tobytes()
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(2)
        wf.setsampwidth(2)
        wf.setframerate(SR)
        wf.writeframes(raw)


def _zeros(n: int):
    return NP.zeros(n, dtype=NP.float64)


def _add_segment(dst, start: int, seg, gain: float = 1.0) -> None:
    n = len(dst)
    if start >= n:
        return
    m = min(len(seg), n - start)
    if m <= 0:
        return
    dst[start : start + m] += seg[:m] * gain


def _soft_lp(sig, cutoff_hz: float):
    """Exponential low-pass convolution filter for warm analog tone shaping."""
    k_len = min(len(sig), max(5, int(SR / max(80.0, cutoff_hz) * 1.4)))
    if k_len <= 1:
        return sig
    t = NP.arange(k_len, dtype=NP.float64)
    tau = max(1.0, SR / (2.0 * math.pi * max(60.0, cutoff_hz)))
    kernel = NP.exp(-t / tau)
    kernel /= kernel.sum()
    return NP.convolve(sig, kernel, mode="same")


def synthesize_music(total_sec: float, bpm: float, acts: list[dict], drop_sec: float, reveal_sec: float) -> tuple:
    """Synthesizes an evolving 112 BPM dark minimal electronic score in D minor / Dorian,
    with musical section shifts locked to the exact beat-aligned act boundaries from timeline.json."""
    n = int(round(total_sec * SR))
    left = _zeros(n)
    right = _zeros(n)

    beat_sec = 60.0 / bpm
    bar_sec = beat_sec * 4.0

    act_start = {int(a["id"]): float(a["startSec"]) for a in acts}
    t_act1 = act_start[1]
    t_act2 = act_start[2]
    t_act3 = act_start[3]
    t_act4 = act_start[4]
    t_act5 = act_start[5]
    t_act6 = act_start[6]
    t_act7 = act_start[7]

    # D minor / Dorian progression (Apple/Linear warm-dark harmonic palette):
    # Bar 0: Dm9  (D2 bass, A3, C4, E4, F4)
    # Bar 1: Bbmaj7 (Bb1 bass, A3, D4, F4, A4)
    # Bar 2: C6/9 (C2 bass, G3, A3, D4, E4)
    # Bar 3: Am7  (A1 bass, G3, C4, E4, G4)
    chords = [
        (38, [57, 60, 64, 65]),  # Dm9
        (34, [57, 62, 65, 69]),  # Bbmaj7
        (36, [55, 57, 62, 64]),  # C6/9
        (33, [55, 60, 64, 67]),  # Am7
    ]
    arp_notes = [
        [62, 65, 69, 72, 76, 72, 69, 65],  # Dm9
        [62, 65, 69, 74, 77, 74, 69, 65],  # Bbmaj7
        [64, 67, 69, 74, 76, 74, 69, 67],  # C6/9
        [60, 64, 67, 72, 76, 72, 67, 64],  # Am7
    ]

    def section_profile(t_sec: float) -> tuple[float, float, float, float]:
        """Returns (pad_gain, bass_gain, perc_gain, arp_gain) per beat-aligned narrative act."""
        if t_sec < drop_sec:
            # Act 0 chaos: tense dark drone only
            return (0.14, 0.08, 0.0, 0.0)
        if t_sec < reveal_sec:
            # Breath right on the drop
            return (0.04, 0.0, 0.0, 0.0)
        if t_sec < t_act1:
            # Act 0 calm reveal: warm blooming pad + gentle sub
            return (0.34, 0.28, 0.12, 0.08)
        if t_sec < t_act2:
            # Act 1 workspace: crisp minimal groove enters
            return (0.34, 0.34, 0.32, 0.16)
        if t_sec < t_act3:
            # Act 2 tasks & multi-agent: confident rhythmic pulse
            return (0.36, 0.38, 0.42, 0.24)
        if t_sec < t_act5:
            # Acts 3-4 attention & reviews: sleek driving groove
            return (0.36, 0.36, 0.40, 0.22)
        if t_sec < t_act6:
            # Act 5 Signals & Operator centrepiece: elevated energy + shimmering arpeggio
            return (0.44, 0.42, 0.48, 0.36)
        if t_sec < t_act7:
            # Act 6 real workdays & Backpack Mode: intimate stripped-back warmth
            return (0.38, 0.28, 0.18, 0.14)
        # Act 7 outro: resolving warm pad tail
        fade_start = t_act7 + 3.8
        fade = max(0.0, 1.0 - max(0.0, t_sec - fade_start) / max(1.0, total_sec - fade_start))
        return (0.40 * fade, 0.22 * fade, 0.0, 0.10 * fade)

    rng = NP.random.default_rng(42)
    num_bars = int(math.ceil(total_sec / bar_sec))
    # Sub-bass lives on its own bus so it can be side-chain ducked under every kick (kick/sub separation).
    bass_bus = _zeros(n)
    kick_times: list[float] = []

    for bar in range(num_bars):
        t0 = bar * bar_sec
        if t0 >= total_sec:
            break
        pad_g, bass_g, perc_g, arp_g = section_profile(t0 + 0.2)
        bass_midi, notes = chords[bar % len(chords)]

        # 1. Lush stereo warm pad (detuned triangle/sine blend with slow breathing envelope)
        pad_dur = min(bar_sec * 1.18, total_sec - t0)
        pad_n = int(pad_dur * SR)
        if pad_n > 100 and pad_g > 0.001:
            t = NP.arange(pad_n, dtype=NP.float64) / SR
            env = NP.minimum(1.0, t / 0.35) * NP.minimum(1.0, (pad_dur - t) / 0.55)
            env = NP.clip(env, 0.0, 1.0) ** 1.3
            p_l = NP.zeros(pad_n, dtype=NP.float64)
            p_r = NP.zeros(pad_n, dtype=NP.float64)
            for idx, m in enumerate(notes):
                f = midi_to_hz(m)
                detune = 1.0 + (0.0022 if idx % 2 == 0 else -0.0022)
                w1 = NP.sin(2.0 * math.pi * f * t) + 0.22 * NP.sin(4.0 * math.pi * f * t)
                w2 = NP.sin(2.0 * math.pi * f * detune * t + 0.7) + 0.18 * NP.sin(4.0 * math.pi * f * detune * t)
                pan = 0.32 + 0.36 * (idx / max(1, len(notes) - 1))
                p_l += w1 * (1.0 - pan) + w2 * 0.35
                p_r += w2 * pan + w1 * 0.35
            p_l *= env * (pad_g / len(notes)) * 0.65
            p_r *= env * (pad_g / len(notes)) * 0.65
            s0 = int(t0 * SR)
            _add_segment(left, s0, p_l)
            _add_segment(right, s0, p_r)

        # 2. Deep warm sub-bass on beats 0 and 2.5 (syncopated minimal house/tech pulse)
        if bass_g > 0.001:
            bf = midi_to_hz(bass_midi)
            for b_off, b_len in [(0.0, 2.2), (2.5, 1.35)]:
                bt0 = t0 + b_off * beat_sec
                if bt0 >= total_sec:
                    continue
                dur = min(b_len * beat_sec, total_sec - bt0)
                bn = int(dur * SR)
                if bn <= 64:
                    continue
                t = NP.arange(bn, dtype=NP.float64) / SR
                env = NP.minimum(1.0, t / 0.018) * NP.exp(-t * 1.45) * NP.minimum(1.0, (dur - t) / 0.04)
                sub = (0.82 * NP.sin(2.0 * math.pi * bf * t) + 0.24 * NP.sin(4.0 * math.pi * bf * t)) * env * bass_g * 0.46
                s0 = int(bt0 * SR)
                _add_segment(bass_bus, s0, sub)

        # 3. Minimal glassy plucked arpeggio (8th notes)
        if arp_g > 0.001:
            seq = arp_notes[bar % len(arp_notes)]
            for step in range(8):
                at0 = t0 + step * (beat_sec * 0.5)
                if at0 >= total_sec:
                    continue
                if bar % 2 == 1 and step in (3, 7):
                    continue
                dur = min(0.32, total_sec - at0)
                an = int(dur * SR)
                if an <= 32:
                    continue
                t = NP.arange(an, dtype=NP.float64) / SR
                f = midi_to_hz(seq[step % len(seq)])
                env = NP.minimum(1.0, t / 0.006) * NP.exp(-t * 9.5)
                tone = (NP.sin(2.0 * math.pi * f * t) + 0.25 * NP.sin(4.0 * math.pi * f * t)) * env * arp_g * 0.18
                pan = 0.35 if step % 2 == 0 else 0.65
                s0 = int(at0 * SR)
                _add_segment(left, s0, tone * (1.0 - pan + 0.25))
                _add_segment(right, s0, tone * (pan + 0.25))

        # 4. Crisp minimal percussion (soft rounded kick, micro-hats, muted rim)
        if perc_g > 0.001:
            for beat in range(4):
                kt0 = t0 + beat * beat_sec
                if kt0 >= total_sec:
                    continue
                # Soft rounded kick on beats 0 & 2 (and gentle ghost on 3.5 in Act 5)
                if beat in (0, 2):
                    kn = min(int(0.18 * SR), n - int(kt0 * SR))
                    if kn > 32:
                        t = NP.arange(kn, dtype=NP.float64) / SR
                        # Deeper pitch sweep (≈118 Hz → 41 Hz) with a short click transient for definition
                        freq = 41.0 + 77.0 * NP.exp(-t * 30.0)
                        phase = 2.0 * math.pi * NP.cumsum(freq) / SR
                        env = NP.minimum(1.0, t / 0.002) * NP.exp(-t * 15.0)
                        click = NP.sin(2.0 * math.pi * 1900.0 * t) * NP.exp(-t * 320.0) * 0.18
                        kick = (NP.sin(phase) + click) * env * perc_g * 0.46
                        kick_times.append(kt0)
                        s0 = int(kt0 * SR)
                        _add_segment(left, s0, kick)
                        _add_segment(right, s0, kick)

                # Soft muted wooden rimshot on beats 1 & 3
                if beat in (1, 3):
                    rn = min(int(0.055 * SR), n - int(kt0 * SR))
                    if rn > 32:
                        t = NP.arange(rn, dtype=NP.float64) / SR
                        noise = rng.standard_normal(rn) * 0.35
                        body = NP.sin(2.0 * math.pi * 420.0 * t) * 0.65 + NP.sin(2.0 * math.pi * 890.0 * t) * 0.3
                        rim = (body + noise) * NP.exp(-t * 58.0) * perc_g * 0.14
                        s0 = int(kt0 * SR)
                        _add_segment(left, s0, rim * 0.92)
                        _add_segment(right, s0, rim * 1.05)

                # Micro-hihat on 8th off-beats
                ht0 = kt0 + beat_sec * 0.5
                if ht0 < total_sec:
                    hn = min(int(0.032 * SR), n - int(ht0 * SR))
                    if hn > 16:
                        t = NP.arange(hn, dtype=NP.float64) / SR
                        # High-passed white noise via first difference
                        raw_n = rng.standard_normal(hn + 1)
                        hp = raw_n[1:] - raw_n[:-1]
                        hat = hp * NP.exp(-t * 95.0) * perc_g * 0.065
                        s0 = int(ht0 * SR)
                        _add_segment(left, s0, hat * 1.1)
                        _add_segment(right, s0, hat * 0.88)

    # Side-chain duck: sub-bass dips ~70% under each kick and recovers over ~90 ms.
    duck = NP.ones(n, dtype=NP.float64)
    d_len = int(0.24 * SR)
    d_t = NP.arange(d_len, dtype=NP.float64) / SR
    d_shape = 1.0 - 0.7 * NP.exp(-d_t / 0.09) * NP.minimum(1.0, d_t / 0.004 + 0.6)
    for kt in kick_times:
        k0 = int(kt * SR)
        k1 = min(n, k0 + d_len)
        if k0 < n:
            duck[k0:k1] = NP.minimum(duck[k0:k1], d_shape[: k1 - k0])
    bass_bus = NP.asarray(bass_bus) * duck
    left = NP.asarray(left) + bass_bus
    right = NP.asarray(right) + bass_bus

    # Filter-open build: late Act 3 through Act 4 tucks the bed behind a darker low-pass, then opens
    # smoothly right onto the beat-aligned Act 5 centrepiece downbeat.
    def smoothstep(x):
        x = NP.clip(x, 0.0, 1.0)
        return x * x * (3.0 - 2.0 * x)

    tt = NP.arange(n, dtype=NP.float64) / SR
    close_start = max(t_act3, t_act4 - 4.0)
    close = smoothstep((tt - close_start) / 4.0) * 0.62
    reopen = smoothstep((tt - (t_act4 + 0.5)) / max(1.0, t_act5 - (t_act4 + 0.5))) ** 1.6
    bright_w = 1.0 - close * (1.0 - reopen)
    out = []
    for ch in (left, right):
        bright = _soft_lp(ch, 6500.0)
        dark = _soft_lp(ch, 1500.0)
        out.append(bright * bright_w + dark * (1.0 - bright_w))
    return out[0], out[1]


def render_sfx_stem(total_sec: float, cues: list[dict]) -> tuple:
    """Synthesizes frame-accurate, subtle Apple/Linear-grade tactile UI foley SFX."""
    n = int(round(total_sec * SR))
    left = _zeros(n)
    right = _zeros(n)

    def make_noise(length: int, seed: int):
        return NP.random.default_rng(seed).standard_normal(length)

    def sfx_samples(kind: str, idx: int):

        if kind == "click":
            m = int(0.028 * SR)
            t = NP.arange(m, dtype=NP.float64) / SR
            tap = (NP.sin(2 * math.pi * 1450 * t) * 0.45 + NP.sin(2 * math.pi * 680 * t) * 0.55) * NP.exp(-t * 170)
            return tap * 0.48, tap * 0.48

        if kind == "keystroke":
            m = int(0.45 * SR)
            out = NP.zeros(m, dtype=NP.float64)
            for k, off in enumerate([0.0, 0.065, 0.13, 0.21, 0.285, 0.36]):
                s0 = int(off * SR)
                kn = min(int(0.024 * SR), m - s0)
                t = NP.arange(kn, dtype=NP.float64) / SR
                f = 900 + (k % 3) * 140
                tap = (NP.sin(2 * math.pi * f * t) + 0.3 * make_noise(kn, 100 + idx * 10 + k)) * NP.exp(-t * 190)
                out[s0 : s0 + kn] += tap * 0.30
            return out, out * 0.96

        if kind == "whoosh":
            m = int(0.36 * SR)
            t = NP.arange(m, dtype=NP.float64) / SR
            env = NP.sin(math.pi * (t / 0.36)) ** 1.6
            raw = make_noise(m, 200 + idx)
            smooth = _soft_lp(raw, 1300.0) * env * 0.34
            pan_l = NP.linspace(1.1, 0.6, m)
            pan_r = NP.linspace(0.6, 1.1, m)
            return smooth * pan_l, smooth * pan_r

        if kind == "drop":
            m = int(0.55 * SR)
            t = NP.arange(m, dtype=NP.float64) / SR
            freq = 125.0 * NP.exp(-t * 4.5) + 34.0
            phase = 2 * math.pi * NP.cumsum(freq) / SR
            env = NP.minimum(1.0, t / 0.005) * NP.exp(-t * 4.6)
            sub = NP.sin(phase) * env * 0.72
            return sub, sub

        if kind == "sheet_open":
            m = int(0.24 * SR)
            t = NP.arange(m, dtype=NP.float64) / SR
            air = _soft_lp(make_noise(m, 300 + idx), 1800.0) * NP.sin(math.pi * t / 0.24) * 0.18
            chime = NP.sin(2 * math.pi * (440 + 220 * (t / 0.24)) * t) * NP.exp(-t * 18) * 0.16
            return air + chime, (air + chime) * 0.98

        if kind == "tab_pop":
            m = int(0.08 * SR)
            t = NP.arange(m, dtype=NP.float64) / SR
            freq = 320.0 + 360.0 * (1.0 - NP.exp(-t * 42.0))
            phase = 2 * math.pi * NP.cumsum(freq) / SR
            pop = NP.sin(phase) * NP.minimum(1.0, t / 0.004) * NP.exp(-t * 46.0) * 0.42
            return pop, pop

        if kind == "ssh_connect":
            m = int(0.42 * SR)
            t = NP.arange(m, dtype=NP.float64) / SR
            n1 = NP.sin(2 * math.pi * 587.33 * t) * NP.exp(-t * 10.0) * 0.26
            t2 = NP.maximum(0.0, t - 0.085)
            n2 = NP.where(t >= 0.085, NP.sin(2 * math.pi * 880.0 * t2) * NP.exp(-t2 * 8.5) * 0.28, 0.0)
            return n1 + n2 * 0.9, n1 * 0.9 + n2

        if kind == "pulse_tick":
            m = int(0.11 * SR)
            t = NP.arange(m, dtype=NP.float64) / SR
            blip = (NP.sin(2 * math.pi * 880 * t) + 0.25 * NP.sin(2 * math.pi * 1760 * t)) * NP.minimum(1.0, t / 0.003) * NP.exp(-t * 38) * 0.28
            return blip, blip

        if kind == "amber_ping":
            m = int(0.36 * SR)
            t = NP.arange(m, dtype=NP.float64) / SR
            p1 = NP.sin(2 * math.pi * 698.46 * t) * NP.exp(-t * 14.0) * 0.24
            t2 = NP.maximum(0.0, t - 0.11)
            p2 = NP.where(t >= 0.11, NP.sin(2 * math.pi * 523.25 * t2) * NP.exp(-t2 * 11.0) * 0.24, 0.0)
            return p1 + p2, p1 + p2

        if kind == "approve_chord":
            m = int(0.85 * SR)
            t = NP.arange(m, dtype=NP.float64) / SR
            l_sig = NP.zeros(m, dtype=NP.float64)
            r_sig = NP.zeros(m, dtype=NP.float64)
            for k, f in enumerate([293.66, 440.0, 587.33, 659.25, 739.99]):
                delay = k * 0.025
                tk = NP.maximum(0.0, t - delay)
                note = NP.where(t >= delay, NP.sin(2 * math.pi * f * tk) * NP.minimum(1.0, tk / 0.012) * NP.exp(-tk * 4.2), 0.0)
                l_sig += note * (0.14 if k % 2 == 0 else 0.10)
                r_sig += note * (0.10 if k % 2 == 0 else 0.14)
            return l_sig, r_sig

        if kind == "archive_sweep":
            m = int(0.32 * SR)
            t = NP.arange(m, dtype=NP.float64) / SR
            env = NP.sin(math.pi * t / 0.32) ** 1.4
            sweep = _soft_lp(make_noise(m, 400 + idx), 950.0) * env * 0.28
            tone = NP.sin(2 * math.pi * (460 - 180 * (t / 0.32)) * t) * env * 0.10
            return sweep + tone, sweep + tone

        if kind == "lid_close":
            m = int(0.22 * SR)
            t = NP.arange(m, dtype=NP.float64) / SR
            thud = NP.sin(2 * math.pi * (145 * NP.exp(-t * 14) + 52) * t) * NP.exp(-t * 22) * 0.45
            latch = _soft_lp(make_noise(m, 500 + idx), 600.0) * NP.exp(-t * 60) * 0.25
            return thud + latch, thud + latch

        if kind == "outro_chime":
            m = int(2.6 * SR)
            t = NP.arange(m, dtype=NP.float64) / SR
            l_sig = NP.zeros(m, dtype=NP.float64)
            r_sig = NP.zeros(m, dtype=NP.float64)
            for k, f in enumerate([293.66, 440.0, 587.33, 659.25, 880.0]):
                note = (NP.sin(2 * math.pi * f * t) + 0.15 * NP.sin(4 * math.pi * f * t)) * NP.minimum(1.0, t / 0.02) * NP.exp(-t * (1.35 + k * 0.15))
                l_sig += note * (0.13 if k % 2 == 0 else 0.09)
                r_sig += note * (0.09 if k % 2 == 0 else 0.13)
            return l_sig, r_sig

        return _zeros(1), _zeros(1)

    for idx, cue in enumerate(cues):
        s0 = int(round(cue["timeSec"] * SR))
        gain = float(cue.get("gain", 0.7))
        sl, sr = sfx_samples(cue["kind"], idx)
        _add_segment(left, s0, sl, gain)
        _add_segment(right, s0, sr, gain)

    return left, right


def master_audio(music_wav: Path, sfx_wav: Path, out_wav: Path, total_sec: float, custom_music: Path | None) -> None:
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        raise RuntimeError("ffmpeg is required to master the audio track")

    out_wav.parent.mkdir(parents=True, exist_ok=True)
    music_input = custom_music if custom_music else music_wav
    music_vol = "0.72" if custom_music else "0.88"
    fade_out_start = max(0.0, total_sec - 2.2)

    # Trim/pad music to exact composition duration, add a short early-reflection micro-ambience (aecho),
    # mix with frame-accurate UI SFX stem, and normalize to -14 LUFS broadcast/web target.
    filter_complex = (
        f"[0:a]aresample={SR},aformat=channel_layouts=stereo,"
        f"apad=whole_dur={total_sec:.3f},atrim=0:{total_sec:.3f},"
        f"aecho=0.85:0.6:37|61:0.14|0.10,"
        f"afade=t=in:st=0:d=0.4,afade=t=out:st={fade_out_start:.3f}:d=2.2,"
        f"volume={music_vol}[mus];"
        f"[1:a]aresample={SR},aformat=channel_layouts=stereo,"
        f"aecho=0.9:0.55:23|47:0.09|0.06,"
        f"apad=whole_dur={total_sec:.3f},atrim=0:{total_sec:.3f},volume=0.85[sfx];"
        f"[mus][sfx]amix=inputs=2:duration=first:normalize=0,"
        f"loudnorm=I=-14:TP=-1.5:LRA=9,"
        # loudnorm resamples internally and drops its lookahead tail: resample back and pad to the exact length
        f"aresample={SR},asetpts=N/SR/TB,apad=whole_dur={total_sec:.3f},"
        f"atrim=0:{total_sec:.3f}[out]"
    )

    cmd = [
        ffmpeg,
        "-y",
        "-hide_banner",
        "-loglevel",
        "error",
        "-i",
        str(music_input),
        "-i",
        str(sfx_wav),
        "-filter_complex",
        filter_complex,
        "-map",
        "[out]",
        "-ar",
        str(SR),
        "-ac",
        "2",
        "-c:a",
        "pcm_s16le",
        str(out_wav),
    ]
    subprocess.run(cmd, check=True)


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate AiTerm showcase soundtrack & SFX.")
    parser.add_argument("--timeline", type=Path, default=None, help="Path to build/video/timeline.json")
    parser.add_argument("--out", type=Path, default=None, help="Output master WAV path")
    parser.add_argument("--music", type=Path, default=None, help="Optional custom music track (.wav/.mp3/.m4a)")
    args = parser.parse_args()

    video_root = Path(__file__).resolve().parents[1]
    repo_root = video_root.parent
    timeline_path = args.timeline or (repo_root / "build/video/timeline.json")
    out_wav = args.out or (video_root / "public/audio/master.wav")

    if not timeline_path.is_file():
        raise SystemExit(f"audio/generate.py: missing timeline JSON at {timeline_path} (run npm run export-timeline)")
    if args.music and not args.music.is_file():
        raise SystemExit(f"audio/generate.py: custom music file not found: {args.music}")

    timeline = json.loads(timeline_path.read_text(encoding="utf8"))
    total_sec = float(timeline["totalSeconds"])
    bpm = float(timeline["bpm"])
    acts = list(timeline["acts"])
    drop_sec = float(timeline["dropSec"])
    reveal_sec = float(timeline["revealSec"])
    cues = list(timeline["sfxCues"])

    with tempfile.TemporaryDirectory(prefix="aiterm-audio-") as tmpdir:
        tmp = Path(tmpdir)
        music_wav = tmp / "music.wav"
        sfx_wav = tmp / "sfx.wav"

        if args.music is None:
            ml, mr = synthesize_music(total_sec, bpm, acts, drop_sec, reveal_sec)
            write_wav_stereo(music_wav, ml, mr)

        sl, sr = render_sfx_stem(total_sec, cues)
        write_wav_stereo(sfx_wav, sl, sr)

        master_audio(music_wav, sfx_wav, out_wav, total_sec, args.music)

    mode = f"custom music ({args.music.name})" if args.music else f"synthesized {bpm:.0f} BPM score"
    print(f"audio: mastered {out_wav} ({total_sec:.1f}s, {SR}Hz stereo, -14 LUFS, {mode} + {len(cues)} SFX)")


if __name__ == "__main__":
    main()
