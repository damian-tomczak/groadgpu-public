"""Exercise the self-contained Piglit runner with a local fixture and no DRM access."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile


SCRIPTS = Path(__file__).resolve().parent
PIGLIT = SCRIPTS.parent / "tests/gl1/piglit"
MANIFEST = (PIGLIT / "gl10-manifest.json").read_bytes()
IDS = [case["id"] for case in json.loads(MANIFEST)["cases"]]


class ReleaseRunnerTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.archive = self.directory / "tests"
        self.state = self.directory / "state"

    def package(self, *, manifest=MANIFEST, bad_index=False, corrupt_last=False, program=b"\x7fELF"):
        digest = hashlib.sha256(program).hexdigest()
        index = dict.fromkeys(IDS, digest)
        if bad_index:
            index["foreign-case"] = index.pop(IDS[-1])
        with zipfile.ZipFile(self.archive, "w", zipfile.ZIP_DEFLATED) as archive:
            archive.write(PIGLIT / "release_main.py", "__main__.py")
            for module in ["gl1_conformance.py", "run_piglit_gl10.py"]:
                archive.write(SCRIPTS / module, module)
            archive.writestr("gl10-manifest.json", manifest)
            archive.writestr("binary-sha256.json", json.dumps(index))
            for name in IDS:
                content = program + b"!" if corrupt_last and name == IDS[-1] else program
                archive.writestr(f"bin/piglit-gl10-{name}-fpga", content)

    def launch(self, *args):
        return subprocess.run([sys.executable, "-I", str(self.archive), *args], text=True,
                              capture_output=True, cwd=self.directory, check=False,
                              env={**os.environ, "XDG_STATE_HOME": str(self.state)})

    def test_list_runs_without_source_or_hardware_and_keeps_directory_clean(self):
        self.package()
        result = self.launch("--list")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), IDS)
        self.assertEqual(list(self.directory.iterdir()), [self.archive])

    def test_manifest_index_and_all_programs_are_checked_before_execution(self):
        for changes in [{"manifest": MANIFEST + b" "}, {"bad_index": True}, {"corrupt_last": True}]:
            with self.subTest(changes=list(changes)):
                self.package(**changes)
                result = self.launch("--output", str(self.directory / "report"))
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertFalse((self.directory / "report").exists())

    def test_guard_uses_new_adapter_export_without_rebuilding_test_program(self):
        source = self.directory / "worker.c"
        source.write_text(
            '#include <stdio.h>\n#include <stdlib.h>\n'
            '_Noreturn void groad_piglit_unsupported_gl(const char *name) '
            '{ puts(name); exit(77); }\n'
            'int main(void) { if (glGetError() != 0) return 1; '
            'glBlendColor(0, 0, 0, 0); return 0; }\n')
        guard = self.directory / "gl_guard.h"
        with guard.open("w") as output:
            subprocess.run([sys.executable, str(PIGLIT / "gl10/gen_gl_guard.py"),
                            str(source)], check=True, stdout=output)
        library = self.directory / "libgroadgl1.so.1"
        program = self.directory / "worker"
        implementation = "unsigned glGetError(void) { return 0; }\n"
        def install_adapter(text):
            subprocess.run(["cc", "-shared", "-fPIC", "-x", "c", "-", "-o", str(library),
                            "-Wl,-soname,libgroadgl1.so.1"], input=text, text=True, check=True)

        install_adapter(implementation)
        subprocess.run(["cc", "-include", str(guard), str(source), "-o", str(program),
                        f"-L{self.directory}", "-Wl,--no-as-needed", "-l:libgroadgl1.so.1",
                        f"-Wl,-rpath,{self.directory}"], check=True)
        missing = subprocess.run([str(program)], capture_output=True, text=True)
        self.assertEqual((missing.returncode, missing.stdout.strip()), (77, "glBlendColor"))
        install_adapter(implementation + "void glBlendColor(float r,float g,float b,float a) {}\n")
        subprocess.run([str(program)], check=True)

    def test_source_free_processes_use_case_directory_and_record_installed_drivers(self):
        # A private test library and process exercise dynamic resolution, worker CWD,
        # result parsing and release provenance without touching a device.
        library = self.directory / "libgroadumd.so.1"
        adapter = self.directory / "libgroadgl1.so.1"
        program = self.directory / "worker"
        subprocess.run(["cc", "-shared", "-fPIC", "-x", "c", "-", "-o", str(library)],
                       input="void fixture(void) {}\n", text=True, check=True)
        subprocess.run(["cc", "-shared", "-fPIC", "-x", "c", "-", "-o", str(adapter)],
                       input="void adapter_fixture(void) {}\n", text=True, check=True)
        subprocess.run(["cc", "-x", "c", "-", "-o", str(program), f"-L{self.directory}",
                        "-l:libgroadumd.so.1", "-l:libgroadgl1.so.1", f"-Wl,-rpath,{self.directory}"],
                       input=r'''
#include <stdio.h>
#include <string.h>
#include <unistd.h>
void fixture(void);
void adapter_fixture(void);
int main(int argc, char **argv) {
    char cwd[4096];
    fixture();
    adapter_fixture();
    if (argc != 3 || !getcwd(cwd, sizeof(cwd)) || strcmp(cwd, argv[2])) return 2;
    puts("GROAD DRM: node=/dev/dri/mock uapi=fixture raster=0x1");
    puts("GL1_CONTEXT backend=fpga vendor=GROAD renderer=KU5P");
    puts("GROAD_PIGLIT_BODY fixture");
    puts("PIGLIT: {\"result\": \"pass\"}");
    return 0;
}''', text=True, check=True)
        self.package(program=program.read_bytes())
        result = self.launch("--render-node", "/dev/dri/mock")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        report_path, = (self.state / "groadgpu/piglit").glob("*/report.json")
        report = json.loads(report_path.read_text())
        self.assertEqual(report["counts"]["PASS"], 50)
        self.assertEqual(report["release"]["sha256"], hashlib.sha256(self.archive.read_bytes()).hexdigest())
        expected_library = hashlib.sha256(library.read_bytes()).hexdigest()
        self.assertTrue(all(row["umd"]["sha256"] == expected_library for row in report["cases"]))
        expected_adapter = hashlib.sha256(adapter.read_bytes()).hexdigest()
        self.assertTrue(all(row["adapter"]["sha256"] == expected_adapter for row in report["cases"]))
        self.assertFalse(any(self.directory.glob("piglit-gl10-*")))


if __name__ == "__main__":
    unittest.main()
