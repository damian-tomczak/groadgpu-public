#!/usr/bin/env python3
"""Compare complete job-scoped KMD/DDR descriptor snapshots and setup records."""

import argparse
import hashlib
import json
from pathlib import Path
import struct
import sys

HEADER = struct.Struct("<IHHIiQQQIIIIQ")
TABLE_OFFSETS = {"expected": 0x1000, "before": 0x11000, "after": 0x21000}
TABLE_FLAGS = {"expected": 1, "before": 2, "after": 4}
SETUP_OFFSET = 0x31000
DTR_MAGIC = 0x31525444
DTR_FLAGS = {"record": 0, "textured": 1, "cache_valid": 2, "cache_hit": 3,
             "ar": 4, "response": 5, "commit": 6, "refill": 7,
             "lookup": 8, "raw_response": 9, "setup": 10, "duplicate": 11}


def has_stage_trace(raster):
    return ((raster >> 16 == 0xf and raster & 0xffff >= 0x9a) or
            (raster >> 16 == 0xe and raster & 0xffff >= 0x94))


def has_precision_boost(raster):
    return raster >> 16 == 0xf and raster & 0xffff >= 0x9f


def has_color_fractional(raster):
    return ((raster >> 16 == 0xf and raster & 0xffff >= 0xa2) or
            (raster >> 16 == 0xe and raster & 0xffff >= 0x99))


def compare_stages(record, triangle, slot, textured, table, table_addr, mismatches):
    """Check each observed boundary independently; do not infer a cache fault."""
    magic, sequence, index, tag, flags, addr, ar_info, r_info = struct.unpack_from(
        "<IIHHIQII", record, 160)
    observed = dict(triangle=triangle, sequence=sequence, lookup_index=index,
                    cache_tag=tag, flags=hex(flags), araddr=hex(addr),
                    arid=ar_info & 255, arlen=(ar_info >> 8) & 255,
                    arsize=(ar_info >> 16) & 7,
                    raw_rid=(ar_info >> 20) & 255, raw_rresp=(ar_info >> 28) & 3,
                    raw_rlast=bool(ar_info & (1 << 30)),
                    response_id=r_info & 255, response_resp=(r_info >> 8) & 3,
                    response_last=bool(r_info & (1 << 10)),
                    commit_index=(r_info >> 16) & 4095)
    seen = {name: bool(flags & (1 << bit)) for name, bit in DTR_FLAGS.items()}
    observed["events"] = seen
    payloads = {name: record[offset:offset + 16] for name, offset in
                (("cache", 192), ("raw", 208), ("response", 224), ("commit", 240),
                 ("setup", 144))}
    observed.update({name: value.hex() for name, value in payloads.items()})
    observed["matches_slots"] = {name: [i for i, d in enumerate(table) if d == value]
                                 for name, value in payloads.items()}

    def fail(stage, **details):
        mismatches.append(dict(stage="observer-" + stage, triangle=triangle,
                               slot=slot, **details))

    def equal(stage, actual, expected):
        if actual != expected:
            fail(stage, actual=actual.hex(), expected=expected.hex())

    if magic != DTR_MAGIC:
        fail("missing", magic=hex(magic))
        return observed
    if (flags & ~0xfff or ar_info & 0x80080000 or r_info & 0xf000f800 or
            sequence != triangle or index != slot or not seen["record"] or
            not seen["setup"] or seen["textured"] != textured or seen["duplicate"]):
        fail("metadata", sequence=sequence, index=index, flags=hex(flags))
    if seen["lookup"] != textured:
        fail("lookup-event")
    if seen["cache_hit"] != (seen["cache_valid"] and tag == index):
        fail("hit-decision", tag=tag, index=index, valid=seen["cache_valid"],
             hit=seen["cache_hit"])
    if seen["cache_valid"]:
        if tag >= len(table):
            fail("cache-tag", tag=tag)
        else:
            equal("cache-tag-data", payloads["cache"], table[tag])
    elif tag or payloads["cache"] != bytes(16):
        fail("invalid-cache-payload")
    if not textured:
        if flags != (1 | (1 << 10)) or addr or ar_info or r_info:
            fail("untextured-events", flags=hex(flags))
        for name, payload in payloads.items():
            equal("untextured-" + name, payload, bytes(16))
        return observed
    if slot >= len(table):
        fail("out-of-table")
        return observed

    miss = not seen["cache_hit"]
    if (not seen["commit"] or seen["ar"] != miss or seen["raw_response"] != miss or
            seen["response"] != miss or seen["refill"] != miss):
        fail("events", flags=hex(flags))
    if observed["commit_index"] != slot:
        fail("commit-index", actual=observed["commit_index"])
    if miss:
        if addr != table_addr + slot * 16:
            fail("axi-address", actual=hex(addr), expected=hex(table_addr + slot * 16))
        if (observed["arlen"] != 0 or observed["arsize"] != 4 or
                observed["raw_rid"] != observed["arid"] or
                observed["response_id"] != observed["arid"] or
                observed["raw_rresp"] or observed["response_resp"] or
                not observed["raw_rlast"] or not observed["response_last"]):
            fail("axi-metadata", ar_info=hex(ar_info), response_info=hex(r_info))
        equal("raw-table", payloads["raw"], table[slot])
        equal("skid-transfer", payloads["response"], payloads["raw"])
    elif (addr or ar_info or r_info & 0xffff or
          payloads["raw"] != bytes(16) or payloads["response"] != bytes(16)):
        fail("hit-stale-response")
    equal("commit-transfer", payloads["commit"],
          payloads["response"] if miss else payloads["cache"])
    equal("setup-transfer", payloads["setup"], payloads["commit"])
    return observed


