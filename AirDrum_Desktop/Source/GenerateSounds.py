"""Generate original PCM drum sounds used by the desktop app."""
import math
from pathlib import Path
import random
import struct
import wave

RATE = 44100
SOUNDS = {
    36: (0.40, 0.87, 120, 42, 0.08, 0.065),
    38: (0.26, 0.34, 185, 102, 0.24, 0.72),
    42: (0.09, 0.03, 5200, 2700, 0.70, 0.66),
    46: (0.56, 0.07, 5500, 3000, 0.70, 0.63),
    45: (0.43, 0.81, 250, 116, 0.23, 0.14),
    49: (1.52, 0.09, 3920, 2700, 0.86, 0.68),
}
target = Path(__file__).resolve().parent.parent / "Sounds"
target.mkdir(exist_ok=True)
for note, (duration, tone, top, bottom, decay, noise) in SOUNDS.items():
    rng = random.Random(note)
    phase = prior = 0.0
    samples = []
    for i in range(int(RATE * duration)):
        t = i / RATE
        freq = bottom + (top - bottom) * math.exp(-t / decay)
        phase += 2 * math.pi * freq / RATE
        white = rng.uniform(-1, 1)
        high = (white - 0.77 * prior) / 1.77
        prior = white
        envelope = min(1.0, i / 35) * math.exp(-t * 5.3 / duration)
        value = envelope * (tone * math.sin(phase) + noise * high)
        samples.append(round(32767 * max(-1, min(1, value))))
    with wave.open(str(target / f"{note}.wav"), "wb") as target_file:
        target_file.setparams((1, 2, RATE, len(samples), "NONE", "not compressed"))
        target_file.writeframes(struct.pack(f"<{len(samples)}h", *samples))

click = [round(22000 * math.sin(2 * math.pi * 1200 * i / RATE) * math.exp(-i / 370))
         for i in range(int(RATE * 0.075))]
with wave.open(str(target / "metronome.wav"), "wb") as target_file:
    target_file.setparams((1, 2, RATE, len(click), "NONE", "not compressed"))
    target_file.writeframes(struct.pack(f"<{len(click)}h", *click))
