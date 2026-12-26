"""Original score for the tour. Forty bars at 120 BPM."""

import numpy as np
from sound import (
    TAU,
    Bus,
    bass,
    bowed,
    clock,
    envelope,
    felt,
    hz,
    kick,
    pluck,
    prism,
    tick,
    tine,
)

# Each bar has its own bass note, upper voices and dynamics. The B minor
# opening keeps C# high. The last three notes resolve to D major.
#                  chord tones              bow   pulse  bass
# fmt: off
BARS = [
    (35, (54, 59, 62, 69, 73),               53,     0,   44),   # Task
    (33, (54, 57, 62, 64, 71),               65,    32,   56),
    (32, (52, 59, 64, 66, 71),               62,    54,   64),   # Four agents
    (30, (54, 59, 61, 62, 69),               74,    60,   69),
    (38, (54, 57, 61, 64, 69),               72,    52,   67),
    (31, (50, 59, 62, 66, 69),               57,    36,   59),   # Prompt
    (28, (52, 57, 59, 64, 66),               69,    57,   64),
    (35, (54, 57, 61, 62, 66),               67,   100,   93),   # Window opens
    (33, (52, 57, 59, 61, 66),               47,    92,   92),   # Second worktree
    (32, (52, 59, 64, 66, 71),               60,    81,   88),
    (31, (50, 57, 59, 62, 66),               66,    88,   76),   # Both tabs, eight planets
    (30, (50, 57, 61, 64, 69),               59,    67,   75),
    (33, (52, 57, 59, 61, 66),               49,    93,   94),
    (30, (50, 57, 62, 64, 69),               53,    45,   67),   # Now
    (31, (50, 57, 59, 62, 66),               61,    76,   72),
    (28, (50, 56, 59, 62, 66),               65,    85,   78),   # History
    (35, (54, 57, 59, 61, 66),               64,    93,   87),   # Timeline
    (33, (52, 57, 61, 62, 66),               66,    72,   70),
    (30, (54, 58, 61, 64, 68),               48,     0,   50),   # Choose a phase
    (31, (50, 57, 59, 62, 66),               72,     0,   77),   # Sky
    (30, (50, 57, 61, 64, 69),               91,     0,   79),
    (33, (52, 57, 59, 62, 66),              100,     0,   87),
    (28, (52, 56, 59, 63, 66),               74,    44,   62),
    (35, (54, 57, 61, 62, 66),               69,    77,   82),   # Signal
    (33, (54, 57, 61, 64, 69),               60,    85,   85),
    (32, (52, 59, 64, 66, 71),               57,    77,   84),
    (33, (52, 57, 59, 61, 64),               63,    87,   86),   # Match
    (35, (54, 57, 59, 62, 66),               63,    79,   82),
    (30, (50, 57, 61, 64, 69),               61,    85,   87),
    (31, (50, 57, 59, 62, 66),               72,    94,   95),   # Operator
    (28, (52, 57, 59, 64, 66),               58,    61,   64),
    (28, (50, 55, 59, 62, 66),               59,    22,   54),   # Decision
    (33, (52, 55, 59, 62, 66),               52,     0,   48),
    (30, (50, 57, 61, 64, 69),               69,    41,   66),
    (31, (50, 57, 59, 62, 66),               76,    79,   80),   # Reply
    (33, (52, 57, 59, 61, 66),               86,    90,   87),
    (35, (54, 59, 62, 64, 69),               89,    85,   94),   # Two halves
    (31, (50, 57, 59, 62, 66),               94,    33,   85),
    (33, (52, 57, 59, 61, 66),               84,     0,   76),
    (38, (54, 57, 62, 66, 69),               70,     0,   77),   # Signature
]
# fmt: on

