#!/usr/bin/env python3
"""Generate Night Owl's original story music loops (assets/music/*.m4a).

Every sound is synthesized here from sine/noise oscillators: no samples, no
third-party recordings, so Night Owl owns the result outright (see
docs/app-store/MEDIA_RIGHTS.md). Each track is a whole number of bars so it
loops seamlessly in the story viewer. Output is deterministic (fixed seed).

Requires macOS `afconvert` to encode AAC (.m4a); the intermediate WAVs go to
a temporary folder that is removed afterwards.
"""
import math
from pathlib import Path
import random
import struct
import subprocess
import sys
import tempfile
import wave

RATE = 32000
ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'assets/music'


def midi(note):
    return 440.0 * 2 ** ((note - 69) / 12)


class Track:
    def __init__(self, bpm, bars, beats_per_bar=4):
        self.bpm = bpm
        self.beat = 60.0 / bpm
        self.length = bars * beats_per_bar * self.beat
        self.buf = [0.0] * int(self.length * RATE)
        self.rng = random.Random(7)

    def at(self, beat):
        return beat * self.beat

    def add(self, start, samples, gain=1.0):
        """Mix samples in, wrapping past the end so the loop seam stays smooth."""
        n = len(self.buf)
        i0 = int(start * RATE)
        for i, value in enumerate(samples):
            self.buf[(i0 + i) % n] += value * gain

    # ── instruments ─────────────────────────────────────────────────────────
    def epiano(self, start, notes, dur, gain=0.18):
        length = int((dur + 0.6) * RATE)
        out = [0.0] * length
        for note in notes:
            f = midi(note)
            for i in range(length):
                t = i / RATE
                env = min(1.0, t / 0.004) * math.exp(-t / (0.35 + dur * 0.4))
                trem = 1.0 + 0.12 * math.sin(2 * math.pi * 4.5 * t)
                out[i] += env * trem * (math.sin(2 * math.pi * f * t)
                                        + 0.25 * math.sin(2 * math.pi * 2 * f * t) * math.exp(-t / 0.08))
        self.add(start, out, gain / max(1, len(notes)) ** 0.5)

    def pad(self, start, notes, dur, gain=0.12, bright=6):
        length = int((dur + 1.2) * RATE)
        out = [0.0] * length
        for note in notes:
            f = midi(note)
            for detune in (-0.12, 0.0, 0.12):
                fd = f * 2 ** (detune / 12)
                phase = self.rng.random() * 2 * math.pi
                for i in range(length):
                    t = i / RATE
                    env = min(1.0, t / 0.6) * (1.0 if t < dur else math.exp(-(t - dur) / 0.4))
                    s = 0.0
                    for h in range(1, bright + 1):  # soft saw (band-limited)
                        s += math.sin(2 * math.pi * fd * h * t + phase * h) / h
                    out[i] += env * s * 0.35
        self.add(start, out, gain / max(1, len(notes)) ** 0.5)

    def bass(self, start, note, dur, gain=0.32):
        f = midi(note)
        length = int((dur + 0.05) * RATE)
        out = []
        for i in range(length):
            t = i / RATE
            env = min(1.0, t / 0.005) * math.exp(-t / max(0.12, dur * 0.7))
            if t > dur:
                env *= max(0.0, 1 - (t - dur) / 0.05)
            s = math.sin(2 * math.pi * f * t) + 0.3 * math.sin(2 * math.pi * 2 * f * t)
            out.append(env * math.tanh(1.4 * s))
        self.add(start, out, gain)

    def pluck(self, start, note, dur, gain=0.12):
        f = midi(note)
        length = int((dur + 0.15) * RATE)
        out = []
        for i in range(length):
            t = i / RATE
            env = min(1.0, t / 0.002) * math.exp(-t / 0.11)
            s = (math.sin(2 * math.pi * f * t) + math.sin(2 * math.pi * 3 * f * t) / 3
                 + math.sin(2 * math.pi * 5 * f * t) / 6)
            out.append(env * s)
        self.add(start, out, gain)

    def bell(self, start, note, gain=0.07):
        f = midi(note)
        length = int(2.5 * RATE)
        out = []
        for i in range(length):
            t = i / RATE
            env = min(1.0, t / 0.003) * math.exp(-t / 0.9)
            out.append(env * (math.sin(2 * math.pi * f * t) + 0.4 * math.sin(2 * math.pi * 2.76 * f * t)
                              * math.exp(-t / 0.3)))
        self.add(start, out, gain)

    def kick(self, start, gain=0.55):
        length = int(0.35 * RATE)
        out = []
        phase = 0.0
        for i in range(length):
            t = i / RATE
            f = 45 + 85 * math.exp(-t / 0.035)
            phase += 2 * math.pi * f / RATE
            out.append(math.sin(phase) * math.exp(-t / 0.12))
        self.add(start, out, gain)

    def snare(self, start, gain=0.22, tail=0.16):
        length = int((tail + 0.05) * RATE)
        out = []
        prev = 0.0
        for i in range(length):
            t = i / RATE
            noise = self.rng.uniform(-1, 1)
            hp = noise - prev  # crude high-pass: brighter, less boomy
            prev = noise
            tone = math.sin(2 * math.pi * 190 * t) * math.exp(-t / 0.03)
            out.append((0.7 * hp * math.exp(-t / tail) + 0.4 * tone))
        self.add(start, out, gain)

    def hat(self, start, gain=0.06, open_=False):
        length = int((0.25 if open_ else 0.05) * RATE)
        out = []
        prev = 0.0
        for i in range(length):
            t = i / RATE
            noise = self.rng.uniform(-1, 1)
            out.append((noise - prev) * math.exp(-t / (0.09 if open_ else 0.015)))
            prev = noise
        self.add(start, out, gain)

    def crackle(self, gain=0.02):
        n = len(self.buf)
        for _ in range(int(self.length * 9)):
            i = self.rng.randrange(n)
            self.buf[i] += self.rng.uniform(-1, 1) * gain * 3
        for i in range(0, n):
            self.buf[i] += self.rng.uniform(-1, 1) * gain * 0.08

    # ── output ──────────────────────────────────────────────────────────────
    def write(self, path):
        peak = max(abs(v) for v in self.buf) or 1.0
        scale = 0.7 / peak
        with wave.open(str(path), 'wb') as out:
            out.setnchannels(1)
            out.setsampwidth(2)
            out.setframerate(RATE)
            out.writeframes(b''.join(
                struct.pack('<h', int(32767 * math.tanh(v * scale * 1.1) / math.tanh(1.1)))
                for v in self.buf))


