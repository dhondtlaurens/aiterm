"""Small acoustic models for the tour. All times are in seconds, all notes in MIDI."""

import math
from functools import lru_cache

import numpy as np

RATE = 48_000
TAU = 2 * math.pi


def clock(seconds):
    return np.arange(round(seconds * RATE), dtype=np.float64) / RATE


def hz(note):
    return 440 * 2 ** ((note - 69) / 12)


def ease(x):
    x = np.clip(x, 0, 1)
    return x * x * (3 - 2 * x)


def envelope(t, rise, fall):
    return ease(t / rise) * ease((t[-1] - t) / fall)


def noise(rng, t, low, high, slope=3):
    """Band-limited noise. Shape a fresh excitation for every key."""
    bins = np.fft.rfftfreq(len(t), 1 / RATE)
    shape = 1 / np.sqrt(1 + (bins / high) ** (2 * slope))
    if low:
        shape *= 1 / np.sqrt(1 + (low / np.maximum(bins, 1)) ** (2 * slope))
    raw = rng.standard_normal(len(t))
    x = np.fft.irfft(np.fft.rfft(raw) * shape, n=len(t))
    return x / max(0.001, np.std(x))


class Bus:
    """A sample-accurate stereo sum and one send to the room."""

    def __init__(self, duration, seed):
        self.rng = np.random.default_rng(seed)
        self.dry = np.zeros((round(RATE * duration), 2), dtype=np.float32)
        self.send = np.zeros(len(self.dry), dtype=np.float32)

    def put(self, at, sound, level=1, pan=0, send=0):
        start = round(at * RATE)
        a, b = max(start, 0), min(start + len(sound), len(self.dry))
        if a >= b:
            return
        take = sound[a - start : b - start] * level
        if isinstance(pan, np.ndarray):
            pan = pan[a - start : b - start]
        side = (1 + pan) * math.pi * 0.25
        self.dry[a:b, 0] += take * np.cos(side)
        self.dry[a:b, 1] += take * np.sin(side)
        self.send[a:b] += take * send

    def finish(self, room):
        """A different early reflection pattern at each ear followed by a
        diffuse tail. Convolve in blocks to bound memory at 48 kHz."""
        t = clock(room)
        block = 1 << (len(t) + 1).bit_length()
        fft_size = block * 2
        space = np.random.default_rng(139)
        for channel in range(2):
            ir = np.zeros_like(t)
            for i, delay in enumerate((0.021, 0.029, 0.043, 0.059, 0.083)):
                ir[round((delay + space.uniform(-0.004, 0.004)) * RATE)] += (-1) ** i * 0.27 / (1 + i * 0.25)
            diffuse = noise(space, t, 155, 6400) * np.exp(-13 * t / room) + noise(space, t, 225, 2100) * np.exp(-6 * t / room)
            diffuse *= ease((t - 0.018) / 0.07) * envelope(t, 0.007, 0.15)
            ir += diffuse / np.linalg.norm(diffuse) * 0.35
            kernel = np.fft.rfft(ir, fft_size)
            for start in range(0, len(self.send), block):
                signal = np.fft.rfft(self.send[start : start + block], fft_size)
                y = np.fft.irfft(signal * kernel)
                end = min(start + len(y), len(self.send))
                self.dry[start:end, channel] += y[: end - start]
        return self.dry


@lru_cache(maxsize=80)
def tine(note, bright):
    """A felt hammer, a slightly inharmonic tine and its sympathetic neighbour."""
    f = hz(note)
    t = clock(3.0 if bright else 1.18)
    rng = np.random.default_rng(note * 5 + int(bright))
    strike = 0.0039 if bright else 0.003
    life = (0.53 if bright else 0.159) * (410 / f) ** 0.29
    angle = TAU * f * (t + 0.000073 * (1 - np.exp(-81 * t)))
    x = np.sin(angle + 0.29 * np.exp(-18 * t) * np.sin(angle * 2.013)) * np.exp(-t / life)
    x += 0.26 * np.sin(angle * 1.0021 + 0.17) * np.exp(-0.74 * t / life)
    x += 0.28 * np.sin(angle * 0.9988 - 1.73) * np.exp(-0.89 * t / life)
    for partial, magnitude, decay in (
        (2, 0.42, 1.33),
        (3, 0.17, 1.81),
        (4, 0.087, 2.64),
        (5, 0.074, 3.99),
        (7, 0.045, 4.9),
        (8, 0.031, 6.2),
    ):
        ratio = partial * np.sqrt(1 + 0.00029 * partial**2)
        x += magnitude * np.sin(angle * ratio + rng.uniform(-2.2, 2.2)) * np.exp(-decay * t / life)
    if bright:
        x += 0.106 * np.sin(angle * 4.12) * np.exp(-4.3 * t / life)
        x += 0.069 * np.sin(angle * 6.87 + 1.4) * np.exp(-7.3 * t / life)
        x += 0.074 * np.sin(angle * 9.04 + 0.8) * np.exp(-8.1 * t / life)
    body = int(0.13 * RATE)
    knock = noise(rng, t[:body], 130, 1130)
    x[:body] += 0.31 * knock * np.exp(-72 * t[:body])
    return (0.77 * envelope(t, strike, 0.31) * x).astype(np.float32)