# Phrases in beats, with individual attacks. The fourth and ninth are
# answered in a different register when the camera comes back to the desk.
PHRASES = {
    0: [(0.04, 66, 98), (1.5, 73, 78), (2.24, 71, 79)],
    1: [(0.5, 69, 69), (1.75, 64, 57), (3.03, 66, 63)],
    2: [(0.52, 59, 76), (1.02, 64, 67), (1.52, 68, 61), (2.02, 71, 73)],
    3: [(0.5, 73, 89), (1.75, 69, 60), (3.5, 62, 86)],
    4: [(0.02, 64, 94), (2.5, 61, 67), (3, 69, 55)],
    5: [(1.26, 59, 53), (2.5, 66, 65)],
    6: [(0.25, 59, 72), (1.25, 64, 77), (2.5, 68, 75)],
    7: [(0, 71, 93), (1.5, 66, 63), (2.26, 73, 65)],
    8: [(0.48, 69, 78), (1.45, 64, 59), (3.49, 61, 79)],
    9: [(0.04, 59, 68), (1.51, 64, 78), (2.5, 68, 51)],
    10: [(0.74, 62, 77), (1.24, 66, 66), (1.74, 69, 64), (2.24, 71, 72)],
    11: [(0.04, 74, 76), (0.54, 69, 59), (1.04, 66, 48), (1.54, 64, 61)],
    12: [(0.5, 69, 71), (1.25, 64, 72)],
    13: [(1.5, 62, 85), (3, 64, 60)],
    14: [(0.5, 66, 81), (2.5, 71, 79)],
    15: [(0, 68, 77), (1.75, 66, 51), (3, 64, 79)],
    16: [(0.5, 61, 68), (2, 66, 70), (2.74, 69, 67)],
    17: [(0.48, 64, 78), (1.5, 62, 57), (3, 57, 69)],
    18: [(0, 61, 56), (1.14, 64, 41), (2.06, 68, 44)],
    19: [(0.04, 66, 75), (2.5, 74, 52), (3.32, 81, 33)],
    20: [(0.76, 76, 66), (2.5, 73, 68), (3.02, 69, 48)],
    21: [(0.03, 71, 92), (1.51, 78, 60), (2.27, 76, 66)],
    22: [(0.5, 75, 59), (1.75, 71, 63), (3.01, 66, 65)],
    23: [(0.5, 66, 87), (2, 73, 62), (2.75, 71, 68)],
    24: [(0.5, 69, 60), (1.75, 64, 65), (3, 66, 74)],
    25: [(1.25, 68, 79), (2.75, 71, 81)],
    26: [(0.25, 76, 65), (2.5, 73, 84), (3.24, 69, 58)],
    27: [(1.5, 66, 82), (3, 62, 72)],
    28: [(0.5, 64, 87), (1.5, 69, 72), (2.75, 73, 71)],
    29: [(0.98, 71, 84), (2.5, 69, 76), (3.25, 66, 72)],
    30: [(0, 64, 71), (3, 59, 57)],
    31: [(1, 62, 69), (3.5, 66, 57)],
    32: [(0.5, 64, 65), (3, 59, 61)],
    33: [(1.7, 61, 78), (2.5, 66, 73)],
    34: [(0.5, 71, 82), (2, 74, 75), (3.25, 69, 63)],
    35: [(0.25, 73, 87), (1.5, 71, 63), (2.5, 64, 65), (3.05, 69, 68)],
    36: [(0.01, 66, 92), (1.5, 73, 66), (2.25, 71, 84)],
    37: [(0.33, 74, 85), (1.5, 69, 67), (3, 66, 72)],
    38: [(0.25, 64, 76), (1.75, 59, 57)],
    39: [(0.03, 66, 79), (0.33, 69, 69), (0.63, 74, 81)],
}


def rhythm(bus, i, start, chord, pulse):
    # A quiet, syncopated pulse under the mouse, with space for the clicks.
    def place(beat, x, amplitude, pan=0, wet=0, unsteady=0.005):
        at = start + beat * 0.5
        rest = (
            (13.3, 14),
            (17.13, 17.79),
            (20.09, 20.55),
            (23.31, 24.62),
            (25.23, 26.6),
            (35, 36),
            (49.3, 50.07),
            (60.54, 62.83),
            (66, 66.73),
            (73.18, 74),
        )
        if any(a <= at < b for a, b in rest):
            return
        bus.put(at + bus.rng.uniform(-unsteady, unsteady), x, pulse * amplitude, pan, wet)

    # Shuffle between the two tasks. Break the pattern for the Signal.
    launch = 7 <= i <= 12
    signal = 23 <= i <= 29
    beats = (0, 2.5) if i % 2 == 0 else (0, 1.75, 3.25)
    if launch:
        beats = (0, 1.52, 2.46) if i % 2 else (0, 0.79, 2.78)
    if signal:
        beats = (0, 1.77, 3.35) if i % 2 == 0 else (0, 2.81)
    for beat in beats:
        place(beat, kick(), 0.225 if beat == 0 else 0.14, unsteady=0)
    if pulse > 0.55:
        if i not in (9, 14, 17, 26, 30, 34, 36):
            place(2.01, tick(bus.rng, True), 0.058, 0.06, 0.29)
        for j in (0, 1, 3, 5, 6):
            offset = 0.031 if launch and j % 2 == 0 else 0
            place(
                0.5 + j * 0.5 + offset,
                tick(bus.rng, False),
                0.031 if j % 2 == 0 else 0.018,
                (-1) ** j * 0.33,
                0.17,
            )
    figure = ((0.75, 0), (1.49, 2), (2.25, 1), (2.76, 3), (3.5, 0))
    if launch:
        figure = ((0.28, 1), (0.54, 2), (1.75, 3), (2.15, 2), (2.84, 0), (3.53, 1))
    if signal:
        figure = ((0.23, 0), (1, 1), (1.74, 3), (2.23, 2), (3.46, 1))
    for j, (beat, voice) in enumerate(figure):
        note = chord[voice] + (12 if i % 4 == 2 and j == 3 else 0)
        if launch or signal:
            bright = signal and (i % 2 == 1 or j % 2 == 0)
            touch = 0.036 if bright else 0.044
            timbre = pluck(note + (12 if bright else 0))
            place(beat, timbre, touch if j % 2 == 0 else touch * 0.7, (-1) ** j * 0.48, 0.33)
        else:
            place(beat, tine(note, False), 0.069 if j % 2 == 0 else 0.042, (-1) ** j * 0.32, 0.28)