def parse_capture(data):
    if len(data) < HEADER.size:
        raise ValueError("short GDES header")
    (magic, version, header_size, flags, result, cookie, table, texture,
     count, triangles, setup_bytes, raster, reserved) = HEADER.unpack_from(data)
    if (magic != 0x53454447 or version != 1 or header_size != HEADER.size or
            reserved or not cookie or flags & ~15 or not flags & 1 or result > 0 or
            (result == 0 and flags != 15) or (flags & 4 and not flags & 2) or
            (flags & 8 and not flags & 4) or count > 4096 or triangles > 262144 or
            setup_bytes != (triangles * 256 if flags & 8 else 0)):
        raise ValueError("invalid/incompatible GDES metadata")
    if len(data) != SETUP_OFFSET + setup_bytes:
        raise ValueError("incomplete GDES file (exact captured size required)")
    return dict(flags=flags, result=result, user_cookie=cookie,
                table_vram=hex(table), texture_vram=hex(texture),
                descriptor_count=count, primitive_count=triangles,
                setup_bytes=setup_bytes, raster_version=hex(raster))


def read_geometry(path, meta):
    data = Path(path).read_bytes()
    if len(data) < 64:
        raise ValueError("short GGEO header")
    (magic, version, size, backend, flags, stride, width, height, count,
     cookie, digest, scale, rw, rh, reserved) = struct.unpack_from("<IHH6IQQ4I", data)
    if (magic != 0x4f454747 or version != 3 or size != 64 or backend != 2 or
            flags or stride != 112 or reserved or not width or not height or
            scale not in (1, 2) or rw != width // scale or rh != height // scale or
            cookie != meta["user_cookie"] or count != meta["primitive_count"] or
            len(data) != 64 + count * stride):
        raise ValueError("GGEO does not match the captured job/geometry layout")
    checksum = 1469598103934665603
    for byte in data[64:]:
        checksum = ((checksum ^ byte) * 1099511628211) & ((1 << 64) - 1)
    if checksum != digest:
        raise ValueError("GGEO payload hash mismatch")
    return data


