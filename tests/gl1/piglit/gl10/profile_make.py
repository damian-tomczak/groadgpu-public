"""Emit Make rules for the pinned OpenGL 1.0 profile after verifying its sources."""
import hashlib
import json
from pathlib import Path
import re
import sys


def profile_rules(manifest):
    profile = json.loads(manifest.read_text())
    cases = profile["cases"]
    ids = [case["id"] for case in cases]
    if len(ids) != 50 or len(set(ids)) != 50:
        raise ValueError("expected 50 distinct spec/!opengl 1.0 profile cases")
    for entry in cases + profile["support_files"]:
        relative = entry["path"]
        if not re.fullmatch(r"upstream/[a-zA-Z0-9_./-]+", relative) or ".." in Path(relative).parts:
            raise ValueError(f"invalid vendored path: {relative}")
        if hashlib.sha256((manifest.parent / relative).read_bytes()).hexdigest() != entry["sha256"]:
            raise ValueError(f"vendored Piglit source changed: {relative}")
    for case in cases:
        name, path = case["id"], case["path"]
        if not re.fullmatch(r"[a-z0-9.-]+", name) or not path.endswith(".c"):
            raise ValueError(f"invalid profile test: {name} {path}")
        print(f"$(eval $(call GL10_BUILD_CASE,{name},{path}))")


if __name__ == "__main__":
    try:
        profile_rules(Path(sys.argv[1]))
    except (ValueError, OSError, KeyError) as error:
        sys.exit(f"Piglit OpenGL 1.0: {error}")
