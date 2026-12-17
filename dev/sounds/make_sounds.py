"""Synthesizes the sound effects and the song that ship with Lua-OS
(rootfs/usr/share/sounds, the game's Sounds folder on the dev computer). Everything is generated from
scratch (oscillators, noise, envelopes), so nothing in it is anyone else's.

    python3 dev/sounds/make_sounds.py              # every sound
    python3 dev/sounds/make_sounds.py alarm click  # just these

Needs ffmpeg (brew install ffmpeg) to turn the WAVs into Ogg Vorbis, the
only format a Speaker Pole plays. Plain Python otherwise. After changing
sounds, raise BUILD_ID in rootfs/etc/os-release so other computers get them
with luaos-update.

To add a sound: write a function that returns samples (see the ones below),
add it to `makers` at the bottom and to LOUDNESS, and run the script."""
import math
import os
import random
import subprocess
import sys
import tempfile
import wave
from array import array

RATE = 44100
HERE = os.path.dirname(os.path.abspath(__file__))
SOUNDS = os.path.join(HERE, "..", "..", "rootfs", "usr", "share", "sounds")
OUT = tempfile.mkdtemp(prefix="luaos-sounds-")
random.seed(28)


def buf(seconds):
    return array("f", bytes(4 * int(seconds * RATE)))


def mix(dst, src, at=0.0, gain=1.0):
    start = int(at * RATE)
    n = min(len(src), len(dst) - start)
    for i in range(n):
        dst[start + i] += src[i] * gain


def env(n, attack, decay, sustain, release, hold=None):
    """ADSR envelope, n samples long; release happens at the end."""
    a, d, r = int(attack * RATE), int(decay * RATE), int(release * RATE)
    out = array("f", bytes(4 * n))
    rel_start = n - r if hold is None else min(n, int(hold * RATE))
    for i in range(n):
        if i < a:
            v = i / max(1, a)
        elif i < a + d:
            v = 1 - (1 - sustain) * (i - a) / max(1, d)
        else:
            v = sustain
        if i >= rel_start:
            v *= max(0.0, 1 - (i - rel_start) / max(1, r))
        out[i] = v
    return out


def osc(freq, seconds, shape="sine", duty=0.5, vibrato=0.0, vib_rate=5.5):
    """An oscillator. freq may be a number or a function of time (s)."""
    n = int(seconds * RATE)
    out = array("f", bytes(4 * n))
    phase = 0.0
    f_of = freq if callable(freq) else (lambda t, f=freq: f)
    for i in range(n):
        t = i / RATE
        f = f_of(t)
        if vibrato:
            f *= 1 + vibrato * math.sin(2 * math.pi * vib_rate * t)
        phase = (phase + f / RATE) % 1.0
        if shape == "sine":
            v = math.sin(2 * math.pi * phase)
        elif shape == "square":
            v = 1.0 if phase < duty else -1.0
        elif shape == "saw":
            v = 2 * phase - 1
        elif shape == "tri":
            v = 4 * abs(phase - 0.5) - 1
        else:
            raise ValueError(shape)
        out[i] = v
    return out


def noise(seconds):
    return array("f", (random.uniform(-1, 1) for _ in range(int(seconds * RATE))))


def lowpass(x, cutoff):
    a = 1 - math.exp(-2 * math.pi * cutoff / RATE)
    y, out = 0.0, array("f", bytes(4 * len(x)))
    for i, v in enumerate(x):
        y += a * (v - y)
        out[i] = y
    return out


def highpass(x, cutoff):
    low = lowpass(x, cutoff)
    return array("f", (v - l for v, l in zip(x, low)))


def shaped(x, e, gain=1.0):
    return array("f", (v * w * gain for v, w in zip(x, e)))


def note(freq, seconds, shape="square", duty=0.5, a=0.005, d=0.08, s=0.6, r=0.06, gain=1.0, vibrato=0.0, cutoff=None):
    x = osc(freq, seconds, shape, duty, vibrato)
    if cutoff:
        x = lowpass(x, cutoff)
    return shaped(x, env(len(x), a, d, s, r), gain)


def bell(freq, seconds, gain=1.0):
    """A soft FM bell: a sine whose pitch wobbles at 3.5x, fading out."""
    n = int(seconds * RATE)
    out = array("f", bytes(4 * n))
    for i in range(n):
        t = i / RATE
        index = 2.2 * math.exp(-t * 6)
        mod = math.sin(2 * math.pi * freq * 3.5 * t) * index
        v = math.sin(2 * math.pi * freq * t + mod)
        out[i] = v * math.exp(-t * 3.2) * min(1, t / 0.003) * gain
    return out


