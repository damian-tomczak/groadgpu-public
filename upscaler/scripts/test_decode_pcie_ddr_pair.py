#!/usr/bin/env python3
"""Synthetic DPP1 format/oracle tests; never hardware evidence."""
import hashlib
import tempfile
import unittest
from pathlib import Path

import decode_pcie_ddr_pair as d

P = [int.from_bytes(hashlib.sha256(seed.encode()).digest(), "big") for seed in (
    "groad-ddr-pair-v1-round0-A", "groad-ddr-pair-v1-round0-B",
    "groad-ddr-pair-v1-round1-A", "groad-ddr-pair-v1-round1-B")]
OPS = (1, 3, 4, 6, 8, 9)
ADDR = (0x100000, 0x100000, 0x4000000, 0x4000000, 0x4000000, 0x100000)
PID = (0, 0, 1, 3, 3, 2)
WCOUNT = (1, 2, 2, 3, 4, 4)
EXPECTED = [P[i] for i in PID]


def pack_words(values):
    return sum(v << (32*i) for i, v in enumerate(values))


def reference_masks(actual, expected):
    xor = actual ^ expected
    byte = sum(1 << i for i in range(32) if ((xor >> (i*8)) & 255) != 0)
    lane = sum(1 << i for i in range(8) if ((xor >> (i*32)) & 0xffffffff) != 0)
    return byte, lane


def fixture(actual=None, *, reads=6, write_count=4, completed=10, fatal=0,
            malformed_slot=None, expected_override=None, first_bad=None):
    actual = list(EXPECTED if actual is None else actual)
    records, mismatches, first_error = [], 0, 0
    first_address = 0
    for i in range(6):
        if i >= reads:
            records.append(0)
            continue
        expected = EXPECTED[i] if expected_override is None else expected_override[i]
        mismatch = actual[i] != expected
        framing = i == malformed_slot
        if mismatch:
            mismatches |= 1 << i
        error = 6 if framing else 5 if mismatch else 0
        if error and not first_error:
            first_error, first_address = error, ADDR[i]
        byte, lane = reference_masks(actual[i], expected)
        flags = 1 | (int(mismatch) << 1) | (int(not framing) << 2) | (1 << 3) | (1 << 6) | (1 << 7) | (3 << 10) | (int(framing) << 14)
        meta = [ADDR[i], (0x2000 | OPS[i]) | (OPS[i] << 16) | (i << 20) | (PID[i] << 24),
                WCOUNT[i], i+1, 0xffffffff if not framing else 0xfffffffe, flags, byte, lane]
        records.append(actual[i] | (expected << 256) | (pack_words(meta) << 512))
    if fatal and not first_error:
        first_error, first_address = fatal, (0 if fatal == 1 else 0x100000)
    if first_bad is not None:
        first_address = first_bad
    complete = completed == 10
    failed, passed = first_error != 0, complete and first_error == 0
    flags = first_error | (fatal << 4) | (((1 << reads)-1) << 8) | (mismatches << 14) | (completed << 20)
    flags |= (int(complete) << 24) | (int(failed) << 25) | (int(passed) << 26) | (int(fatal == 10) << 27) | ((6 if failed else 5) << 28)
    summary = pack_words([write_count, reads, first_address, flags])
    return pages_for(records, summary), records, summary


def pages_for(records, summary):
    terminal = (summary >> 96) & 0xffffffff
    flags = 3 | (int(bool(terminal & (1 << 25))) << 2) | (int(bool(terminal & (1 << 24))) << 3)
    pages = []
    for i, record in enumerate(records):
        even = record & ((1 << 448)-1)
        odd = (record >> 448) | (summary << 320)
        for index, body in ((2*i, even), (2*i+1, odd)):
            pages.append(0x44505031 | (((1 << 24) | (index << 16) | flags) << 32) | (body << 64))
    return pages


def samples_for(pages, *, start=5, invalid_prefix=0):
    invalid = 0x44505031 | (1 << 56)
    return [invalid] * invalid_prefix + [pages[(start+i) % 12] for i in range(512-invalid_prefix)]


