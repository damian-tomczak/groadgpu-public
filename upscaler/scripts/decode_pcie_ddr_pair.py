#!/usr/bin/env python3
"""Strict offline DPP1 page decoder. No hardware or image identity is inferred."""
import argparse
import csv
from decimal import Decimal, InvalidOperation
import hashlib
import io
import json
from pathlib import Path
import re

MAGIC = 0x44505031
BUS = "ddr_pair_pages[511:0]"
LAYOUT = "DDR1-DDM1-DDP1-five-core-v1"
A, B = 0x00100000, 0x04000000
PATTERNS = tuple(int(x, 16) for x in (
    "8385e788443bd10cf679e6ac87f68211184c8bd92632690e31f4cce6dca88290",
    "aaf5f66368de03e2d2f30dd3353d09bc63680073bfc68ddc6a28aa0188fd892d",
    "a06c53f92dd77de798d9e62c9abfb396872f164fee35451bb316c339ae0ea3cf",
    "bd497b8c11cc91c624763b565a43cf6fc22f0fc364161baddd9280bb508f9547"))
OPERATIONS = (("W", A, 0), ("R", A, 0), ("W", B, 1), ("R", A, 0),
              ("R", B, 1), ("W", B, 3), ("R", B, 3), ("W", A, 2),
              ("R", B, 3), ("R", A, 2))
READ_OPS = (1, 3, 4, 6, 8, 9)
WRITES_AT_READ = (1, 2, 2, 3, 4, 4)
MASK256 = (1 << 256) - 1


def require(value, message):
    if not value:
        raise ValueError(message)


def words(value, count):
    return [(value >> (32 * i)) & 0xffffffff for i in range(count)]


def byte_lane_masks(xor):
    byte = sum(1 << i for i in range(32) if (xor >> (8 * i)) & 255)
    lane = sum(1 << i for i in range(8) if (xor >> (32 * i)) & 0xffffffff)
    return byte, lane


def page_fields(value):
    require(type(value) is int and 0 <= value < 1 << 512, "Expected a known512-bit page")
    magic, flags = value & 0xffffffff, (value >> 32) & 0xffffffff
    require(magic == MAGIC and flags >> 24 == 1, "Wrong DPP1 magic/schema")
    require(flags & 0xfff0 == 0, "Nonzero DPP1 header reserved bits")
    index = (flags >> 16) & 255
    valid, closed, failed, complete = [bool(flags & (1 << b)) for b in range(4)]
    body = value >> 64
    if not valid:
        require(index == 0 and body == 0 and not failed and not complete,
                "Unpublished page contains a record")
    else:
        require(index < 12 and closed, "Published page has invalid index/closed flag")
    return dict(index=index, valid=valid, closed=closed, failed=failed, complete=complete, body=body)


def ordered_publication(samples):
    require(len(samples) == 512, "Expected the complete512-sample core4 export")
    parsed = [page_fields(x) for x in samples]
    published = []
    seen_valid = seen_closed = False
    for sample, page in zip(samples, parsed):
        require(not seen_closed or page["closed"], "Closed flag regressed/reset inside capture")
        seen_closed |= page["closed"]
        if not page["valid"]:
            require(not seen_valid, "Publication disappeared/reset inside capture")
            continue
        seen_valid = True
        if published:
            previous = published[-1][1]
            require(page["index"] == (previous["index"] + 1) % 12,
                    "Missing/repeated/reordered DPP1 page")
            require((page["closed"], page["failed"], page["complete"]) ==
                    (previous["closed"], previous["failed"], previous["complete"]),
                    "Publication terminal flags changed")
        published.append((sample, page))
    if not published:
        return None, {"published_samples": 0, "complete_page_sweeps": 0,
                      "closed_observed": seen_closed}
    start = next((i for i, (_, p) in enumerate(published) if p["index"] == 0), None)
    count = 0 if start is None else (len(published) - start) // 12
    require(count >= 2, "Fewer than two complete ordered12-page sweeps; unavailable evidence")
    canonical = [v for v, _ in published[start:start + 12]]
    require([p["index"] for _, p in published[start:start + 12]] == list(range(12)), "Incomplete page sweep")
    for value, page in published:
        require(value == canonical[page["index"]], "Conflicting/stale payload or summary between page sweeps")
    return [page_fields(v) for v in canonical], {
        "published_samples": len(published), "complete_page_sweeps": count,
        "leading_partial_sweep_samples": start,
        "trailing_partial_sweep_samples": (len(published) - start) % 12,
        "unpublished_leading_samples": len(samples) - len(published),
        "all_published_pages_match_immutable_sweep": True}