def finish(x, peak=0.89):
    """Soft-clips, fades the ends, and normalizes to `peak`."""
    y = array("f", (math.tanh(v * 1.2) for v in x))
    fade = int(0.004 * RATE)
    for i in range(min(fade, len(y))):
        y[i] *= i / fade
        y[-1 - i] *= i / fade
    top = max(1e-9, max(abs(v) for v in y))
    return array("f", (v / top * peak for v in y))


# Loudness of each sound (RMS, dB below full scale): warnings louder, the
# ambience and the song quieter, so none of them startles next to another.
LOUDNESS = {"alarm": -11, "klaxon": -11, "warning": -12, "error": -12, "success": -14, "notify": -15,
            "power-up": -14, "power-down": -14, "startup": -13, "click": -14, "conveyor": -17,
            "assembly-line": -15}


def save(name, x):
    x = finish(x)
    rms = math.sqrt(sum(v * v for v in x) / len(x))
    gain = 10 ** (LOUDNESS.get(name, -14) / 20) / max(rms, 1e-9)
    x = array("f", (max(-0.89, min(0.89, math.tanh(v * gain * 1.1) / 1.1 * 1.0)) for v in x))
    pcm = array("h", (int(max(-1, min(1, v)) * 32767) for v in x))
    with wave.open(os.path.join(OUT, name + ".wav"), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(pcm.tobytes())
    # Vorbis quality: the song lower, so it crosses the network quicker.
    quality = "2" if name == "assembly-line" else "4"
    target = os.path.join(SOUNDS, name + ".ogg")
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", os.path.join(OUT, name + ".wav"),
                    "-c:a", "vorbis", "-strict", "-2", "-ac", "2", "-q:a", quality, target], check=True)
    print(f"{name}.ogg: {len(x) / RATE:.2f} s, {os.path.getsize(target) // 1024} KiB")


def hz(name):
    """'A4' -> 440.0; also 'C#5', 'Bb3'."""
    names = {"C": -9, "D": -7, "E": -5, "F": -4, "G": -2, "A": 0, "B": 2}
    semis = names[name[0]]
    rest = name[1:]
    if rest[0] == "#":
        semis, rest = semis + 1, rest[1:]
    elif rest[0] == "b":
        semis, rest = semis - 1, rest[1:]
    return 440.0 * 2 ** ((semis + 12 * (int(rest) - 4)) / 12)


# ---------------------------------------------------------------------------
# Sound effects

def alarm():
    """A wailing siren: two slow sweeps up and down."""
    seconds = 3.2
    f = lambda t: 650 + 550 * (0.5 - 0.5 * math.cos(2 * math.pi * t / 1.6))
    x = osc(f, seconds, "square", 0.5)
    x2 = osc(lambda t: f(t) * 1.006, seconds, "square", 0.5)
    x = lowpass(array("f", (a + b for a, b in zip(x, x2))), 2500)
    return shaped(x, env(len(x), 0.05, 0, 1, 0.15))


def klaxon():
    """Three harsh horn blasts that bend up, like an old factory klaxon."""
    out = buf(2.6)
    for k in range(3):
        blast = 0.6
        f = lambda t: 180 + 140 * min(1, t / 0.18)
        x = osc(f, blast, "saw")
        x2 = osc(lambda t: f(t) * 1.5, blast, "saw")
        x = lowpass(array("f", (a + 0.6 * b for a, b in zip(x, x2))), 1800)
        mix(out, shaped(x, env(len(x), 0.02, 0.1, 0.85, 0.08)), k * 0.85)
    return out


def warning():
    """A two-tone hi-lo beep, twice."""
    out = buf(1.7)
    for k, f in enumerate([988, 740, 988, 740]):
        mix(out, note(f, 0.36, "square", 0.25, a=0.004, d=0.05, s=0.8, r=0.03, cutoff=4000), k * 0.42)
    return out


def error():
    """Two low buzzes, the second lower: something failed."""
    out = buf(0.75)
    mix(out, note(196, 0.22, "square", 0.5, d=0.05, s=0.8, r=0.03, cutoff=1500))
    mix(out, note(147, 0.42, "square", 0.5, d=0.1, s=0.7, r=0.12, cutoff=1500), 0.27)
    return out


