"""Foley for the film. Nothing is sampled from a live session."""

import numpy as np
from sound import TAU, Bus, clock, envelope, hz, noise


def keystroke(bus, at, pan, weight, kind):
    """The fingertip arrives first. A damped keycap, the chassis and
    a much lighter release follow. Space has a broader, lower attack."""
    rng = bus.rng
    space = kind == "space"
    pitch = rng.uniform(0.91, 1.13) * (0.78 if space else 1.0)
    strength = 0.022 * (0.58 if space else weight**1.22) * rng.uniform(0.59, 1.17)
    t = clock(0.164)
    touch = noise(rng, t, 82, 890) * np.exp(-74 * t)
    bus.put(at - 0.014, touch * envelope(t, 0.0061, 0.02), strength * 0.28, pan, 0.19)

    body = 0.37 * noise(rng, t, 267 * pitch, 1630 * pitch) * np.exp(-137 * t)
    body += 0.32 * noise(rng, t, 1840 * pitch, 7762 * pitch) * np.exp(-244 * t)
    body += 0.21 * noise(rng, t, 3635, 8500) * np.exp(-499 * t)
    for partial, magnitude, decay in (
        (278, 0.29, 89),
        (563, 0.43, 107),
        (809, 0.42, 114),
        (1286, 0.29, 146),
        (1757, 0.34, 157),
        (2496, 0.27, 204),
    ):
        body += magnitude * np.sin(TAU * partial * pitch * t + rng.uniform(-0.74, 0.74)) * np.exp(-decay * t)
    if space:
        body += 0.55 * np.sin(TAU * (211 * t + 0.21 * (1 - np.exp(-53 * t)))) * np.exp(-62 * t)
    pan += rng.uniform(-0.13, 0.13)
    bus.put(at, body * envelope(t, 0.00115, 0.031), strength, pan, 0.25)

    release = noise(rng, t, 1240 * pitch, 3870 * pitch) * np.exp(-180 * t)
    release += 0.41 * np.sin(TAU * 1903 * pitch * t) * np.exp(-121 * t)
    delay = rng.uniform(0.044, 0.104)
    bus.put(at + delay, release * envelope(t, 0.0014, 0.023), strength * rng.uniform(0.21, 0.49), pan, 0.19)


def switch(bus, at, pan, weight, kind):
    """Travel, impact on the case, then a smaller spring release."""
    rng = bus.rng
    click, enter = kind == "click", kind == "enter"
    pitch = rng.uniform(0.91, 1.11) * (1.66 if click else 0.69 if enter else 1)
    strength = (0.055 if click else 0.098 if enter else 0.036) * weight * rng.uniform(0.82, 1.07)
    t = clock(0.095)
    impact = noise(rng, t, 455 * pitch, 2700 * pitch)
    tick = noise(rng, t, 4600, 9600)
    if not click and not enter:
        strength *= rng.uniform(0.55, 1.17)
    x = 0.66 * impact * np.exp(-191 * t)
    x += (0.41 if click else 0.32) * tick * np.exp(-408 * t)
    for partial, decay in ((641, 109), (1006, 224), (1764, 277), (2971, 352)):
        x += 0.39 * np.sin(TAU * partial * t * pitch + rng.random()) * np.exp(-decay * t)
    bus.put(at, x * envelope(t, 0.0007, 0.012), strength, pan, 0.12)

    delay = rng.uniform(0.044, 0.091) if click else rng.uniform(0.031, 0.055)
    release = (0.89 * tick + np.sin(TAU * 2088 * t * pitch)) * np.exp(-309 * t)
    bus.put(at + delay, release * envelope(t, 0.00035, 0.012), strength * (0.44 if click else 0.34), pan, 0.1)
    if enter or weight > 1.2:
        body = np.sin(TAU * (173 * t * pitch + 0.13 * (1 - np.exp(-91 * t)))) * np.exp(-42 * t)
        bus.put(at + 0.006, body * envelope(t, 0.001, 0.022), strength * 1.3, pan)


