"""Generate test WAVs and analyze a digital capture. No device or recording access.

python3 tool/audio_probe.py generate [--crossfade] NEW_DIRECTORY
python3 tool/audio_probe.py measure [--crossfade] CAPTURE.wav
python3 tool/audio_probe.py self-test

Play the files once in order, at normal speed, on a single sample clock.
Default: disable crossfade. Markers are 100 ms from the join. Net slip includes
clock drift and does not prove continuity. --crossfade: set a 4 s linear fade
between three 12 s test tones. Use low volume and digital loopback only.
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
TONES = (400, 900, 1700)
TRACK_SECONDS = 12
FADE_SECONDS = 4
WINDOWS_PER_SECOND = 10


def signal():
    # Smooth non-repeating noise gives unique, gain-independent landmarks.
    rng = random.Random(1729)
    points = [rng.random() * 8000 - 4000 for _ in range(JOIN // 4 + 2)]
    weights = [(1 - math.cos(math.pi * i / 8)) / 2 for i in range(8)]
    return array('h', (round(points[i // 8] * (1 - weights[i % 8]) +
                             points[i // 8 + 1] * weights[i % 8])
                       for i in range(2 * JOIN)))


def tone(frequency):
    # Each frequency has a whole number of cycles in 10 ms. Peak ~ -30 dBFS.
    period = array('h', (round(1024 * math.sin(2 * math.pi * frequency * i / RATE))
                         for i in range(RATE // 100)))
    return period * (TRACK_SECONDS * 100)


def write_tracks(folder, parts):
    folder.mkdir()
    for number, part in enumerate(parts, 1):
        with wave.open(str(folder / f'{number:02}.wav'), 'wb') as out:
            out.setparams((1, 2, RATE, 0, 'NONE', 'not compressed'))
            if sys.byteorder != 'little':
                part.byteswap()
            out.writeframes(part.tobytes())


def generate(folder, samples):
    write_tracks(folder, (samples[:JOIN], samples[JOIN:]))


def read(path, max_seconds=15):
    with wave.open(str(path), 'rb') as src:
        channels = src.getnchannels()
        frames = src.getnframes()
        if (src.getframerate() != RATE or src.getsampwidth() != 2 or
                channels not in (1, 2) or not 0 < frames <= RATE * max_seconds):
            raise ValueError(f'需要不超过 {max_seconds} 秒、48 kHz、16 位单声道或立体声 PCM WAV')
        raw = src.readframes(frames + 1)
        if len(raw) != frames * channels * 2:
            raise ValueError('回录不完整或帧数与 WAV 声明不符')
        data = array('h', raw)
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


def inspect_join(data, samples):
    a = locate(data, samples[LEFT:LEFT + WIDTH])
    b = locate(data, samples[RIGHT:RIGHT + WIDTH])
    if b < a + WIDTH:
        raise ValueError('标记顺序错误')
    # Padding outside the markers is not a gap. Count only exact digital zeros.
    longest = run = 0
    for sample in data[a + WIDTH:b]:
        run = 0 if sample else run + 1
        longest = max(longest, run)
    return (b - a) - (RIGHT - LEFT), longest


def measure(data, samples):
    return inspect_join(data, samples)[0]


def amplitude(block, frequency):
    # Goertzel: phase-independent amplitude at one test frequency in a 100 ms block.
    coefficient = 2 * math.cos(2 * math.pi * frequency / RATE)
    prev = older = 0.0
    for sample in block:
        prev, older = sample + coefficient * prev - older, prev
    power = prev * prev + older * older - coefficient * prev * older
    return 2 * math.sqrt(max(0, power)) / len(block)


def expected_level(track, time):
    age = time - track * (TRACK_SECONDS - FADE_SECONDS)
    if not 0 <= age < TRACK_SECONDS:
        return 0
    rise = age / FADE_SECONDS if track else 1
    fall = (TRACK_SECONDS - age) / FADE_SECONDS if track < len(TONES) - 1 else 1
    return min(1, rise, fall)


def check_crossfade(data):
    size = RATE // WINDOWS_PER_SECOND
    levels = []
    for start in range(0, len(data) - size + 1, size):
        block = data[start:start + size]
        levels.append(tuple(amplitude(block, hz) for hz in TONES))

    # Normalize to a level sustained for at least two seconds, not a single spike.
    peaks = [max(row) for row in levels]
    stable = 2 * WINDOWS_PER_SECOND
    if len(peaks) < stable or (reference := sorted(peaks)[-stable]) < 32:
        raise ValueError('测试信号过短、缺失或电平太低，无法测量交叉淡化')
    origin = next(i for i, peak in enumerate(peaks) if peak >= reference / 2)
    rows = levels[origin:]
    total = TRACK_SECONDS + (len(TONES) - 1) * (TRACK_SECONDS - FADE_SECONDS)
    end = total * WINDOWS_PER_SECOND
    for track in range(len(TONES) - 1):
        overlap = sum(min(row[track:track + 2]) > reference * .1 for row in rows)
        print(f'{track + 1}→{track + 2} 两路均超过参考幅度 10%：{overlap / WINDOWS_PER_SECOND:.1f} s')

    # Ignore partial windows at the recording edges. Include missing or extra audio.
    bad = []
    for i in range(1, max(end, len(rows))):
        if i in (end - 1, end):
            continue
        t = (i + .5) / WINDOWS_PER_SECOND
        row = rows[i] if i < len(rows) else (0,) * len(TONES)
        if any(abs(level / reference - expected_level(j, t)) > .15
               for j, level in enumerate(row)):
            bad.append(i)
    print(f'异常窗口 {len(bad)}（每窗 100 ms）')
    if bad:
        print(f'首次偏离：起播后约 {bad[0] / WINDOWS_PER_SECOND:.1f} s')
    return bool(bad)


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
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest='command', required=True)
    for name in ('generate', 'measure'):
        command = commands.add_parser(name)
        command.add_argument('--crossfade', action='store_true', help='三段测试音，两次 4 秒交叉淡化')
        command.add_argument('path', type=Path)
    commands.add_parser('self-test')
    args = parser.parse_args()
    try:
        if args.command == 'self-test':
            self_test(signal())
        elif args.crossfade:
            if args.command == 'generate':
                write_tracks(args.path, (tone(hz) for hz in TONES))
            else:
                return int(check_crossfade(read(args.path, max_seconds=45)))
        elif args.command == 'generate':
            generate(args.path, signal())
        else:
            frames, quiet = inspect_join(read(args.path), signal())
            print(f'标记间净偏移 {frames:+d} 帧 ({frames * 1000 / RATE:+.3f} ms)')
            if quiet >= RATE // 1000:
                print(f'标记间最长连续零值 {quiet} 帧 ({quiet * 1000 / RATE:.3f} ms)')
    except (ValueError, OSError, wave.Error, EOFError) as error:
        parser.error(str(error))


if __name__ == '__main__':
    sys.exit(main())
