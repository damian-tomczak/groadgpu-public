"""List the upstream files used by the GROAD Piglit ports for source packaging."""

import json
from pathlib import Path
import sys


def upstream_files(piglit):
    legacy = json.loads((piglit / "upstream-manifest.json").read_text())
    gl10 = json.loads((piglit / "gl10-manifest.json").read_text())
    paths = set()
    for entry in [*legacy["files"], *gl10["cases"], *gl10["support_files"]]:
        path = Path(entry["path"]).relative_to("upstream")
        if ".." in path.parts or not path.parts:
            raise ValueError(f"Invalid Piglit source path: {path}")
        paths.add(path.as_posix())
    return sorted(paths)


if __name__ == "__main__":
    for source in upstream_files(Path(sys.argv[1])):
        print(source)
