#!/usr/bin/env python3
"""Verify the capture sidecar and bounded output from the real GL1 adapter."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile


def reject_nonfinite(value):
    raise AssertionError(f"nonfinite JSON token: {value}")


def load_frame(path):
    return json.loads(path.read_text(), parse_constant=reject_nonfinite)


with tempfile.TemporaryDirectory(prefix="groad-taau-capture-test-") as root:
    directory = Path(root) / "sequence"
    subprocess.run([sys.argv[1], str(directory)], check=True)
    assert sorted(p.name for p in directory.iterdir()) == [
        "frame-000000.gtrace", "frame-000000.json",
        "frame-000001.gtrace", "frame-000001.json",
    ]
    frames = [load_frame(directory / f"frame-{i:06d}.json")
              for i in range(2)]
    for i, frame in enumerate(frames):
        assert frame["schema"] == "groad-quake-taau-input-v1"
        assert frame["sequence_index"] == i
        assert frame["frame_id"] == i + 1
        assert frame["requested_frame_count"] == 2
        assert frame["capture_skip"] == 1
        assert frame["sequence_complete_after_this_frame"] == (i == 1)
        assert frame["pre_hud_draw_count"] == 1
        assert frame["trace_scope"] == "complete_frame"
        assert frame["previous_camera_consecutive"] is True
        assert frame["current_camera"]["frame_id"] == i + 1
        assert frame["previous_camera"]["frame_id"] == i
        assert frame["current_camera"]["jitter_pixels"] == [0, 0]
        assert frame["current_camera"]["jitter_enabled"] is False
        assert frame["depth_available"] is False
        assert frame["motion_available"] is False
        assert frame["reactive_available"] is False
        assert frame["temporal_inputs_valid"] is False
        assert frame["history_reset"] is True
        assert frame["hardware_execution_verified"] is False
    invalid_directory = Path(str(directory) + "-invalid")
    assert len(list(invalid_directory.iterdir())) == 6
    valid_frames = [load_frame(invalid_directory / f"frame-{i:06d}.json")
                    for i in range(3)]
    # Eight vector/FOV components + time + 32 matrix components, each NaN/Inf.
    frame_ids = [frame["frame_id"] for frame in valid_frames]
    assert frame_ids == [0, 83, 84], frame_ids
    assert [frame["previous_camera_consecutive"] for frame in valid_frames] == [False, False, True]
    assert valid_frames[0]["previous_camera"] is None
    assert valid_frames[1]["previous_camera"] is None
    assert valid_frames[2]["previous_camera"]["frame_id"] == 83
    assert valid_frames[2]["sequence_complete_after_this_frame"] is True
print("TAAU capture sidecars: bounded sequence, camera continuity, and invalid auxiliary planes passed.")
print("TAAU fast-math camera checks: all 82 NaN/Inf cases rejected; previous camera reset and recovered.")