def night_street():
    """Lo-fi, 80 bpm, swung: Am9 – Fmaj7 – Cmaj7 – Em7."""
    tr = Track(80, 8)
    chords = [[57, 60, 64, 67, 71], [53, 57, 60, 64], [48, 55, 59, 64], [52, 55, 59, 62]]
    roots = [45, 41, 48, 40]
    for bar in range(8):
        c = bar % 4
        b0 = bar * 4
        tr.epiano(tr.at(b0), chords[c], tr.beat * 1.8)
        tr.epiano(tr.at(b0 + 2.66), chords[c][1:], tr.beat * 1.2, gain=0.12)
        tr.bass(tr.at(b0), roots[c], tr.beat * 1.5)
        tr.bass(tr.at(b0 + 2.66), roots[c] + 7, tr.beat * 0.8, gain=0.22)
        for k in (0, 2.66):
            tr.kick(tr.at(b0 + k), gain=0.45)
        for s in (1, 3):
            tr.snare(tr.at(b0 + s), gain=0.16)
        for e in range(8):
            swing = 0.16 if e % 2 else 0.0
            tr.hat(tr.at(b0 + e * 0.5 + swing), gain=0.035)
    tr.crackle()
    return tr


def neon_line():
    """Synthwave, 100 bpm: Am – F – C – G with a 16th-note arpeggio."""
    tr = Track(100, 8)
    chords = [[57, 60, 64], [53, 57, 60], [48, 52, 55], [55, 59, 62]]
    roots = [33, 29, 36, 31]
    for bar in range(8):
        c = bar % 4
        b0 = bar * 4
        tr.pad(tr.at(b0), [n + 12 for n in chords[c]], tr.beat * 4, gain=0.10)
        for step in range(16):
            note = chords[c][step % 3] + 12 * (1 + (step // 3) % 2)
            tr.pluck(tr.at(b0 + step * 0.25), note, tr.beat * 0.25, gain=0.07)
        for e in range(8):
            tr.bass(tr.at(b0 + e * 0.5), roots[c] + (12 if e % 2 else 0), tr.beat * 0.45, gain=0.24)
        for k in range(4):
            tr.kick(tr.at(b0 + k), gain=0.4)
        for s in (1, 3):
            tr.snare(tr.at(b0 + s), gain=0.2, tail=0.3)
        for e in range(8):
            tr.hat(tr.at(b0 + e * 0.5 + 0.25), gain=0.03)
    return tr


def moonlight():
    """Ambient, 60 bpm: Dmaj7 – Bm7 – Gmaj7 – A6 pads with soft bells."""
    tr = Track(60, 6)
    chords = [[50, 54, 57, 61], [47, 50, 54, 57], [43, 47, 50, 54], [45, 49, 52, 54],
              [50, 54, 57, 61], [43, 47, 50, 54]]
    scale = [62, 64, 66, 69, 71, 74, 76, 78, 81]
    for bar in range(6):
        b0 = bar * 4
        tr.pad(tr.at(b0), chords[bar], tr.beat * 4, gain=0.16, bright=4)
        tr.bass(tr.at(b0), chords[bar][0] - 12, tr.beat * 3.5, gain=0.14)
        for k in range(3):
            tr.bell(tr.at(b0 + tr.rng.choice([0, 0.5, 1, 1.5, 2, 2.5, 3])), tr.rng.choice(scale))
    return tr


def disco_owl():
    """Disco house, 118 bpm: Dm7 – G7 – Cmaj7 – Am7, octave bass, stabs."""
    tr = Track(118, 12)
    chords = [[62, 65, 69, 72], [59, 62, 65, 67], [60, 64, 67, 71], [57, 60, 64, 67]]
    roots = [38, 31, 36, 33]
    for bar in range(12):
        c = bar % 4
        b0 = bar * 4
        for k in range(4):
            tr.kick(tr.at(b0 + k), gain=0.5)
            tr.hat(tr.at(b0 + k + 0.5), gain=0.06, open_=True)
        for s in (1, 3):
            tr.snare(tr.at(b0 + s), gain=0.18, tail=0.12)
        for e in range(8):
            tr.bass(tr.at(b0 + e * 0.5), roots[c] + (12 if e % 2 else 0), tr.beat * 0.4, gain=0.26)
        for st in (0.5, 1.75, 2.5, 3.5):
            tr.epiano(tr.at(b0 + st), chords[c], tr.beat * 0.3, gain=0.11)
        if bar % 2 == 0:
            tr.pad(tr.at(b0), [n + 12 for n in chords[c][:3]], tr.beat * 8, gain=0.06, bright=5)
    return tr


TRACKS = {
    'night_street': night_street,
    'neon_line': neon_line,
    'moonlight': moonlight,
    'disco_owl': disco_owl,
}


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        for name, build in TRACKS.items():
            wav = Path(tmp) / f'{name}.wav'
            track = build()
            track.write(wav)
            target = OUT / f'{name}.m4a'
            subprocess.run(['afconvert', '-f', 'm4af', '-d', 'aac', '-b', '96000', str(wav), str(target)],
                           check=True)
            print(f'{target.relative_to(ROOT)}  {track.length:.1f}s  {target.stat().st_size // 1024} KB')
    return 0


if __name__ == '__main__':
    sys.exit(main())
