#!/usr/bin/env python3
"""Generate Night Owl's in-app notification chime (assets/sounds/night_owl_chime.wav).

An original, synthesized sound (no samples): two soft "crystal" bell notes
rising a perfect fourth (A5 -> D6), echoing the disco-crystal owl mark, over a
very quiet low "hoo" (A4) for warmth. Short (~0.75 s), gentle attack, smooth
exponential decay, peak about -7 dBFS, 44.1 kHz mono 16-bit PCM WAV, which
iOS System Sound Services plays directly.

Re-run to regenerate; output is deterministic.
"""
import math
from pathlib import Path
import struct
import wave

RATE = 44100
DURATION = 0.75
PEAK = 0.45  # about -7 dBFS
OUT = Path(__file__).resolve().parents[1] / 'assets/sounds/night_owl_chime.wav'

# Inharmonic partials give a glass/bell colour: (ratio, relative amplitude, decay seconds)
BELL = [(1.0, 1.0, 0.30), (2.01, 0.32, 0.16), (3.02, 0.12, 0.09), (4.18, 0.05, 0.05)]
NOTES = [(0.000, 880.00, 0.85), (0.115, 1174.66, 1.0)]  # (start s, Hz, gain)


def envelope(t, attack=0.006):
    return min(1.0, t / attack) if t >= 0 else 0.0


def sample(t):
    value = 0.0
    for start, freq, gain in NOTES:
        local = t - start
        if local < 0:
            continue
        env = envelope(local)
        for ratio, amp, decay in BELL:
            value += gain * amp * env * math.exp(-local / decay) * math.sin(2 * math.pi * freq * ratio * local)
    # Quiet low "hoo": slow attack and release so it reads as warmth, not a tone.
    hoo_env = min(1.0, t / 0.08) * math.exp(-t / 0.28)
    value += 0.18 * hoo_env * math.sin(2 * math.pi * 440.0 * t + 0.3 * math.sin(2 * math.pi * 5 * t))
    # Final fade so the file ends exactly at silence (no click).
    tail = DURATION - t
    if tail < 0.06:
        value *= max(0.0, tail / 0.06)
    return value


def main():
    frames = [sample(i / RATE) for i in range(int(RATE * DURATION))]
    scale = PEAK / max(abs(v) for v in frames)
    OUT.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(OUT), 'wb') as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes(b''.join(struct.pack('<h', int(round(v * scale * 32767))) for v in frames))
    print(OUT.relative_to(OUT.parents[2]), len(frames), 'frames')


if __name__ == '__main__':
    main()
