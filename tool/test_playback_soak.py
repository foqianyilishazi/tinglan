"""Run with python3 -B tool/test_playback_soak.py (requires FFmpeg)."""
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import wave

import playback_soak as soak


def session():
    data = soak.template()
    data.update(source='synthetic', platform='android', memory_metric='pss')
    for i, sample in enumerate(data['samples']):
        sample.update(elapsed_s=i*1800, battery_pct=96-i*2, memory_mib=120+i, playing=True, charging=False)
    return data


def summarize(data, duration=28800):
    with patch.object(soak, 'scan', return_value={'duration_s': duration, 'silence_count': 0}):
        return soak.report(data, None)


class SessionTests(unittest.TestCase):
    def test_eight_hours(self):
        result = summarize(session())
        self.assertEqual(result['issues'], [])
        self.assertEqual(result['source'], 'synthetic')
        self.assertEqual(result['battery_points_per_hour'], 4)
        self.assertEqual(result['peak_mib'], 136)
        self.assertEqual(result['change_mib'], 16)

    def test_charging_or_rebound(self):
        for change in ({'charging': True}, {'battery_pct': 100}):
            data = session()
            data['samples'][4].update(change)
            result = summarize(data)
            self.assertIsNone(result['battery_points_per_hour'])
            self.assertTrue(result['issues'])

    def test_missing_sample_and_short_capture(self):
        data = session()
        del data['samples'][2]
        self.assertEqual(summarize(data)['max_gap_s'], 3600)
        self.assertTrue(summarize(data)['issues'])
        self.assertTrue(summarize(session(), 28799)['issues'])
        self.assertTrue(summarize(session(), 28861)['issues'])

    def test_pause_and_crash(self):
        data = session()
        data['samples'][2]['playing'] = False
        data['events'].append({'kind': 'crash', 'at_s': 2400})
        self.assertEqual(len(summarize(data)['issues']), 2)

    def test_invalid_readings_before_scan(self):
        for key, value in [('battery_pct', True), ('battery_pct', 101), ('elapsed_s', 0),
                           ('memory_mib', float('nan')), ('memory_mib', None), ('playing', 1)]:
            data = session()
            data['samples'][1][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                soak.report(data, None)

    def test_invalid_version_and_event(self):
        for change in ({'version': '0.0.0'}, {'events': [{'kind': 'stall', 'at_s': 99999}]}):
            with self.assertRaises(ValueError):
                soak.report({**session(), **change}, None)

    def test_real_decoder(self):
        with tempfile.TemporaryDirectory(dir=os.getenv('PI_SCRATCH_DIR')) as tmp:
            folder = Path(tmp) / 'session'
            soak.generate(folder)
            with self.assertRaises(FileExistsError):
                soak.generate(folder)
            path = folder / 'loop.wav'
            self.assertEqual(soak.scan(path)['silence_count'], 0)
            with wave.open(str(path), 'rb') as wav:
                second = wav.readframes(48000)
            gap = folder / 'gap.wav'
            with wave.open(str(gap), 'wb') as wav:
                wav.setparams((1, 2, 48000, 0, 'NONE', 'not compressed'))
                wav.writeframes(second + bytes(24000) + second + bytes(19200))
            result = soak.scan(gap)
            self.assertEqual(result['silence_count'], 2)
            self.assertAlmostEqual(result['silence_total_s'], .45, delta=.002)
            self.assertAlmostEqual(result['first_silences'][0]['at_s'], 1, delta=.002)
            with gap.open('r+b') as stream:
                stream.truncate(10000)
            with self.assertRaises(ValueError):
                soak.scan(gap)


if __name__ == '__main__':
    unittest.main()
