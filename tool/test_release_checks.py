"""Structural checks only. Test bytes are not Authenticode signatures."""
from pathlib import Path
import runpy
import struct
import unittest

checks = runpy.run_path(str(Path(__file__).with_name('verify-candidates.py')))
check = checks['windows_payload']
digest = checks['digest']


class SetupComparison(unittest.TestCase):
    def setUp(self):
        self.original = bytearray(507)
        self.original[:2] = b'MZ'
        struct.pack_into('<I', self.original, 60, 128)
        self.original[128:132] = b'PE\0\0'
        self.original[152:154] = b'\x0b\x01'
        self.result = self.original + bytes(5) + bytes(24)
        struct.pack_into('<I', self.result, 152 + 64, 123)
        struct.pack_into('<II', self.result, 152 + 128, 512, 24)

    def test_unmodified_payload_with_padding(self):
        check(self.original, self.result, digest(self.result).upper())

    def test_original_not_accepted_as_signed(self):
        with self.assertRaisesRegex(SystemExit, 'newly signed'):
            check(self.original, self.original, digest(self.original))

    def test_wrong_record(self):
        with self.assertRaisesRegex(SystemExit, 'digest mismatch'):
            check(self.original, self.result, digest(self.original))

    def test_altered_headers_payload_and_padding(self):
        for index in (2, 220, 300, 506, 510):
            with self.subTest(index=index), self.assertRaisesRegex(SystemExit, 'differs'):
                changed = self.result.copy()
                changed[index] ^= 1
                check(self.original, changed, digest(changed))

    def test_truncated_or_appended(self):
        for changed in (self.result[:-1], self.result + b'X'):
            with self.assertRaisesRegex(SystemExit, 'certificate table'):
                check(self.original, changed, digest(changed))


if __name__ == '__main__':
    unittest.main()
