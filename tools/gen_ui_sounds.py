# Synthesizes mesta's small UI sounds (menu clicks, notifications, undo). No samples: everything is made from sine
# waves and noise here, so the sounds are the project's own work (CC0).
# usage: python -I tools/gen_ui_sounds.py <out dir> [--ogg]   (--ogg: also encode .ogg with ffmpeg, then drop the .wav)
# Each name is one candidate; game/addons/notify/assets/sounds/ holds the ones in use (copied from here).
import os
import subprocess
import sys
import wave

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


def noise(seconds, decay, lowpass=0.3, seed=1):
    rng = np.random.default_rng(seed)
    n = rng.standard_normal(int(RATE * seconds))
    out = np.zeros_like(n)
    acc = 0.0
    for i, v in enumerate(n):  # one-pole low-pass
        acc += lowpass * (v - acc)
        out[i] = acc
    return out * env(len(n), 0.001, decay)


def cat(*parts, gap=0.0):
    pad = np.zeros(int(RATE * gap))
    out = []
    for i, p in enumerate(parts):
        if i:
            out.append(pad)
        out.append(p)
    return np.concatenate(out)


def mix(a, b, offset=0.0):
    o = int(RATE * offset)
    n = max(len(a), o + len(b))
    out = np.zeros(n)
    out[:len(a)] += a
    out[o:o + len(b)] += b
    return out


SOUNDS = {
    # menu clicks
    'click_pop': lambda: tone(1400, 0.05, 0.008, ((1, 1), (2, 0.3))),
    'click_tick': lambda: noise(0.03, 0.004, 0.6),
    'click_wood': lambda: tone(700, 0.07, 0.012, ((1, 1), (2.76, 0.5), (5.4, 0.25))),
    'click_soft': lambda: tone(900, 0.06, 0.015, ((1, 1),), attack=0.004),
    # undo
    'undo_down': lambda: cat(tone(880, 0.07, 0.03, ((1, 1), (2, 0.2))), tone(587, 0.12, 0.05, ((1, 1), (2, 0.2))), gap=0.01),
    'undo_rewind': lambda: tone(lambda x: 1400 * np.exp(-x * 14) + 250, 0.16, 0.08, ((1, 1), (2, 0.25))),
    'undo_swoosh': lambda: noise(0.22, 0.07, 0.08, seed=3) * np.linspace(0.4, 1, int(RATE * 0.22)),
    # removed / cleanup
    'remove_pop': lambda: mix(tone(lambda x: 500 * np.exp(-x * 25) + 120, 0.12, 0.04), noise(0.05, 0.01, 0.4, seed=5) * 0.5),
    # notifications
    'notify_chime': lambda: cat(tone(660, 0.1, 0.08, ((1, 1), (2, 0.15), (3, 0.05))),
                                tone(990, 0.3, 0.15, ((1, 1), (2, 0.15), (3, 0.05))), gap=0.0),
    'notify_bell': lambda: tone(1320, 0.6, 0.25, ((1, 1), (2.4, 0.35), (5.95, 0.12))),
    'notify_soft': lambda: tone(784, 0.18, 0.07, ((1, 1), (2, 0.1)), attack=0.008),
    # errors
    'error_buzz': lambda: cat(tone(196, 0.09, 0.2, ((1, 1), (3, 0.33), (5, 0.2))), tone(196, 0.12, 0.2, ((1, 1), (3, 0.33), (5, 0.2))), gap=0.04),
    'error_low': lambda: cat(tone(440, 0.08, 0.05, ((1, 1), (2, 0.3))), tone(311, 0.16, 0.08, ((1, 1), (2, 0.3))), gap=0.01),
}


def write(path, samples, peak=0.6):
    samples = samples / max(1e-9, np.abs(samples).max()) * peak
    fade = min(len(samples), int(RATE * 0.005))  # no click at the end
    samples[-fade:] *= np.linspace(1, 0, fade)
    data = (samples * 32767).astype('<i2').tobytes()
    with wave.open(path, 'wb') as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(data)


def main():
    out = sys.argv[1]
    ogg = '--ogg' in sys.argv
    os.makedirs(out, exist_ok=True)
    for name, make in SOUNDS.items():
        wav = os.path.join(out, name + '.wav')
        write(wav, make())
        if ogg:
            subprocess.run(['ffmpeg', '-loglevel', 'error', '-y', '-i', wav, '-c:a', 'libvorbis', '-q:a', '5',
                            os.path.join(out, name + '.ogg')], check=True)
            os.remove(wav)
        print(name)


main()
