# Synthesizes the sounds of bunny hopping (addons/bunnyhop; the Godot version uses the same files). No samples: decaying
# sine partials and filtered noise only, so the sounds are the project's own work (CC0). Metastruct's addon plays Valve's
# ricochets and a barrel there, which are not ours to copy.
# usage: python -I tools/gen_bhop_sounds.py <out dir>      (needs numpy and ffmpeg)
#   hop1-3  a short ricochet: a metallic ping whose pitch slides away
#   thud    a hollow plastic knock
import os
import subprocess
import sys
import tempfile
import wave

import numpy as np

RATE = 44100


def ping(f0, f1, seconds, seed):
    x = np.arange(int(RATE * seconds)) / RATE
    k = x / seconds
    phase = 2 * np.pi * np.cumsum(f0 * (f1 / f0) ** k) / RATE
    s = sum(a * np.sin(phase * m) * np.exp(-x * d) for m, a, d in ((1, 1, 9), (1.51, 0.5, 13), (2.76, 0.3, 20)))
    s *= 1 + 0.35 * np.sin(2 * np.pi * 31 * x)
    n = np.random.default_rng(seed).standard_normal(len(x))
    return s + np.diff(n, prepend=0) * 0.5 * np.exp(-x * 160)


def thud():
    x = np.arange(int(RATE * 0.28)) / RATE
    s = np.sin(2 * np.pi * (150 * x - 120 * x * x)) * np.exp(-x * 22) + 0.4 * np.sin(2 * np.pi * 410 * x) * np.exp(-x * 45)
    n = np.random.default_rng(5).standard_normal(len(x))
    return s + np.convolve(n, np.ones(40) / 40, 'same') * 1.5 * np.exp(-x * 60)


def write(path, s, peak):
    s = s / np.max(np.abs(s)) * peak
    s[-400:] *= np.linspace(1, 0, 400)
    with tempfile.TemporaryDirectory() as d:
        with wave.open(d + '/s.wav', 'wb') as f:
            f.setnchannels(1)
            f.setsampwidth(2)
            f.setframerate(RATE)
            f.writeframes((s * 32767).astype('<i2').tobytes())
        subprocess.run(['ffmpeg', '-loglevel', 'error', '-y', '-i', d + '/s.wav', '-c:a', 'libvorbis', '-q:a', '5', path], check=True)


out = sys.argv[1]
os.makedirs(out, exist_ok=True)
for i, (a, b, d) in enumerate(((2100, 900, 0.42), (2600, 1300, 0.36), (1700, 2500, 0.38)), 1):
    write(os.path.join(out, 'hop%d.ogg' % i), ping(a, b, d, i), 0.5)
write(os.path.join(out, 'thud.ogg'), thud(), 0.6)
