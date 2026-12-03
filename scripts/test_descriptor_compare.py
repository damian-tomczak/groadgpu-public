#!/usr/bin/env python3
"""Host-only tests of GDES parsing and full-record descriptor comparison."""

import contextlib
import importlib.util
import io
import json
from pathlib import Path
import struct
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location(
    "descriptor_compare", ROOT / "host/linux/groad_descriptor_compare.py")
compare_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(compare_module)


def fixture(slots=(0, 16, 0), count=35, stage_trace=False):
    data = bytearray(0x31000 + len(slots) * 256)
    compare_module.HEADER.pack_into(data, 0, 0x53454447, 1, 64, 15, 0,
                                   7, 0xc1000000, 0xc2000000,
                                   count, len(slots), len(slots) * 256,
                                   0xf009a if stage_trace else 0xf0099, 0)
    descs = [struct.pack("<QHHI", 0xc2000000 + i * 4096, 64, 64, 0x80010001)
             for i in range(count)]
    table = b"".join(descs)
    for offset in (0x1000, 0x11000, 0x21000):
        data[offset:offset + len(table)] = table
    payload = bytearray()
    cache = {}
    for i, slot in enumerate(slots):
        base = 0x31000 + i * 256
        struct.pack_into("<I", data, base + 76, slot)
        data[base + 12] = 2
        data[base + 144:base + 160] = descs[slot]
        if stage_trace:
            old = cache.get(slot % 16)
            hit = old == slot
            flags = 0x543 | (4 if old is not None else 0) | (8 if hit else 0x2b0)
            struct.pack_into("<IIHHIQII", data, base + 160,
                             compare_module.DTR_MAGIC, i, slot, old or 0, flags,
                             0 if hit else 0xc1000000 + slot * 16,
                             0 if hit else 0x40040000,
                             (slot << 16) | (0 if hit else 0x400))
            if old is not None:
                data[base + 192:base + 208] = descs[old]
            if not hit:
                data[base + 208:base + 224] = descs[slot]
                data[base + 224:base + 240] = descs[slot]
            data[base + 240:base + 256] = descs[slot]
            cache[slot % 16] = slot
        payload += bytes(96) + struct.pack("<IIII", 0, 0, (slot << 4) | 1, 0)
    digest = 1469598103934665603
    for byte in payload:
        digest = ((digest ^ byte) * 1099511628211) & ((1 << 64) - 1)
    geometry = bytearray(struct.pack("<IHH6IQQ4I", 0x4f454747, 3, 64,
                                    2, 0, 112, 1280, 720, len(slots),
                                    7, digest, 2, 640, 360, 0) + payload)
    return data, geometry


