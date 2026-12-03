import hashlib
import json
from pathlib import Path
import tempfile
import unittest

from prepare_fpga_sources import BASE, FPGA, PROJECTS, SUPPORT, prepare, project_inputs


class PrepareTangSources(unittest.TestCase):
    def test_all_variants_match_active_relative_inputs(self):
        with tempfile.TemporaryDirectory() as work:
            for name in PROJECTS:
                with self.subTest(variant=name):
                    output = Path(work) / name
                    project = prepare(name, output)
                    manifest = json.loads((output / "source-manifest.json").read_text())
                    self.assertEqual(manifest["variant"], name)
                    self.assertEqual(manifest["project"], project.name)
                    active = project_inputs(project)
                    self.assertEqual(manifest["active_inputs"], active)
                    self.assertEqual(set(manifest["sha256"]), {project.name, *SUPPORT, *active})
                    overlay = FPGA / "variants" / name
                    for relative, digest in manifest["sha256"].items():
                        source = overlay / relative
                        if not source.is_file():
                            source = BASE / relative
                        data = (output / relative).read_bytes()
                        self.assertEqual(data, source.read_bytes())
                        self.assertEqual(digest, hashlib.sha256(data).hexdigest())

    def test_existing_directory_is_preserved(self):
        with tempfile.TemporaryDirectory() as work:
            output = Path(work)
            existing = output / "keep"
            existing.write_text("existing output\n")
            with self.assertRaises(FileExistsError):
                prepare("quake-read-stream", output)
            self.assertEqual(list(output.iterdir()), [existing])
            self.assertEqual(existing.read_text(), "existing output\n")


if __name__ == "__main__":
    unittest.main()