def compare(capture_path, geometry_path):
    capture_path = Path(capture_path)
    data = capture_path.read_bytes()
    meta = parse_capture(data)
    prefix = capture_path.with_suffix("")
    tables = {}
    files = {}
    mismatches = []
    observations = []
    setup_precision = []
    stage_trace = has_stage_trace(int(meta["raster_version"], 16))
    precision_available = has_precision_boost(int(meta["raster_version"], 16))
    color_fractional_available = has_color_fractional(int(meta["raster_version"], 16))

    def save(suffix, payload):
        path = Path(str(prefix) + suffix)
        path.write_bytes(payload)
        files[path.name] = hashlib.sha256(payload).hexdigest()

    print(f"Descriptor capture: cookie={meta['user_cookie']} "
          f"raster={meta['raster_version']} table={meta['table_vram']} "
          f"texture_heap={meta['texture_vram']} count={meta['descriptor_count']} "
          f"stages=0x{meta['flags']:x} result={meta['result']}")
    for name, offset in TABLE_OFFSETS.items():
        if not meta["flags"] & TABLE_FLAGS[name]:
            print(f"Descriptor {name}: NOT CAPTURED")
            continue
        payload = data[offset:offset + meta["descriptor_count"] * 16]
        tables[name] = [payload[i:i + 16] for i in range(0, len(payload), 16)]
        save(f"-descriptors-{name}.bin", payload)
        for slot in (0, 16):
            if slot < len(tables[name]):
                print(f"Descriptor {name} slot={slot}: {tables[name][slot].hex()}")
    for name in ("before", "after"):
        for slot, actual in enumerate(tables.get(name, [])):
            expected = tables["expected"][slot]
            if actual != expected:
                mismatches.append(dict(stage=name, slot=slot,
                                       expected=expected.hex(), actual=actual.hex()))

    geometry_error = None
    if meta["flags"] & 8:
        setup = data[SETUP_OFFSET:]
        save("-setup.bin", setup)
        try:
            geometry = read_geometry(geometry_path, meta)
        except (OSError, ValueError) as error:
            geometry_error = str(error)
        else:
            for triangle in range(meta["primitive_count"]):
                prim_flags = struct.unpack_from("<I", geometry, 64 + triangle * 112 + 104)[0]
                slot = (prim_flags >> 4) & 0xfff
                textured = bool(prim_flags & 1)
                base = triangle * 256
                setup_metadata = struct.unpack_from("<I", setup, base + 76)[0]
                setup_slot = setup_metadata & 0xfff
                boost = precision_available and bool(setup_metadata & 0x1000)
                color_fractional = color_fractional_available and bool(setup_metadata & 0x2000)
                setup_textured = bool(setup[base + 12] & 2)
                allowed_metadata = 0x1fff if precision_available else 0xfff
                if color_fractional_available:
                    allowed_metadata |= 0x2000
                if setup_metadata & ~allowed_metadata or (boost and not setup_textured):
                    mismatches.append(dict(stage="setup-metadata", triangle=triangle,
                                           raw=hex(setup_metadata)))
                setup_precision.append(dict(triangle=triangle, texture_slot=setup_slot,
                                            varying_fraction_bits=16 if boost else 8,
                                            color_fraction_bits=8 if color_fractional else 0))
                if setup_slot != slot or setup_textured != textured:
                    mismatches.append(dict(stage="setup-index", triangle=triangle,
                                           slot=slot, actual_slot=setup_slot,
                                           textured=textured, actual_textured=setup_textured))
                if stage_trace:
                    observations.append(compare_stages(
                        setup[base:base + 256], triangle, slot, textured,
                        tables["expected"], int(meta["table_vram"], 16), mismatches))
                if not textured:
                    continue
                actual = setup[base + 144:base + 160]
                if slot >= len(tables["expected"]):
                    mismatches.append(dict(stage="setup-out-of-table", triangle=triangle, slot=slot))
                elif actual != tables["expected"][slot]:
                    aliases = [i for i, value in enumerate(tables["expected"]) if value == actual]
                    mismatches.append(dict(stage="setup-descriptor", triangle=triangle,
                                           slot=slot, matches_slots=aliases,
                                           expected=tables["expected"][slot].hex(), actual=actual.hex()))
    else:
        geometry_error = "setup NOT CAPTURED"

    meta.update(files_sha256=files, capture_sha256=hashlib.sha256(data).hexdigest(),
                mismatches=mismatches, geometry_error=geometry_error,
                setup_precision_available=precision_available,
                setup_color_fractional_available=color_fractional_available,
                setup_precision=setup_precision,
                stage_trace_available=stage_trace, stage_observations=observations)
    Path(str(prefix) + "-descriptors.json").write_text(json.dumps(meta, indent=2) + "\n")
    for mismatch in mismatches[:64]:
        print("Descriptor mismatch: " + json.dumps(mismatch, sort_keys=True))
    if len(mismatches) > 64:
        print("All remaining mismatches are recorded in descriptors.json.")
    if geometry_error:
        print("Descriptor geometry check: " + geometry_error)
    for stage in ("before", "after", "setup-index", "setup-metadata", "setup-out-of-table", "setup-descriptor"):
        print(f"Descriptor {stage} mismatches: {sum(m['stage'] == stage for m in mismatches)}")
    if stage_trace:
        bad_triangles = {m["triangle"] for m in mismatches if "triangle" in m}
        for observation in [o for o in observations if o["triangle"] in bad_triangles][:16]:
            print("Descriptor stage observation: " + json.dumps(observation, sort_keys=True))
        print(f"Descriptor stage trace: checked={len(observations)} "
              f"mismatches={sum(m['stage'].startswith('observer-') for m in mismatches)}; "
              "all observations saved in descriptors.json")
    else:
        print("Descriptor stage trace: unavailable in this raster version; "
              "requires Fury 0x000f009a or standard 0x000e0094.")
    print(f"Descriptor comparison: {meta['descriptor_count']} slots, "
          f"{meta['primitive_count']} setup records; all records checked when capture is complete.")
    return 1 if mismatches or geometry_error or meta["result"] or meta["flags"] != 15 else 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture")
    parser.add_argument("geometry")
    args = parser.parse_args()
    try:
        sys.exit(compare(args.capture, args.geometry))
    except (OSError, ValueError) as error:
        print(f"Descriptor comparison failed: {error}", file=sys.stderr)
        sys.exit(2)