@lru_cache(maxsize=64)
def felt(note):
    """Three strings on one bridge. The felt strike loses its high partials
    early and the unison drifts a little during the longer second decay."""
    rng = np.random.default_rng(12655 + note)
    f = hz(note)
    t = clock(3.28)
    pitch = f / 440
    point = rng.uniform(0.113, 0.136)
    stretch = 0.00018 * pitch**0.94
    life = 0.69 / pitch**0.33
    ring = np.zeros_like(t)
    shape = [1.01, 0.89, 0.42, 0.39, 0.21, 0.136, 0.12, 0.08, 0.052, 0.039, 0.032, 0.024]
    for partial, magnitude in enumerate(shape, 1):
        harmonic = f * partial * (1 + stretch * partial**2) ** 0.5
        if harmonic > 8500:
            break
        # The hammer touches the string away from the node.
        pressure = np.sin(np.pi * partial * point)
        strike = (0.36 if partial == 1 else 0.01) + 0.94 * pressure
        amplitude = magnitude * strike * rng.uniform(0.87, 1.08) / (1 + (harmonic / 3410) ** 2)
        theta = TAU * harmonic * (t + 0.000105 * (1 - np.exp(-83 * t)))
        clear = 1 + 0.20 * (partial - 1) + 0.032 * (partial - 1) ** 2
        decay = 0.68 * np.exp(-1.27 * t * clear / life) + 0.32 * np.exp(-0.55 * t * clear**0.76 / life)
        phase = rng.uniform(-0.54, 0.54)
        strings = (
            0.54 * np.sin(theta + phase) + 0.28 * np.sin(theta * 1.00135 + phase + 1.2) + 0.29 * np.sin(theta * 0.99819 + phase - 0.69)
        )
        ring += amplitude * strings * decay
    hit = int(0.18 * RATE)
    touch = noise(rng, t[:hit], 120, 860) + 0.25 * noise(rng, t[:hit], 480, 3400)
    ring[:hit] += 0.284 * touch * np.exp(-51 * t[:hit])
    return (1.25 * envelope(t, 0.005 / pitch**0.27, 0.61) * ring).astype(np.float32)


@lru_cache(maxsize=32)
def prism(note):
    """Thin curved glass, struck near the rim. The main mode splits
    into a beating pair, and high modes vanish soon after the touch."""
    t = clock(3.2)
    f = hz(note)
    p = TAU * f * (t + 0.000039 * (1 - np.exp(-130 * t)))
    pair = 0.62 * np.sin(p) + 0.52 * np.sin(p * 1.00168 - 0.92)
    shell = 0.28 * np.sin(p * 2.0024 + 0.14) * np.exp(-2.51 * t)
    shell += 0.12 * np.sin(p * 3.011 - 1.94) * np.exp(-3.41 * t)
    shell += 0.101 * np.sin(p * 2.7096 + 0.53) * np.exp(-4.25 * t)
    shell += 0.069 * np.sin(p * 4.538 - 0.64) * np.exp(-10 * t)
    shell += 0.043 * np.sin(p * 6.86 - 1.26) * np.exp(-15 * t)
    flutter = 0.85 + 0.15 * np.cos(31.5 * t + 1.42)
    x = pair * np.exp(-1.36 * t) + shell * flutter
    return (envelope(t, 0.009, 0.53) * x).astype(np.float32)


@lru_cache(maxsize=48)
def pluck(note):
    """Short plucked string. The contact point and the support both
    suppress partials that have a node close to them."""
    t = clock(1.3)
    f = hz(note)
    rng = np.random.default_rng(9456 + note)
    displacement = rng.uniform(0.14, 0.21)
    pickup = rng.uniform(0.046, 0.078)
    ring = np.zeros_like(t)
    for n in range(1, 23):
        frequency = f * n * (1 + 0.000039 * n * n) ** 0.5
        if frequency > 12300:
            break
        position = np.sin(np.pi * n * displacement) * np.sin(np.pi * n * pickup)
        amplitude = position / (n**1.67 * (1 + (frequency / 5900) ** 1.72))
        phase = TAU * frequency * (t + 0.000084 * (1 - np.exp(-188 * t)))
        life = 3.4 + n * 0.68 + frequency * 0.00089
        drift = np.sin(phase + 0.85 * np.sin(23 * t)) * np.exp(-life * t)
        ring += amplitude * (np.sin(phase) * np.exp(-life * t) + 0.33 * drift)
    ring *= 0.88 / np.sqrt(np.mean(ring[:900] ** 2))
    tap = noise(rng, t[:3600], 350, 3500)
    ring[:3600] += 0.23 * tap * np.exp(-147 * t[:3600])
    return (0.91 * envelope(t, 0.0025, 0.39) * ring).astype(np.float32)


