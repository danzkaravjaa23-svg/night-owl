#!/usr/bin/env python3
"""Turn a piece of music into Night Owl's call ringtone (ios/Runner/night_owl_ring.caf).

Usage: python3 scripts/prepare_ringtone.py <music file> [output.caf]

The ringtone is an original instrumental made for Night Owl (ElevenLabs Music
through Higgsfield, "lounge" variant, 2026-12-13). This script makes any such
file fit a phone:

  * bass under ~140 Hz is rolled off: a phone speaker cannot play it, and it
    only eats the headroom the melody needs;
  * the tail is cut where the music has faded out, so the loop CallKit plays
    repeats after a short natural pause;
  * the loudness is brought up to a ringtone's (about -15 dBFS RMS) and a
    look-ahead limiter holds the peaks at about -1.5 dBFS;
  * the result is IMA4 in a .caf, 44.1 kHz stereo, under the 30 s iOS allows
    for ringtones and notification sounds.

Needs numpy and macOS's afconvert. Output is deterministic for one input.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
import wave

import numpy as np

RATE = 44100
HIGH_PASS_HZ = 140.0
PEAK = 10 ** (-1.5 / 20)
LOUDNESS = 10 ** (-15.0 / 20)  # RMS a ringtone needs to be heard in a pocket
TAIL_DB = -45.0  # the music counts as over once it stays under this
MAX_SECONDS = 29.0
ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'ios/Runner/night_owl_ring.caf'


def read_pcm(path):
    with wave.open(str(path)) as source:
        channels = source.getnchannels()
        frames = np.frombuffer(source.readframes(source.getnframes()), dtype='<i2')
    return frames.reshape(-1, channels).astype(np.float64) / 32768


def high_pass(samples):
    """Zero-phase second-order Butterworth response, applied in one FFT."""
    spectrum = np.fft.rfft(samples, axis=0)
    freqs = np.fft.rfftfreq(len(samples), 1 / RATE)
    with np.errstate(divide='ignore'):
        gain = 1 / np.sqrt(1 + (HIGH_PASS_HZ / np.maximum(freqs, 1e-9)) ** 4)
    gain[0] = 0.0
    return np.fft.irfft(spectrum * gain[:, None], n=len(samples), axis=0)


def prepare(samples):
    samples = high_pass(samples)
    level = np.abs(samples).max(axis=1)
    loud = np.nonzero(level > level.max() * 10 ** (TAIL_DB / 20))[0]
    end = min(len(samples), loud[-1] + int(0.15 * RATE), int(MAX_SECONDS * RATE))
    samples = samples[:end].copy()
    fade_in, fade_out = int(0.005 * RATE), int(0.03 * RATE)
    samples[:fade_in] *= np.linspace(0, 1, fade_in)[:, None]
    samples[-fade_out:] *= np.linspace(1, 0, fade_out)[:, None]
    return limit(samples * (LOUDNESS / np.sqrt((samples ** 2).mean())))


def limit(samples):
    """Look-ahead limiter: the gain dips smoothly around every peak over PEAK."""
    level = np.abs(samples).max(axis=1)
    window = int(0.004 * RATE)
    padded = np.pad(level, window)
    envelope = level.copy()
    for shift in range(2 * window + 1):
        np.maximum(envelope, padded[shift:shift + len(level)], out=envelope)
    gain = np.minimum(1.0, PEAK / np.maximum(envelope, 1e-9))
    total = np.cumsum(np.concatenate(([0.0], np.pad(gain, window, mode='edge'))))
    smooth = (total[2 * window + 1:] - total[:-(2 * window + 1)]) / (2 * window + 1)
    return np.clip(samples * smooth[:, None], -PEAK, PEAK)


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    source = Path(sys.argv[1])
    out = Path(sys.argv[2]) if len(sys.argv) > 2 else OUT
    with tempfile.TemporaryDirectory() as work:
        raw, done = Path(work) / 'raw.wav', Path(work) / 'done.wav'
        subprocess.run(['afconvert', '-f', 'WAVE', '-d', f'LEI16@{RATE}', '-c', '2',
                        str(source), str(raw)], check=True)
        samples = prepare(read_pcm(raw))
        with wave.open(str(done), 'wb') as target:
            target.setnchannels(2)
            target.setsampwidth(2)
            target.setframerate(RATE)
            target.writeframes(np.round(samples * 32767).astype('<i2').tobytes())
        out.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(['afconvert', '-f', 'caff', '-d', 'ima4', str(done), str(out)], check=True)
    print(out, f'{len(samples) / RATE:.2f} s', out.stat().st_size, 'bytes')


if __name__ == '__main__':
    main()