def decode_record(raw, slot, valid):
    actual, expected = raw & MASK256, (raw >> 256) & MASK256
    w = words(raw >> 512, 8)
    if not valid:
        require(raw == 0, "Unrecorded read slot contains data")
        return {"slot": slot, "valid": False}
    op = READ_OPS[slot]
    _, address, pattern_id = OPERATIONS[op]
    require(w[0] == address, "Read address differs from fixed operation sequence")
    require(w[1] >> 26 == 0 and w[1] & 65535 == 0x2000 | op and
            (w[1] >> 16) & 15 == op and (w[1] >> 20) & 15 == slot and
            (w[1] >> 24) & 3 == pattern_id, "Wrong read tag/operation/slot/pattern metadata")
    require(expected == PATTERNS[pattern_id], "Wrong independent expected pattern")
    require(w[2] == WRITES_AT_READ[slot] and w[3] == slot + 1, "Wrong read acceptance counters")
    require(w[5] >> 15 == 0 and w[7] >> 8 == 0, "Nonzero record reserved bits")
    flag = w[5]
    flags = {name: bool(flag & (1 << b)) for b, name in enumerate(
        ("valid", "mismatch", "last", "calibrated", "DMA_fault", "app_reset",
         "read_valid", "read_ready", "status_valid", "status_ready"))}
    phase, malformed = (flag >> 10) & 15, bool(flag & (1 << 14))
    require(flags["valid"] and flags["calibrated"] and flags["read_valid"] and flags["read_ready"] and
            not flags["DMA_fault"] and not flags["app_reset"] and not flags["status_valid"] and
            not flags["status_ready"] and phase == 3, "Invalid accepted-read qualification")
    require(malformed == (w[4] != 0xffffffff or not flags["last"]), "Framing flag/keep/last disagree")
    xor = actual ^ expected
    require(flags["mismatch"] == bool(xor), "Data mismatch flag disagrees with raw data")
    byte_mask, lane_mask = byte_lane_masks(xor)
    require((w[6], w[7]) == (byte_mask, lane_mask), "Bad-byte/lane masks disagree with raw XOR")
    lanes = words(xor, 8)
    return dict(slot=slot, valid=True, operation=op, address=f"0x{address:08x}",
                tag=0x2000 | op, pattern_id=pattern_id, write_beats=w[2], read_beats=w[3],
                actual=f"{actual:064x}", expected=f"{expected:064x}", XOR=f"{xor:064x}",
                flags=flags, phase=phase, malformed_framing=malformed, keep=f"0x{w[4]:08x}",
                bad_byte_mask=f"0x{byte_mask:08x}", bad_lane_mask=f"0x{lane_mask:02x}",
                uniform32bit_XOR=lanes[0] if len(set(lanes)) == 1 else None)