def sky(bus):
    # The first glint peeks out just ahead of the downbeat. The shell
    # already resonates in reverse by the time the type rushes past it.
    for i, note in enumerate((59, 66, 71, 74, 81, 76)):
        t = clock(4.3)
        f = hz(note)
        roll = np.sin(TAU * (0.39 + 0.016 * i) * t + 0.78 * i)
        tone = np.sin(TAU * f * t + 1.4 * roll)
        y = tone * envelope(t, 1.86, 2.09) * (0.82 + 0.15 * roll)
        bus.put(38.42 + i * 0.26, y, 0.022 - i * 0.0016, -0.75 + i * 0.30, 0.66)
    for at, note in ((39.94, 81), (40.04, 86), (40.15, 90), (40.21, 97)):
        level = 0.042 * (1 - 0.032 * (note - 81))
        pan = (note - 89) * 0.092
        bus.put(at - 3.2, prism(note)[::-1], level, pan, 0.81)
        bus.put(at, prism(note), level * 0.9, -pan, 0.81)
    # Strengthen the lower register under the first turn.
    bus.put(39.93, bass(30, 2.17), 0.041)
    bus.put(40, kick(), 0.157)


def signature(bus):
    # The lamp behind the cursor warms up. Echo the first three notes
    # and bring them back to rest on D when the name comes into focus.
    for i, note in enumerate((78, 85, 83)):
        pan = -0.45 + i * 0.45
        at = 75.14 + i * 0.089
        bus.put(at - 3.2, prism(note)[::-1], 0.025, pan, 0.7)
        bus.put(at, prism(note), 0.034, -pan, 0.81)
    for i, note in enumerate((78, 81, 86)):
        at = 78.014 + i * 0.15
        bus.put(at, prism(note), 0.037 + 0.006 * i, (i - 1) * 0.5, 0.6)


def score(seconds):
    if seconds != len(BARS) * 2:
        raise ValueError("The score needs two seconds per bar")
    bus = Bus(seconds, seed=325)
    for i, (root, chord, string, pulse, low) in enumerate(BARS):
        start = i * 2.0
        for voice, pitch in enumerate(chord):
            pan = (-0.09, 0.24, -0.31, 0.36, -0.2)[voice]
            bowed(bus, start - 0.36, pitch, 3.29, string * 0.000338, pan)
        bus.put(start + 0.016, bass(root, 1.4 if pulse > 61 else 1.92), low * 0.00163)
        if pulse > 61:
            bus.put(start + 1.495, bass(root + (12 if i % 4 == 1 else 0), 0.44), low * 0.00122)
        if pulse:
            rhythm(bus, i, start, chord, pulse / 100)
        for beat, note, velocity in PHRASES[i]:
            at = start + beat * 0.5
            pan = min(0.48, max(-0.45, (note - 67) * 0.024))
            if i == 2:
                pan = (beat - 1.25) * 0.84
            note_sample = felt(note) if i in (19, 20, 21, 22, 36, 37, 39) else tine(note, True)
            bus.put(at, note_sample, velocity * 0.00129, pan, 0.61)
            bus.put(at + 0.375, note_sample, velocity * 0.00019, -pan * 1.1, 0.53)
    sky(bus)
    signature(bus)
    # Pull the room in close for the three interruptions. The sky and the
    # closing camera move are the two wide dynamic peaks.
    result = bus.finish(2.37)
    # fmt: off
    swells = [(0, 0.88), (5, 1.03), (9, 0.92), (11, 0.78), (14, 1.04),
              (17, 0.99), (18.2, 0.89), (20.6, 1.03), (23.21, 0.94), (23.58, 0.68),
              (25, 0.88), (26.2, 0.7), (29.5, 0.91), (33, 1), (36, 0.68),
              (37.5, 0.62), (37.97, 0.16), (38.4, 0.67), (39.65, 1.05), (40.02, 1.1), (41.4, 1.17), (43.2, 1.14),
              (45, 0.81), (49, 0.92), (53.5, 1.02), (59, 1.04),
              (60.9, 0.68), (64, 0.61), (66, 0.64), (68, 0.95),
              (70, 1.1), (74.8, 1.18), (76, 0.96), (77.4, 0.68), (77.88, 0.31), (78.018, 0.93), (80, 0.6)]
    # fmt: on
    at, strength = zip(*swells, strict=True)
    return result * np.interp(clock(seconds), at, strength).astype(np.float32)[:, None]