def bowed(bus, at, note, length, volume, pan):
    """Two strings bow the chord from opposite sides, entering a little apart."""
    f = hz(note)
    for sign in (-1, 1):
        t = clock(length)
        offset, drift = bus.rng.random(2)
        bow = t * (1 + sign * (0.0013 + 0.0012 * drift)) + 0.000095 * np.sin(2.1 * t + 7 * offset)
        phase = TAU * (f * bow + offset)
        expression = 0.76 + 0.21 * np.sin(4.5 * offset + t * 1.88)
        signal = np.sin(phase) + 0.22 * np.sin(2 * phase + expression) + 0.092 * np.sin(3 * phase - 0.6) + 0.036 * np.sin(5 * phase)
        signal += 0.037 * np.sin(phase * 4 + offset) + 0.023 * np.sin(phase * 7 + offset)
        signal *= expression * envelope(t, min(0.86, length / 3), min(1.46, 0.47 * length))
        bus.put(at + offset * 0.06, signal, volume * 0.71, pan + sign * 0.34, 0.51)


def bass(note, length):
    """A finger catches the string just before it opens up."""
    t = clock(length)
    phase = TAU * hz(note) * (t + 0.00052 * (1 - np.exp(-100 * t)))
    transient = np.exp(-9 * t)
    body = 0.83 * np.sin(phase) + 0.43 * np.sin(2 * phase + 0.34) + 0.24 * np.sin(3 * phase - 0.2)
    body += (0.046 * np.sin(5.006 * phase) + 0.027 * np.sin(7.013 * phase) + 0.012 * np.sin(9 * phase)) * np.exp(-2 * t)
    x = np.tanh(body + transient * (0.27 * np.sin(5 * phase) + 0.12 * np.sin(4 * phase + 1)))
    return x * envelope(t, 0.008, length * 0.39) * (0.72 + transient * 0.28)


@lru_cache
def kick():
    t = clock(0.52)
    phase = TAU * (50 * t + 1.14 * (1 - np.exp(-38 * t)) + 0.43 * (1 - np.exp(-180 * t)))
    body = np.sin(phase - 0.8) * np.exp(-11.2 * t)
    head = 0.188 * np.sin(phase * 3.1) * np.exp(-64 * t) + 0.1 * np.sin(phase * 8.01) * np.exp(-134 * t)
    wood = 0.147 * np.sin(phase * 19.1 + 1) * np.exp(-223 * t)
    return np.tanh(1.37 * body + head + wood) * envelope(t, 0.001, 0.11)


def tick(rng, rim):
    if rim:
        t = clock(0.235)
        # A cross-stick click, a low pitched shell and loose wires.
        air = noise(rng, t, 1220, 5680)
        phi = TAU * rng.uniform(0.96, 1.08) * (t + 0.00026 * (1 - np.exp(-118 * t)))
        click = np.sin(phi * 931) + 0.58 * np.sin(phi * 1482) + 0.34 * np.sin(phi * 3270)
        body = np.sin(phi * 205) + 0.69 * np.sin(phi * 364 + 1.52) + 0.24 * np.sin(phi * 562)
        x = 0.87 * click * np.exp(-147 * t) + 0.84 * body * np.exp(-36 * t)
        x += 0.63 * air * (0.6 + 0.4 * np.cos(TAU * 62 * t)) * np.exp(-26 * t)
        x += 0.23 * noise(rng, t, 5400, 11400) * np.exp(-57 * t)
    else:
        t = clock(0.141)
        # A short, irregular brush on the edge.
        drift = rng.uniform(0.94, 1.04)
        hiss = noise(rng, t, 4660 * drift, 12600 * drift)
        chink = noise(rng, t, 134, 702)
        chink *= np.sin(TAU * 7711 * drift * t) + 0.73 * np.sin(TAU * 6483 * drift * t)
        x = 0.81 * (hiss + 0.58 * chink) * np.exp(-rng.uniform(38, 63) * t)
    return x * envelope(t, 0.0013, 0.032)