def decode_terminal(raw, pages, records):
    w = words(raw, 4)
    first_error, abort = w[3] & 15, (w[3] >> 4) & 15
    valid_mask, mismatch_mask = (w[3] >> 8) & 63, (w[3] >> 14) & 63
    completed = (w[3] >> 20) & 15
    complete, failed, passed, reset_abort = [bool(w[3] & (1 << b)) for b in range(24, 28)]
    phase = w[3] >> 28
    require(first_error <= 10 and abort <= 10 and abort != 5 and completed <= 10,
            "Unknown terminal code/operation count")
    require(w[0] <= 4 and w[1] <= 6 and valid_mask == (1 << w[1]) - 1,
            "Terminal read/write counters or valid mask invalid")
    actual_mismatch_mask = sum(1 << i for i, r in enumerate(records) if r["valid"] and r["flags"]["mismatch"])
    require(mismatch_mask == actual_mismatch_mask and mismatch_mask & ~valid_mask == 0,
            "Terminal mismatch mask differs from observations")
    require(complete == pages[0]["complete"] and failed == pages[0]["failed"], "Header/summary terminal flags differ")
    require(reset_abort == (abort == 10), "Reset-abort flag/code disagree")
    require(failed == bool(first_error) and passed == (complete and not failed), "Terminal PASS/FAIL/error disagree")
    require(phase == (6 if failed else 5), "Wrong terminal phase")
    require(complete == (completed == 10), "Complete flag/completed operations disagree")
    if complete:
        require((w[0], w[1], valid_mask) == (4, 6, 63) and abort == 0,
                "Complete record lacks all expected beats or contains an abort")
    else:
        require(abort != 0 and failed, "Partial terminal has no explicit fatal abort")
        before = OPERATIONS[:completed]
        prior_w, prior_r = sum(o[0] == "W" for o in before), sum(o[0] == "R" for o in before)
        current = OPERATIONS[completed][0]
        require(w[0] in (prior_w, prior_w + (current == "W")) and
                w[1] in (prior_r, prior_r + (current == "R")), "Partial counters exceed current operation")
    record_errors = [(6 if r["malformed_framing"] else 5, r) for r in records
                     if r["valid"] and (r["malformed_framing"] or r["flags"]["mismatch"])]
    malformed_records = [r for r in records if r["valid"] and r["malformed_framing"]]
    if malformed_records:
        first_framing = malformed_records[0]
        require(abort == 6 and not complete and w[1] == first_framing["slot"] + 1 and
                completed == first_framing["operation"], "Probe continued after fatal read framing")
    if first_error == 0:
        require(abort == 0 and w[2] == 0 and not record_errors, "Clean terminal contains an error")
    elif first_error in (5, 6):
        require(record_errors and record_errors[0][0] == first_error and
                int(record_errors[0][1]["address"], 16) == w[2], "First data/framing error priority/address changed")
        if first_error == 6:
            require(abort == 6, "Framing error must abort")
    else:
        require(abort == first_error and not record_errors and w[2] in (0, A, B),
                "First fatal error inconsistent with retained observations")
    require(abort != 0 or complete, "Nonfatal experiment did not reach completion")
    if first_error == 5 and abort == 0:
        require(complete and mismatch_mask, "Data mismatch alone must retain the completed reverse order")
    return dict(write_beats=w[0], read_beats=w[1], first_bad_address=f"0x{w[2]:08x}",
                first_error=first_error, abort_code=abort, valid_read_mask=valid_mask,
                mismatch_mask=mismatch_mask, completed_operations=completed, complete=complete,
                failed=failed, passed=passed, application_reset_abort=reset_abort, terminal_phase=phase)


def classify(records, terminal):
    if not terminal["complete"] or terminal["abort_code"]:
        return {"result": "fatal-or-incomplete-unavailable-for-pair-classification",
                "alias_or_uniform_XOR_claimed": False}
    actual = [int(r["actual"], 16) for r in records]
    expected = [int(r["expected"], 16) for r in records]
    alias = [PATTERNS[i] for i in (0, 1, 1, 3, 2, 2)]
    xors = [a ^ e for a, e in zip(actual, expected)]
    uniform = [r["uniform32bit_XOR"] for r in records]
    good = actual == expected
    last_writer = actual == alias
    uniform32 = uniform[0] is not None and uniform[0] != 0 and len(set(uniform)) == 1
    common256 = xors[0] != 0 and len(set(xors)) == 1
    result = ("independent-values-observed" if good else "consistent-with-last-writer-alias-pattern" if last_writer else
              "consistent-with-uniform32bit-XOR" if uniform32 else "consistent-with-common256bit-XOR" if common256 else
              "data-mismatch-not-classified")
    return {"result": result, "all_independent_expected_values_observed": good,
            "consistent_with_last_writer_alias_pattern": last_writer,
            "consistent_with_uniform32bit_XOR": uniform32,
            "uniform32bit_XOR": f"0x{uniform[0]:08x}" if uniform32 else None,
            "consistent_with_common256bit_XOR": common256,
            "common256bit_XOR": f"{xors[0]:064x}" if common256 else None,
            "physical_root_cause_proved": False}