def success():
    """A quick rising arpeggio that rings out: done."""
    out = buf(1.4)
    for k, name in enumerate(["C5", "E5", "G5", "C6"]):
        mix(out, bell(hz(name), 1.4 - k * 0.08, gain=0.8), k * 0.08)
    return out


def notify():
    """A soft two-note ding."""
    out = buf(1.3)
    mix(out, bell(hz("E6"), 1.0, 0.7))
    mix(out, bell(hz("B5"), 1.1, 0.8), 0.16)
    return out


def power(up):
    """A turbine spinning up (or down) over a mains hum."""
    seconds = 2.4
    def f(t):
        p = t / seconds
        p = p * p * (3 - 2 * p)
        return 60 + 840 * (p if up else 1 - p)
    whine = osc(f, seconds, "saw")
    whine = lowpass(whine, 3000)
    hum = osc(lambda t: 50, seconds, "tri")
    n = len(whine)
    x = array("f", bytes(4 * n))
    for i in range(n):
        t = i / RATE
        level = (t / seconds) if up else (1 - t / seconds)
        x[i] = whine[i] * 0.5 * (0.2 + 0.8 * level) + hum[i] * 0.5 * (0.4 + 0.6 * level)
    return shaped(x, env(n, 0.03, 0, 1, 0.25))


def startup():
    """A short bright jingle for a computer or machine starting."""
    out = buf(2.6)
    steps = [("G4", 0.0), ("C5", 0.12), ("E5", 0.24), ("G5", 0.36)]
    for name, at in steps:
        mix(out, note(hz(name), 0.3, "square", 0.25, d=0.1, s=0.4, r=0.1, gain=0.5, cutoff=5000), at)
    for name in ["C5", "E5", "G5", "C6"]:
        mix(out, note(hz(name), 1.9, "square", 0.125, a=0.01, d=0.5, s=0.35, r=0.9, gain=0.35, vibrato=0.004,
                      cutoff=4000), 0.5)
    mix(out, note(hz("C3"), 1.9, "tri", a=0.01, d=0.4, s=0.6, r=0.9, gain=0.9), 0.5)
    return out


def click():
    """A short mechanical clunk, for a switch or a button."""
    out = buf(0.18)
    thump = osc(lambda t: 140 * math.exp(-t * 30) + 60, 0.12, "sine")
    mix(out, shaped(thump, env(len(thump), 0.001, 0.1, 0, 0.01)), gain=0.9)
    tick = highpass(noise(0.03), 2500)
    mix(out, shaped(tick, env(len(tick), 0.0005, 0.02, 0, 0.005)), gain=0.8)
    return out


def conveyor():
    """Four seconds of conveyor belt: a rumble with a steady clack."""
    seconds = 4.0
    out = buf(seconds)
    rumble = lowpass(lowpass(noise(seconds), 180), 180)
    mix(out, rumble, gain=3.0)
    mix(out, osc(lambda t: 55, seconds, "tri"), gain=0.12)
    t = 0.0
    while t < seconds - 0.1:
        clack = highpass(noise(0.05), 1200)
        mix(out, shaped(clack, env(len(clack), 0.001, 0.04, 0, 0.005)), t, 0.45)
        thud = osc(lambda u: 110, 0.06, "sine")
        mix(out, shaped(thud, env(len(thud), 0.001, 0.05, 0, 0.005)), t, 0.35)
        t += 0.25
    return out


# ---------------------------------------------------------------------------
# A song: "Assembly Line", an original chiptune in A minor at 120 BPM.

BPM = 120
BEAT = 60 / BPM
BAR = 4 * BEAT
CHORDS = {  # chord tones for the arpeggio, and the bass root
    "Am": (["A4", "C5", "E5"], "A2"),
    "F": (["F4", "A4", "C5"], "F2"),
    "C": (["E4", "G4", "C5"], "C3"),
    "G": (["D4", "G4", "B4"], "G2"),
}
LOOP = ["Am", "F", "C", "G"]

# Melody: (note or None for a rest, length in eighths), one list per bar.
A1 = [[("A4", 2), ("C5", 1), ("E5", 1), ("D5", 2), ("C5", 2)],
      [("A4", 3), ("G4", 1), ("F4", 2), ("A4", 2)],
      [("G4", 1), ("A4", 1), ("C5", 2), ("E5", 2), ("D5", 1), ("C5", 1)],
      [("D5", 6), ("B4", 2)]]
