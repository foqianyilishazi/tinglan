"""Generate a continuous WAV pair and measure net timing slip in a digital capture.

python3 tool/audio_probe.py generate NEW_DIRECTORY
python3 tool/audio_probe.py measure CAPTURE.wav
python3 tool/audio_probe.py self-test

Play 01.wav then 02.wav once, in order, at normal speed. Capture both on the
same sample clock. Markers are 100 ms away from the join. The result includes
clock drift and cannot detect a dropout compensated by an equal skip.
"""
import argparse
from array import array
import math
from pathlib import Path
import random
import sys
import wave

RATE = 48000
JOIN = RATE * 2 + 13
WIDTH = 4096
LEFT = JOIN - RATE // 10 - WIDTH
RIGHT = JOIN + RATE // 10


def signal():
    # Smooth non-repeating noise gives unique, gain-independent landmarks.
    rng = random.Random(1729)
    points = [rng.random() * 8000 - 4000 for _ in range(JOIN // 4 + 2)]
    weights = [(1 - math.cos(math.pi * i / 8)) / 2 for i in range(8)]
    return array('h', (round(points[i // 8] * (1 - weights[i % 8]) +
                             points[i // 8 + 1] * weights[i % 8])
                       for i in range(2 * JOIN)))


def generate(folder, samples):
    folder.mkdir()
    for name, part in [('01.wav', samples[:JOIN]), ('02.wav', samples[JOIN:])]:
        with wave.open(str(folder / name), 'wb') as out:
            out.setparams((1, 2, RATE, 0, 'NONE', 'not compressed'))
            if sys.byteorder != 'little':
                part.byteswap()
            out.writeframes(part.tobytes())


def read(path):
    with wave.open(str(path), 'rb') as src:
        channels = src.getnchannels()
        if (src.getframerate() != RATE or src.getsampwidth() != 2 or
                channels not in (1, 2) or src.getnframes() > RATE * 15):
            raise ValueError('需要不超过 15 秒、48 kHz、16 位单声道或立体声 PCM WAV')
        data = array('h', src.readframes(src.getnframes()))
        if sys.byteorder != 'little':
            data.byteswap()
        return data[::channels]


def locate(data, marker):
    def score(start, stride):
        xy = xx = yy = 0
        for i in range(0, WIDTH, stride):
            x, y = data[start + i], marker[i]
            xy += x * y
            xx += x * x
            yy += y * y
        return xy / math.sqrt(xx * yy) if xx else 0

    # Four-frame coarse search, followed by full-resolution verification.
    end = len(data) - WIDTH + 1
    candidates = [i for i in range(0, end, 4) if score(i, 31) > .75]
    if not candidates or candidates[-1] - candidates[0] > 16:
        raise ValueError('标记缺失或重复，请完整回录一次')
    near = range(max(0, candidates[0] - 3), min(end, candidates[-1] + 4))
    confidence, position = max((score(i, 1), i) for i in near)
    if confidence < .9:
        raise ValueError('回录匹配度不足，无法可靠测量')
    return position


def measure(data, samples):
    a = locate(data, samples[LEFT:LEFT + WIDTH])
    b = locate(data, samples[RIGHT:RIGHT + WIDTH])
    if b < a + WIDTH:
        raise ValueError('标记顺序错误')
    return (b - a) - (RIGHT - LEFT)


def self_test(samples):
    for expected in (0, 1, 2400, -1, -960):
        capture = array('h', [0]) * 137 + samples[:JOIN]
        capture.extend([0] * max(0, expected))
        capture.extend(samples[JOIN + max(0, -expected):])
        actual = measure(array('h', (x // 2 for x in capture)), samples)
        if actual != expected:
            raise RuntimeError((actual, expected))
    for invalid in (samples[:JOIN], samples * 2, samples[JOIN:] + samples[:JOIN]):
        try:
            measure(invalid, samples)
        except ValueError:
            continue
        raise RuntimeError('invalid capture accepted')
    print('5 offsets and 3 invalid captures passed')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    for name in ('generate', 'measure'):
        commands.add_parser(name).add_argument('path', type=Path)
    commands.add_parser('self-test')
    args = parser.parse_args()
    samples = signal()
    try:
        if args.command == 'generate':
            generate(args.path, samples)
        elif args.command == 'measure':
            frames = measure(read(args.path), samples)
            print(f'标记间净偏移 {frames:+d} 帧 ({frames * 1000 / RATE:+.3f} ms)')
        else:
            self_test(samples)
    except (ValueError, OSError, wave.Error, EOFError) as error:
        parser.error(str(error))


if __name__ == '__main__':
    main()
