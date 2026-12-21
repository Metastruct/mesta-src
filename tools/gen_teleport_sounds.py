# Synthesizes the teleport whooshes (addons/blink: the blink weapon, aowl's !goto and !bring). No samples: filtered
# noise and sine glides only, so the sounds are the project's own work (CC0).
# usage: python -I tools/gen_teleport_sounds.py <out dir> [--ogg]   (--ogg: also encode .ogg with ffmpeg, then drop
# the .wav). game/addons/blink/assets/sounds/ holds the results.
#   teleport_out  where you leave: a whoosh that sweeps up and away, with a rising shimmer
#   teleport_in   where you arrive: a whoosh that sweeps down into a soft low thump
import os
import subprocess
import sys
import wave

import numpy as np

RATE = 44100


def t(seconds):
    return np.arange(int(RATE * seconds)) / RATE


def sweep_noise(seconds, f0, f1, seed, damping=0.9):
    """white noise through a resonant band-pass (a state-variable filter) whose center glides from f0 to f1 Hz:
    the moving air of a whoosh"""
    rng = np.random.default_rng(seed)
    n = rng.standard_normal(int(RATE * seconds))
    k = np.linspace(0, 1, len(n))
    fc = f0 * (f1 / f0) ** k
    f = 2 * np.sin(np.pi * np.minimum(fc, RATE / 6) / RATE)
    low, band = 0.0, 0.0
    out = np.zeros_like(n)
    for i, v in enumerate(n):
        low += f[i] * band
        high = v - low - damping * band
        band += f[i] * high
        out[i] = band
    return out


def glide(seconds, f0, f1, partials=((1, 1.0), (2, 0.35), (3, 0.15))):
    x = t(seconds)
    k = x / seconds
    f = f0 * (f1 / f0) ** k
    phase = 2 * np.pi * np.cumsum(f) / RATE
    return sum(amp * np.sin(phase * m) for m, amp in partials)


def shape(n, attack, release_power):
    """rise over `attack` seconds, then fall to zero at the end with the given curve"""
    x = np.arange(n) / RATE
    rise = np.clip(x / attack, 0, 1) ** 1.5
    fall = (1 - np.arange(n) / n) ** release_power
    return rise * fall


def teleport_out():
    d = 0.5
    w = sweep_noise(d, 300, 4500, 11)
    g = glide(d, 320, 1300)
    s = w * 1.0 + g * 0.18
    return s * shape(len(s), 0.06, 2.2)


def teleport_in():
    d = 0.55
    w = sweep_noise(d, 4500, 250, 12)
    g = glide(d, 1500, 260)
    s = w * 1.0 + g * 0.16
    s = s * shape(len(s), 0.03, 1.6)
    # the landing: a soft low thump in the last third
    x = t(0.25)
    thump = np.sin(2 * np.pi * (90 - 40 * x / 0.25) * x) * np.exp(-x / 0.06) * 0.8
    o = int(RATE * 0.26)
    s[o:o + len(thump)] += thump[:len(s) - o]
    return s


def write(path, samples, peak=0.7):
    s = samples / max(1e-9, np.max(np.abs(samples))) * peak
    pcm = (np.clip(s, -1, 1) * 32767).astype('<i2')
    with wave.open(path, 'wb') as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(RATE)
        f.writeframes(pcm.tobytes())


def main():
    out = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith('--') else 'teleport_sounds'
    ogg = '--ogg' in sys.argv
    os.makedirs(out, exist_ok=True)
    for name, fn in (('teleport_out', teleport_out), ('teleport_in', teleport_in)):
        wav = os.path.join(out, name + '.wav')
        write(wav, fn())
        if ogg:
            subprocess.run(['ffmpeg', '-loglevel', 'error', '-y', '-i', wav, '-c:a', 'libvorbis', '-q:a', '5',
                            os.path.join(out, name + '.ogg')], check=True)
            os.remove(wav)
        print(name)


if __name__ == '__main__':
    main()
