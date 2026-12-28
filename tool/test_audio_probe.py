"""Offline CLI checks: python3 -B tool/test_audio_probe.py. No playback or recording."""
from array import array
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import wave

import audio_probe as probe


def write_wav(path, samples, channels=1):
    with wave.open(str(path), 'wb') as out:
        out.setparams((channels, 2, 48000, 0, 'NONE', 'not compressed'))
        out.writeframes(samples.tobytes())


class ProbeTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=os.getenv('PI_SCRATCH_DIR'))
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.capture = self.root / 'capture.wav'

    def cli(self, *args, code=0):
        result = subprocess.run([sys.executable, '-B', probe.__file__, *args],
                                capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, code, result.stdout + result.stderr)
        if code == 1:
            self.assertIn('首次偏离', result.stdout)
        return result.stdout + result.stderr

    def test_zero_net_slip_with_silence_at_join(self):
        data = probe.signal()
        data[probe.JOIN - 600:probe.JOIN + 600] = array('h', [0]) * 1200
        stereo = array('h', [0]) * (len(data) * 2)
        stereo[::2] = data
        write_wav(self.capture, stereo, channels=2)
        result = self.cli('measure', self.capture)
        self.assertIn('净偏移 +0 帧', result)
        self.assertIn('连续零值 1200 帧 (25.000 ms)', result)

    def test_truncated_file_even_when_both_markers_survive(self):
        write_wav(self.capture, probe.signal())
        with self.capture.open('r+b') as file:
            file.truncate(self.capture.stat().st_size - 48000)
        self.assertIn('帧数', self.cli('measure', self.capture, code=2))

    def test_padding_is_not_a_gap(self):
        folder = self.root / 'pair'
        self.cli('generate', folder)
        padding = array('h', [0]) * 4800
        data = padding + probe.read(folder / '01.wav') + probe.read(folder / '02.wav') + padding
        write_wav(self.capture, data)
        result = self.cli('measure', self.capture)
        self.assertIn('净偏移 +0 帧', result)
        self.assertNotIn('连续零值', result)

    def tones(self):
        folder = self.root / 'tones'
        self.cli('generate', '--crossfade', folder)
        paths = sorted(folder.glob('*.wav'))
        self.assertEqual([p.name for p in paths], ['01.wav', '02.wav', '03.wav'])
        tracks = [probe.read(path) for path in paths]
        self.assertEqual([len(t) for t in tracks], [48000 * 12] * 3)
        return tracks

    def crossfade(self, left, right):
        overlap = 48000 * 4
        ramp = array('h', ((x * (overlap - i) + y * i) // overlap
                           for i, (x, y) in enumerate(zip(left[-overlap:], right))))
        return left[:-overlap] + ramp + right[overlap:]

    def test_missing_second_handoff(self):
        a, b, c = self.tones()
        write_wav(self.capture, self.crossfade(a, b) + c)
        result = self.cli('measure', '--crossfade', self.capture, code=1)
        self.assertRegex(result, r'1→2 .*3\.2 s')
        self.assertRegex(result, r'2→3 .*0\.0 s')
        self.assertIn('约 16.6 s', result)

    def test_two_linear_crossfades_at_reduced_gain(self):
        a, b, c = self.tones()
        mixed = array('h', [0]) * 1379  # not aligned to a measurement window
        mixed.extend(self.crossfade(self.crossfade(a, b), c))
        mixed.extend([0] * 24100)
        write_wav(self.capture, array('h', (x // 4 for x in mixed)))
        result = self.cli('measure', '--crossfade', self.capture)
        self.assertIn('1→2', result)
        self.assertIn('2→3', result)
        self.assertIn('异常窗口 0', result)
        # Keep the same duration but drop the middle of just the second overlap.
        mixed[48000 * 18:48000 * 19] = array('h', [0]) * 48000
        write_wav(self.capture, mixed)
        self.cli('measure', '--crossfade', self.capture, code=1)

    def test_hard_cuts_are_not_crossfades(self):
        a, b, c = self.tones()
        write_wav(self.capture, a + b + c)
        result = self.cli('measure', '--crossfade', self.capture, code=1)
        self.assertNotIn('异常窗口 0', result)
        self.cli('measure', self.capture, code=2)  # default probe's 15 s limit

    def test_unusable_crossfade_input(self):
        write_wav(self.capture, array('h', [0]) * (48000 * 28))
        self.assertIn('信号', self.cli('measure', '--crossfade', self.capture, code=2))


if __name__ == '__main__':
    unittest.main()
