# Synthesizes the weapon sounds the base_weapons addon does not have a sampled source for (the
# shotgun's blast and pump). No samples: everything is made from noise bursts and sine sweeps here,
# so the sounds are the project's own work (CC0). Same recipe as gen_ui_sounds.py.
# usage: python -I tools/gen_weap_sounds.py <out dir>   (writes .ogg via ffmpeg, then drops the .wav)
import os
import subprocess
import sys

import numpy as np

RATE = 44100


def t(seconds):
    return np.arange(int(RATE * seconds)) / RATE


def env(n, attack=0.002, decay=0.05):
    x = np.arange(n) / RATE
    a = np.clip(x / attack, 0, 1)
    return a * np.exp(-x / decay)


def tone(freq, seconds, decay, partials=((1, 1.0),), attack=0.002):
    x = t(seconds)
    if callable(freq):
        phase = 2 * np.pi * np.cumsum(freq(x)) / RATE
    else:
        phase = 2 * np.pi * freq * x
    s = sum(amp * np.sin(phase * k) for k, amp in partials)
    return s * env(len(x), attack, decay)


def noise(seconds, decay, lowpass=0.3, seed=1, attack=0.001):
    rng = np.random.default_rng(seed)
    n = rng.standard_normal(int(RATE * seconds))
    out = np.zeros_like(n)
    acc = 0.0
    for i, v in enumerate(n):  # one-pole low-pass
        acc += lowpass * (v - acc)
        out[i] = acc
    return out * env(len(n), attack, decay)


def cat(*parts, gap=0.0):
    pad = np.zeros(int(RATE * gap))
    out = []
    for i, p in enumerate(parts):
        if i:
            out.append(pad)
        out.append(p)
    return np.concatenate(out)


def mix(*parts):
    n = max(len(p) for p in parts)
    out = np.zeros(n)
    for p in parts:
        out[:len(p)] += p
    return out


SOUNDS = {
    # pump-action blast: bright crack on top, muffled low-passed body under it, sub thump at the bottom
    'shotgun_shot': lambda: mix(
        noise(0.09, 0.014, 0.85, seed=11) * 0.9,
        noise(0.55, 0.15, 0.10, seed=12) * 1.0,
        tone(lambda x: 150 * np.exp(-x * 18) + 42, 0.4, 0.11) * 0.8,
    ),
    # a snowball leaving the hand: a soft filtered-noise swoosh, swelling then falling away
    'snow_throw': lambda: noise(0.2, 0.09, 0.12, seed=31, attack=0.06) * np.linspace(0.5, 1, int(RATE * 0.2)),
    # a splat: a muffled poof of noise over a small sub thump
    'snow_splat': lambda: mix(noise(0.3, 0.07, 0.1, seed=32), tone(lambda x: 120 * np.exp(-x * 25) + 50, 0.14, 0.05) * 0.5),
    # pump cycle: two mechanical clacks (wood on steel), the second a little lower and longer
    'shotgun_pump': lambda: mix(
        cat(noise(0.05, 0.010, 0.5, seed=21) * tone(420, 0.05, 0.016, ((1, 1), (2.4, 0.4))),
            gap=0.0),
        cat(np.zeros(int(RATE * 0.14)),
            noise(0.06, 0.013, 0.4, seed=22) * tone(330, 0.06, 0.02, ((1, 1), (1.9, 0.35))), gap=0.0),
    ),
}


def write(path, samples, peak=0.6):
    samples = samples / max(1e-9, np.abs(samples).max()) * peak
    fade = min(len(samples), int(RATE * 0.005))  # no click at the end
    samples[-fade:] *= np.linspace(1, 0, fade)
    data = (samples * 32767).astype('<i2').tobytes()
    import wave
    with wave.open(path, 'wb') as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(data)


def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for name, make in SOUNDS.items():
        wav = os.path.join(out, name + '.wav')
        write(wav, make(), peak=0.85 if name.endswith('shot') else 0.7)
        subprocess.run(['ffmpeg', '-loglevel', 'error', '-y', '-i', wav, '-c:a', 'libvorbis', '-q:a', '5',
                        os.path.join(out, name + '.ogg')], check=True)
        os.remove(wav)
        print('wrote', name + '.ogg')


if __name__ == '__main__':
    main()