def csv_for(samples):
    probes = ",".join(["ddr_pair_pages[511:0] ="] + [f"ddr_pair_pages[{b}]" for b in range(511, -1, -1)])
    return "Groups:\n" + probes + "\nData:\ntime unit: ns,ddr_pair_pages[511:0]\n" + "".join(f"{i},{v:0128x}\n" for i, v in enumerate(samples))


class PairDecoderTests(unittest.TestCase):
    def decode(self, **kwargs):
        pages, _, _ = fixture(**kwargs)
        return d.decode_samples(samples_for(pages))

    def test_independent_pattern_provenance(self):
        self.assertEqual(tuple(P), d.PATTERNS)
        self.assertEqual(len(set(P)), 4)
        for i in range(4):
            for j in range(i):
                xor = P[i] ^ P[j]
                self.assertGreater(len({(xor >> (32*k)) & 0xffffffff for k in range(8)}), 1)

    def test_correct_complete_with_partial_sweeps(self):
        result = self.decode()
        self.assertEqual(result["classification"]["result"], "independent-values-observed")
        self.assertTrue(result["data_comparison_pass"])
        self.assertFalse(result["DDR_hardware_qualified"])
        self.assertGreaterEqual(result["publication"]["complete_page_sweeps"], 2)
        self.assertEqual(result["publication"]["leading_partial_sweep_samples"], 7)

    def test_last_writer_alias(self):
        result = self.decode(actual=[P[i] for i in (0, 1, 1, 3, 2, 2)])
        self.assertTrue(result["classification"]["consistent_with_last_writer_alias_pattern"])
        self.assertFalse(result["classification"]["consistent_with_uniform32bit_XOR"])
        self.assertEqual(result["terminal"]["mismatch_mask"], 0x12)
        self.assertFalse(result["data_comparison_pass"])

    def test_uniform_XOR_is_not_alias(self):
        mask = sum(0x04100000 << (32*i) for i in range(8))
        result = self.decode(actual=[x ^ mask for x in EXPECTED])
        self.assertTrue(result["classification"]["consistent_with_uniform32bit_XOR"])
        self.assertFalse(result["classification"]["consistent_with_last_writer_alias_pattern"])
        self.assertEqual(result["classification"]["uniform32bit_XOR"], "0x04100000")

    def test_common256_XOR(self):
        result = self.decode(actual=[x ^ 1 for x in EXPECTED])
        self.assertTrue(result["classification"]["consistent_with_common256bit_XOR"])
        self.assertFalse(result["classification"]["consistent_with_uniform32bit_XOR"])

    def test_stale_data_not_claimed_alias(self):
        result = self.decode(actual=[P[0]] * 6)
        self.assertEqual(result["classification"]["result"], "data-mismatch-not-classified")

    def test_initial_unpublished_then_immutable(self):
        pages, _, _ = fixture()
        result = d.decode_samples(samples_for(pages, start=0, invalid_prefix=9))
        self.assertEqual(result["publication"]["unpublished_leading_samples"], 9)

    def test_all_unpublished_is_unavailable(self):
        invalid = 0x44505031 | (1 << 56)
        result = d.decode_samples([invalid] * 512)
        self.assertFalse(result["data_comparison_pass"])
        self.assertEqual(result["result"], "pair-record-unpublished-unavailable")

    def test_missing_reordered_repeated_pages_rejected(self):
        pages, _, _ = fixture()
        for mode in ("repeated", "reordered", "missing"):
            with self.subTest(mode=mode):
                samples = samples_for(pages)
                if mode == "repeated": samples[10] = samples[9]
                elif mode == "reordered": samples[10], samples[11] = samples[11], samples[10]
                else: samples = samples[:10] + samples[11:] + [pages[1]]
                with self.assertRaises(ValueError): d.decode_samples(samples)

    def test_conflicting_or_stale_page_rejected(self):
        pages, _, _ = fixture()
        samples = samples_for(pages)
        samples[80] ^= 1 << 70
        with self.assertRaises(ValueError): d.decode_samples(samples)

    def test_summary_must_agree_across_odd_pages(self):
        pages, _, _ = fixture()
        pages[3] ^= 1 << (64 + 320)
        with self.assertRaises(ValueError): d.decode_samples(samples_for(pages))

    def test_changed_flags_and_reset_rejected(self):
        pages, _, _ = fixture()
        for bit in (32, 33, 34, 35):
            with self.subTest(bit=bit):
                samples = samples_for(pages);samples[90] ^= 1 << bit
                with self.assertRaises(ValueError): d.decode_samples(samples)

    def test_at_least_two_whole_sweeps(self):
        pages, _, _ = fixture()
        with self.assertRaises(ValueError):
            d.decode_samples(samples_for(pages, start=0, invalid_prefix=489))

    def test_fatal_before_any_read_unavailable(self):
        result = self.decode(reads=0, write_count=0, completed=0, fatal=1)
        self.assertFalse(result["terminal"]["complete"])
        self.assertEqual(result["classification"]["result"], "fatal-or-incomplete-unavailable-for-pair-classification")

    def test_mismatch_then_later_fatal_keeps_first(self):
        actual = list(EXPECTED);actual[1] = P[1]
        result = self.decode(actual=actual, reads=2, write_count=2, completed=3, fatal=7)
        self.assertEqual(result["terminal"]["first_error"], 5)
        self.assertEqual(result["terminal"]["abort_code"], 7)
        self.assertEqual(result["terminal"]["first_bad_address"], "0x00100000")

    def test_reset_abort(self):
        result = self.decode(reads=0, write_count=1, completed=1, fatal=10)
        self.assertTrue(result["terminal"]["application_reset_abort"])
        self.assertFalse(result["data_comparison_pass"])

    def test_framing_beats_simultaneous_data_mismatch(self):
        actual = list(EXPECTED);actual[2] ^= 1
        result = self.decode(actual=actual, reads=3, write_count=2, completed=4, fatal=6, malformed_slot=2)
        self.assertEqual(result["terminal"]["first_error"], 6)
        self.assertEqual(result["terminal"]["mismatch_mask"], 4)

    def test_wrong_known_expected_rejected(self):
        expected = list(EXPECTED);expected[0] ^= 1
        pages, _, _ = fixture(expected_override=expected)
        with self.assertRaises(ValueError): d.decode_samples(samples_for(pages))

    def test_record_metadata_and_masks_rejected(self):
        pages, records, summary = fixture()
        for bit in (512, 512+32, 512+64, 512+96, 512+128, 512+160+8, 512+192, 512+224+8):
            with self.subTest(bit=bit):
                bad = list(records);bad[0] ^= 1 << bit
                with self.assertRaises(ValueError): d.decode_samples(samples_for(pages_for(bad, summary)))

    def test_terminal_counters_error_and_complete_rejected(self):
        _, records, summary = fixture()
        for bit in (0, 32, 64, 96, 96+8, 96+14, 96+20, 96+24, 96+25, 96+26, 96+27, 96+28):
            with self.subTest(bit=bit):
                with self.assertRaises(ValueError): d.decode_samples(samples_for(pages_for(records, summary ^ (1 << bit))))

    def test_CSV_roundtrip_and_local_digest(self):
        pages, _, _ = fixture();text = csv_for(samples_for(pages))
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "synthetic.csv";path.write_text(text)
            result = d.decode_csv(path)
        self.assertEqual(result["CSV_sha256"], hashlib.sha256(text.encode()).hexdigest())
        self.assertFalse(result["image_GAO_boot_identity_verified"])

    def test_X_Z_unknown_width_and_nonmonotonic_CSV_rejected(self):
        pages, _, _ = fixture();text = csv_for(samples_for(pages));lines = text.splitlines()
        index = 4
        for variant in ("x", "z", "short", "time"):
            with self.subTest(variant=variant):
                bad = list(lines);time, value = bad[index].split(",")
                if variant == "time": time = "-1"
                elif variant == "short": value = value[1:]
                else: value = variant + value[1:]
                bad[index] = time + "," + value
                with self.assertRaises(ValueError): d.read_csv("\n".join(bad))


if __name__ == "__main__":
    unittest.main()