class DescriptorTests(unittest.TestCase):
    def check(self, data, geo, expected):
        with tempfile.TemporaryDirectory(prefix="groad-descriptors-") as tmp:
            capture = Path(tmp) / "fpga.gdesc"
            geometry = Path(tmp) / "fpga.ggeo"
            capture.write_bytes(data)
            geometry.write_bytes(geo)
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(compare_module.compare(capture, geometry), expected)
            return json.loads((Path(tmp) / "fpga-descriptors.json").read_text())

    def test_all_slots_and_last_triangle(self):
        data, geo = fixture(tuple(range(4096)) + (0,), count=4096)
        self.check(data, geo, 0)
        data[-256 + 144:-256 + 160] = data[0x1100:0x1110]
        report = self.check(data, geo, 1)
        self.assertEqual(len(report["mismatches"]), 1)
        self.assertEqual(report["mismatches"][0]["triangle"], 4096)
        self.assertEqual(report["mismatches"][0]["matches_slots"], [16])

    def test_each_table_stage(self):
        for name, offset in (("before", 0x11000), ("after", 0x21000)):
            data, geo = fixture()
            data[offset + 16 * 34] ^= 1
            report = self.check(data, geo, 1)
            self.assertEqual(report["mismatches"][0]["stage"], name)
            self.assertEqual(report["mismatches"][0]["slot"], 34)

    def test_geometry_identity_and_hash(self):
        for offset in (32, 100):
            data, geo = fixture()
            geo[offset] ^= 1
            self.assertTrue(self.check(data, geo, 1)["geometry_error"])

    def test_partial_capture(self):
        data, geo = fixture()
        struct.pack_into("<Ii", data, 8, 3, -5)
        struct.pack_into("<I", data, 48, 0)
        report = self.check(data[:0x31000], geo, 1)
        self.assertEqual(set(report["files_sha256"]),
                         {"fpga-descriptors-expected.bin", "fpga-descriptors-before.bin"})

    def test_empty_capture(self):
        self.check(*fixture((), 0), 0)

    def test_invalid_header_and_length(self):
        data, _ = fixture()
        for length in (0, 63, 0x31000, len(data) - 1):
            with self.assertRaises(ValueError):
                compare_module.parse_capture(data[:length])
        for offset, value in ((0, 0), (8, 31), (40, 4097), (44, 262145), (48, 0), (56, 1)):
            invalid = bytearray(data)
            struct.pack_into("<I", invalid, offset, value)
            with self.assertRaises(ValueError):
                compare_module.parse_capture(invalid)

    def test_index_and_enable(self):
        for offset in (0x3100c, 0x3104c):
            data, geo = fixture()
            data[offset] ^= 2
            report = self.check(data, geo, 1)
            self.assertEqual(report["mismatches"][0]["stage"], "setup-index")

    def test_stage_trace_hits_misses_collisions(self):
        data, geo = fixture((0, 0, 16, 16, 0, 0), stage_trace=True)
        report = self.check(data, geo, 0)
        self.assertTrue(report["stage_trace_available"])
        self.assertEqual(len(report["stage_observations"]), 6)
        rebind = report["stage_observations"][4]
        self.assertEqual(rebind["cache_tag"], 16)
        self.assertFalse(rebind["events"]["cache_hit"])
        self.assertTrue(rebind["events"]["raw_response"])
        self.assertEqual(rebind["matches_slots"]["commit"], [0])

    def test_precision_flag_is_separate_from_texture_slot(self):
        data, geo = fixture((0, 16, 4095), count=4096, stage_trace=True)
        struct.pack_into("<I", data, 52, 0x000f009f)
        for triangle, slot in ((1, 16), (2, 4095)):
            struct.pack_into("<I", data, 0x31000 + triangle * 256 + 76,
                             slot | 0x1000)
        report = self.check(data, geo, 0)
        self.assertTrue(report["setup_precision_available"])
        self.assertEqual(report["setup_precision"], [
            dict(triangle=0, texture_slot=0, varying_fraction_bits=8, color_fraction_bits=0),
            dict(triangle=1, texture_slot=16, varying_fraction_bits=16, color_fraction_bits=0),
            dict(triangle=2, texture_slot=4095, varying_fraction_bits=16, color_fraction_bits=0),
        ])
        self.assertEqual([o["lookup_index"] for o in report["stage_observations"]],
                         [0, 16, 4095])

    def test_precision_does_not_hide_invalid_reserved_bits(self):
        for version, flag in ((0x000f009d, 0x1000), (0x000e0097, 0x1000),
                              (0x000f009f, 0x2000), (0x000f00a1, 0x2000),
                              (0x000e0098, 0x2000), (0x000f00a2, 0x4000),
                              (0x000e0099, 0x1000), (0x000e0099, 0x4000),
                              (0x001000a2, 0x2000)):
            with self.subTest(version=hex(version), flag=hex(flag)):
                data, geo = fixture(stage_trace=True)
                struct.pack_into("<I", data, 52, version)
                struct.pack_into("<I", data, 0x31000 + 76, flag)
                report = self.check(data, geo, 1)
                self.assertEqual({m["stage"] for m in report["mismatches"]},
                                 {"setup-metadata"})

    def test_color_fraction_is_independent_of_texture_precision(self):
        for version, uv_boost in ((0x000f00a2, True), (0x000f00a3, True),
                                  (0x000e0099, False), (0x000e009a, False)):
            with self.subTest(version=hex(version)):
                slots = (0, 16, 0, 16)
                data, geo = fixture(slots, stage_trace=True)
                struct.pack_into("<I", data, 52, version)
                for triangle, slot in enumerate(slots):
                    flags = (0x2000 if triangle in (0, 3) else 0)
                    flags |= 0x1000 if uv_boost and triangle % 2 else 0
                    struct.pack_into("<I", data, 0x31000 + triangle * 256 + 76,
                                     slot | flags)
                report = self.check(data, geo, 0)
                self.assertTrue(report["setup_color_fractional_available"])
                self.assertEqual(report["setup_precision_available"], uv_boost)
                self.assertEqual([p["color_fraction_bits"] for p in report["setup_precision"]],
                                 [8, 0, 0, 8])
                self.assertEqual([p["varying_fraction_bits"] for p in report["setup_precision"]],
                                 [8, 16 if uv_boost else 8, 8, 16 if uv_boost else 8])
                self.assertEqual([p["texture_slot"] for p in report["setup_precision"]],
                                 list(slots))

    def test_color_fraction_is_valid_for_untextured_triangles(self):
        data, geo = fixture((0,), count=1, stage_trace=True)
        struct.pack_into("<I", data, 52, 0x000f00a2)
        base = 0x31000
        data[base + 12] = 0
        struct.pack_into("<I", data, base + 76, 0x2000)
        data[base + 144:base + 256] = bytes(112)
        struct.pack_into("<IIHHIQII", data, base + 160,
                         compare_module.DTR_MAGIC, 0, 0, 0, 0x401, 0, 0, 0)
        struct.pack_into("<I", geo, 64 + 104, 0)
        digest = 1469598103934665603
        for byte in geo[64:]:
            digest = ((digest ^ byte) * 1099511628211) & ((1 << 64) - 1)
        struct.pack_into("<Q", geo, 40, digest)
        report = self.check(data, geo, 0)
        self.assertEqual(report["setup_precision"][0]["color_fraction_bits"], 8)
        # UV precision remains texture-only, independently of the color flag.
        struct.pack_into("<I", data, base + 76, 0x3000)
        report = self.check(data, geo, 1)
        self.assertEqual({m["stage"] for m in report["mismatches"]}, {"setup-metadata"})

    def test_stage_trace_injected_boundary_faults(self):
        for offset, stage in ((160, "missing"), (164, "metadata"),
                              (176, "axi-address"), (184, "axi-metadata"),
                              (208, "raw-table"), (224, "skid-transfer"),
                              (240, "commit-transfer"), (144, "setup-transfer")):
            with self.subTest(stage=stage):
                data, geo = fixture(stage_trace=True)
                data[0x31000 + 2 * 256 + offset] ^= 1
                report = self.check(data, geo, 1)
                self.assertIn("observer-" + stage, {m["stage"] for m in report["mismatches"]})

    def test_stage_trace_stale_response_not_blame_cache(self):
        data, geo = fixture(stage_trace=True)
        base = 0x31000 + 2 * 256
        slot16 = data[0x1100:0x1110]
        for offset in (144, 208, 224, 240):
            data[base + offset:base + offset + 16] = slot16
        report = self.check(data, geo, 1)
        self.assertEqual({m["stage"] for m in report["mismatches"]},
                         {"setup-descriptor", "observer-raw-table"})

    def test_stage_trace_bad_cache_tag_payload(self):
        data, geo = fixture((0, 0), stage_trace=True)
        base = 0x31000 + 256
        for offset in (144, 192, 240):
            data[base + offset:base + offset + 16] = data[0x1100:0x1110]
        report = self.check(data, geo, 1)
        self.assertEqual({m["stage"] for m in report["mismatches"]},
                         {"setup-descriptor", "observer-cache-tag-data"})

    def test_stage_trace_missing_and_duplicate_events(self):
        for bit in (4, 5, 6, 7, 8, 9, 10, 11):
            data, geo = fixture(stage_trace=True)
            base = 0x31000 + 2 * 256 + 172
            flags = struct.unpack_from("<I", data, base)[0]
            struct.pack_into("<I", data, base, flags ^ (1 << bit))
            self.check(data, geo, 1)

    def test_stage_trace_untextured_no_stale_data(self):
        data, _ = fixture(stage_trace=True)
        record = bytearray(256)
        struct.pack_into("<IIHHIQII", record, 160, compare_module.DTR_MAGIC,
                         9, 16, 0, 0x401, 0, 0, 0)
        table = [data[0x1000 + i * 16:0x1010 + i * 16] for i in range(35)]
        mismatches = []
        compare_module.compare_stages(record, 9, 16, False, table, 0xc1000000, mismatches)
        self.assertEqual(mismatches, [])
        record[208] = 1
        compare_module.compare_stages(record, 9, 16, False, table, 0xc1000000, mismatches)
        self.assertEqual(mismatches[0]["stage"], "observer-untextured-raw")


if __name__ == "__main__":
    unittest.main()