def decode_samples(samples):
    pages, sweeps = ordered_publication(samples)
    if pages is None:
        return {"result": "pair-record-unpublished-unavailable", "publication": sweeps,
                "data_comparison_pass": False, "DDR_hardware_qualified": False}
    summaries = [pages[i]["body"] >> 320 for i in range(1, 12, 2)]
    require(len(set(summaries)) == 1, "Terminal summary differs across odd pages")
    summary = summaries[0]
    valid_mask = (summary >> (3 * 32 + 8)) & 63
    records = [decode_record(pages[2*i]["body"] | ((pages[2*i+1]["body"] & ((1 << 320)-1)) << 448),
                             i, bool(valid_mask & (1 << i))) for i in range(6)]
    terminal = decode_terminal(summary, pages, records)
    analysis = classify(records, terminal)
    return {"result": "pair-terminal-record-decoded", "schema": "DPP1-v1-512pages",
            "publication": sweeps, "terminal": terminal, "observations": records, "classification": analysis,
            "data_comparison_pass": terminal["passed"], "DDR_hardware_qualified": False,
            "image_GAO_boot_identity_verified": False,
            "limitations": ["Offline page syntax/content checks do not bind the CSV to an actual image, GAO ID, boot or capture receipt.",
                "Independent fixed expected values and write-order observations discriminate patterns, not a physical alias or XOR cause.",
                "No physical timing/CDC qualification or full-memory test is established. Original affine DDM1 interpretation is not used."]}


def read_csv(text):
    require(text.count("Groups:") == text.count("Data:") == 1, "Missing/duplicate GAO CSV sections")
    group, data = text.split("Data:", 1)
    lines = [x.strip() for x in group.split("Groups:", 1)[1].splitlines() if x.strip()]
    require(len(lines) == 1, "Expected one core4 page group")
    cells = [x.strip() for x in next(csv.reader([lines[0]]))]
    while cells and not cells[-1]:
        cells.pop()
    require(cells == [BUS + " ="] + [f"ddr_pair_pages[{b}]" for b in reversed(range(512))],
            "Wrong/missing/reordered core4 probes")
    rows = list(csv.reader(io.StringIO(data.strip()), skipinitialspace=True))
    require(bool(rows), "Missing CSV data header")
    header = [x.strip() for x in rows.pop(0)]
    while header and not header[-1]:
        header.pop()
    require(len(header) == 2 and re.fullmatch(r"time unit: (ns|us|ms|s)", header[0]) and header[1] == BUS,
            "Wrong CSV data columns")
    values, previous = [], None
    for row in rows:
        row = [x.strip() for x in row]
        while row and not row[-1]:
            row.pop()
        if not row:
            continue
        require(len(row) == 2 and re.fullmatch(r"[0-9A-Fa-f]{128}", row[1]), "Missing/unknown/X/Z/wrong-width core4 sample")
        try:
            stamp = Decimal(row[0])
        except InvalidOperation:
            raise ValueError("Invalid CSV timestamp") from None
        require(stamp.is_finite() and stamp >= 0 and (previous is None or stamp > previous), "Invalid/nonincreasing CSV time")
        previous = stamp
        values.append(int(row[1], 16))
    return values


def decode_csv(path):
    path = Path(path)
    require(path.is_file() and not path.is_symlink() and path.stat().st_size <= 2 * 1024 * 1024,
            "Require a bounded regular local CSV")
    raw = path.read_bytes()
    result = decode_samples(read_csv(raw.decode("utf-8")))
    return {"capture_layout": LAYOUT, "CSV_sha256": hashlib.sha256(raw).hexdigest(),
            "sample_count": 512, **result}


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--csv", type=Path, required=True)
    p.add_argument("--output", type=Path, required=True)
    args = p.parse_args()
    result = decode_csv(args.csv)
    with args.output.open("x") as f:
        json.dump(result, f, indent=2)
        f.write("\n")
    print(json.dumps({"result": result["result"], "classification": result.get("classification", {}).get("result"),
                      "data_comparison_pass": result["data_comparison_pass"], "image_identity_verified": False}))
