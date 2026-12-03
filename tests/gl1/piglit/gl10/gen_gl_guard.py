"""Generate test-only fallbacks for GL entry points referenced by the Piglit port.

Use weak imports so optional symbols are resolved from the installed adapter at
process startup. Taking the address of a missing function reports an unsupported
operation before a call can dereference it. The test defines no GL symbols that
could interpose on the adapter.
"""
import argparse
import re
import shlex
import subprocess
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cc", default="cc")
    parser.add_argument("sources", nargs="+", type=Path)
    args = parser.parse_args()
    names = set()
    for path in args.sources:
        names.update(re.findall(r"\bgl[A-Z]\w*\b", path.read_text()))

    includes = "#define GL_GLEXT_PROTOTYPES 1\n#include <GL/gl.h>\n#include <GL/glext.h>\n"
    headers = subprocess.run(shlex.split(args.cc) + ["-E", "-P", "-x", "c", "-"],
                             input=includes, capture_output=True, text=True, check=True).stdout
    print(includes)
    print("extern _Noreturn void groad_piglit_unsupported_gl(const char *name);")
    declared = set()
    for statement in headers.split(";"):
        match = re.search(r"\b(gl[A-Z]\w*)\s*\([^;{}]*\)\s*$", statement)
        if match and match[1] in names and match[1] not in declared:
            declared.add(match[1])
            name = match[1]
            print(f"extern __typeof__({name}) {name} __attribute__((weak));")
            print(f"static inline __typeof__({name}) *piglit_resolve_{name}(void) {{")
            print(f'    if (!{name}) groad_piglit_unsupported_gl("{name}");')
            print(f"    return {name};")
            print("}")
            print(f"#define {name} (piglit_resolve_{name}())")
    if not declared:
        raise SystemExit("No GL declarations found for the specified Piglit sources")


if __name__ == "__main__":
    main()