def contact(bus, at, pan, weight, kind):
    """The stack settles into place with a very light contact. Answer
    requests fall a fourth. Completed work resolves upwards."""
    plate = kind == "glass"
    t = clock(0.29)
    f = 126 if plate else 244
    impact = np.sin(TAU * (t * f + 0.56 * (1 - np.exp(-65 * t)))) * np.exp(-28 * t)
    impact += 0.41 * noise(bus.rng, t, 290, 2110) * np.exp(-123 * t)
    bus.put(at, impact * envelope(t, 0.001, 0.06), 0.069 * weight, pan, 0.21)
    if plate:
        # A small pitch change as different sheets seat in the frame.
        shift = 1.31 * pan
        notes = (95 + shift, 102 + shift)
        strength, time, interval = 0.0091, 0.112, 0.012
    elif kind == "lock":
        notes = (76, 83)
        strength, time, interval = 0.031, 0.184, 0.102
    else:
        notes = (83, 78)
        strength, time, interval = 0.053, 0.191, 0.142
    for i, note in enumerate(notes):
        t = clock(time * 6)
        life = t / time
        theta = TAU * hz(note) * (t - 0.00028 * (1 - np.exp(-57 * t)))
        tap = (
            np.sin(theta)
            + 0.21 * np.sin(2.006 * theta - 0.7) * np.exp(-0.88 * life)
            + 0.19 * np.sin(theta * 2.661 + 0.23) * np.exp(-1.64 * life)
            + 0.09 * np.sin(theta * 4.29 - 0.5) * np.exp(-4.42 * life)
        )
        tap *= np.exp(-life) * envelope(t, 0.004 if plate else 0.012, 0.13)
        bus.put(at + i * interval, tap, strength * weight, pan, 0.65)


def movement(bus, at, direction, weight):
    """Pan the sound of the leading edge along the camera move. As it
    passes, the resonant frequencies drop and the high end rolls off."""
    rng = bus.rng
    duration = rng.uniform(0.65, 0.96) * weight
    t = clock(duration)
    peak = duration * rng.uniform(0.45, 0.61)
    u = t - peak
    distance = np.hypot(u, duration * 0.129)
    position = direction * u / distance
    swell = envelope(t, peak, duration - peak) * (0.13 * duration / distance) ** 0.8
    phase = TAU * rng.uniform(0.86, 1.15) * (t - 0.17 * distance)
    pitch = 1.11 / weight
    edge = noise(rng, t, 122 * pitch, 625 * pitch) * (0.8 + 0.2 * np.sin(phase * 23))
    edge += 0.29 * noise(rng, t, 480 * pitch, 1580 * pitch) * swell
    edge += 0.11 * noise(rng, t, 2240, 7430) * swell**3
    bus.put(at - peak, edge * swell, 0.0092 * weight, position, 0.72)
    # The low vibration of the whole plate and an off-centre brush on
    # its upper face. The two sides of the room hear different eddies.
    if weight > 0.86:
        body = np.sin(phase * 63) + 0.32 * np.sin(phase * 133 + 0.86)
        bus.put(at - peak, body * swell, 0.048 * weight, 0.1 * position)
    for side in (-1, 1):
        brush = noise(rng, t, 1, 117) * np.sin(phase * 1657)
        eddy = noise(rng, t, 92 * pitch, 341 * pitch)
        signal = (0.31 * brush * swell + eddy) * swell
        bus.put(at - peak + side * direction * 0.114, signal, 0.0061 * weight, side * 0.86, 0.57)


def orbit(bus, at, pan, weight):
    """Each point of light sweeps across the room at a different speed."""
    rng = bus.rng
    for _ in range(round(112 * weight)):
        start = rng.uniform(0, 3.14 * weight)
        note = rng.choice([76, 78, 81, 83, 86, 90, 93, 97, 102])
        t = clock(rng.uniform(0.17, 0.72))
        warp = t * rng.uniform(0.997, 1.002) + t * t * rng.uniform(-0.02, 0.02)
        spark = np.sin(TAU * hz(note) * warp) * np.exp(-9 * t)
        strength = 0.002 + 0.008 * np.sin(np.pi * start / (3.14 * weight))
        position = pan + weight * np.sin(TAU * start * 0.53 + t[-1])
        bus.put(at + start, spark * envelope(t, 0.021, 0.13), weight * strength, position, 0.86)


def effects(seconds, timeline):
    bus = Bus(seconds, seed=407)
    for cue in timeline["cues"]:
        at = cue["frame"] / timeline["fps"]
        kind, pan, weight = cue["kind"], cue["pan"], cue["weight"]
        # Recutting a sequence should not change the sound of later shots.
        bus.rng = np.random.default_rng((407, cue["frame"], *kind.encode()))
        if kind in {"letter", "space"}:
            keystroke(bus, at, pan, weight, kind)
        elif kind in {"click", "key", "enter"}:
            switch(bus, at, pan, weight, kind)
        elif kind in {"glass", "lock", "alert"}:
            contact(bus, at, pan, weight, kind)
        elif kind == "air":
            movement(bus, at, pan, weight)
        elif kind == "orbit":
            orbit(bus, at, pan, weight)
        else:
            raise ValueError(f"No instrument for {kind}")
    return bus.finish(0.77)