A2 = A1[:3] + [[("D5", 2), ("B4", 2), ("G4", 4)]]
B1 = [[("E5", 2), ("E5", 1), ("D5", 1), ("C5", 2), ("E5", 2)],
      [("F5", 3), ("E5", 1), ("C5", 4)],
      [("G5", 2), ("E5", 2), ("C5", 2), ("E5", 2)],
      [("D5", 2), ("G5", 2), ("F5", 2), ("D5", 2)]]
B2 = [[("E5", 2), ("A5", 2), ("G5", 1), ("E5", 1), ("C5", 2)],
      [("F5", 2), ("A5", 2), ("G5", 2), ("F5", 2)],
      [("E5", 3), ("D5", 1), ("C5", 2), ("G4", 2)],
      [("B4", 2), ("D5", 2), ("G5", 4)]]
INTRO = [[(None, 8)]] * 4
SECTIONS = INTRO + A1 + A2 + B1 + B2


def kick():
    x = osc(lambda t: 50 + 110 * math.exp(-t * 35), 0.18, "sine")
    return shaped(x, env(len(x), 0.001, 0.17, 0, 0.01))


def snare():
    x = highpass(noise(0.14), 900)
    tone = osc(lambda t: 185, 0.14, "tri")
    y = array("f", (a * 0.8 + b * 0.4 for a, b in zip(x, tone)))
    return shaped(y, env(len(y), 0.001, 0.13, 0, 0.01))


def hat():
    x = highpass(noise(0.04), 6000)
    return shaped(x, env(len(x), 0.0005, 0.035, 0, 0.004))


def song():
    bars = len(SECTIONS)
    out = buf(bars * BAR + 3.0)
    K, S, H = kick(), snare(), hat()
    for b in range(bars):
        start = b * BAR
        tones, root = CHORDS[LOOP[b % 4]]
        # Bass: eighth notes, root and octave.
        for e in range(8):
            f = hz(root) * (2 if e % 2 else 1)
            mix(out, note(f, BEAT / 2 * 0.9, "tri", a=0.003, d=0.05, s=0.8, r=0.02, gain=0.55), start + e * BEAT / 2)
        # Arpeggio: sixteenths of the chord, quiet and thin.
        for s in range(16):
            name = tones[[0, 1, 2, 1][s % 4]]
            mix(out, note(hz(name) * 2, BEAT / 4 * 0.8, "square", 0.125, a=0.002, d=0.04, s=0.3, r=0.02,
                          gain=0.10, cutoff=5000), start + s * BEAT / 4)
        # Drums from bar 3: kick on 1 and 3, snare on 2 and 4, hats on eighths.
        if b >= 2:
            for beat in range(4):
                mix(out, K if beat % 2 == 0 else S, start + beat * BEAT, 0.8 if beat % 2 == 0 else 0.45)
            for e in range(8):
                mix(out, H, start + e * BEAT / 2, 0.22 if e % 2 else 0.12)
        # Melody.
        t = start
        for name, eighths in SECTIONS[b]:
            length = eighths * BEAT / 2
            if name:
                mix(out, note(hz(name), length * 0.92, "square", 0.5, a=0.006, d=0.1, s=0.55, r=0.05,
                              gain=0.30, vibrato=0.006 if eighths >= 3 else 0.0, cutoff=3500), t)
            t += length
    # Ending: an A minor chord that rings out, over one last kick.
    end = bars * BAR
    mix(out, K, end, 0.8)
    mix(out, note(hz("A2"), 2.6, "tri", a=0.005, d=0.6, s=0.5, r=1.4, gain=0.6), end)
    for name in ["A4", "C5", "E5", "A5"]:
        mix(out, note(hz(name), 2.6, "square", 0.25, a=0.01, d=0.6, s=0.35, r=1.4, gain=0.16, vibrato=0.005,
                      cutoff=3000), end)
    return out


if __name__ == "__main__":
    which = sys.argv[1:] or ["alarm", "klaxon", "warning", "error", "success", "notify", "power-up", "power-down",
                             "startup", "click", "conveyor", "assembly-line"]
    makers = {"alarm": alarm, "klaxon": klaxon, "warning": warning, "error": error, "success": success,
              "notify": notify, "power-up": lambda: power(True), "power-down": lambda: power(False),
              "startup": startup, "click": click, "conveyor": conveyor, "assembly-line": song}
    for name in which:
        save(name, makers[name]())
