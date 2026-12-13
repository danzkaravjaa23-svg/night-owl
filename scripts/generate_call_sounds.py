#!/usr/bin/env python3
"""Generate Night Owl's two small synthesized call and chat sounds.

  assets/sounds/night_owl_pop.wav       a chat message arrived while the app
                                        is open: one soft crystal note (D6),
                                        about 0.3 s, quieter than the chime.
  assets/sounds/night_owl_ringback.wav  what the caller hears while the other
                                        phone rings: the chime's two notes
                                        (A5 -> D6) held longer, then a pause;
                                        the 3.2 s file is played in a loop.

Original sounds, no samples, same bell colour and notes as the notification
chime (scripts/generate_notification_chime.py), so the app sounds like one
family. 44.1 kHz mono 16-bit PCM WAV. Re-run to regenerate; deterministic.
"""
import math
from pathlib import Path
import struct
import wave

from generate_notification_chime import BELL, RATE

SOUNDS = Path(__file__).resolve().parents[1] / 'assets/sounds'
A5, D6 = 880.00, 1174.66


def bell(t, freq, sustain=1.0, attack=0.006):
    """One bell note at local time [t]; [sustain] stretches every decay."""
    if t < 0:
        return 0.0
    env = min(1.0, t / attack)
    return sum(amp * env * math.exp(-t / (decay * sustain)) * math.sin(2 * math.pi * freq * ratio * t)
               for ratio, amp, decay in BELL)


def pop(t):
    return bell(t, D6, sustain=0.45) + 0.25 * bell(t, D6 / 2, sustain=0.45)


def ringback(t):
    return 0.85 * bell(t, A5, sustain=2.2, attack=0.012) + bell(t - 0.42, D6, sustain=2.2, attack=0.012)


def write(name, voice, duration, peak):
    frames = [voice(i / RATE) for i in range(int(RATE * duration))]
    fade = int(0.04 * RATE)  # ends exactly at silence (no click, clean loop)
    for i in range(fade):
        frames[-1 - i] *= i / fade
    scale = peak / max(abs(v) for v in frames)
    SOUNDS.mkdir(parents=True, exist_ok=True)
    with wave.open(str(SOUNDS / name), 'wb') as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes(b''.join(struct.pack('<h', int(round(v * scale * 32767))) for v in frames))
    print(f'assets/sounds/{name}', len(frames), 'frames')


def main():
    write('night_owl_pop.wav', pop, 0.30, 0.32)  # about -10 dBFS
    write('night_owl_ringback.wav', ringback, 3.2, 0.30)


if __name__ == '__main__':
    main()
